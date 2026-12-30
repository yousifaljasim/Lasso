import SwiftUI
import Photos

struct Reference: Identifiable {
    var id = UUID()
    let face: UIImage
    let print: FacePrint
    let assetID: String?
}

struct VaultItem: Codable, Identifiable {
    var id: String { assetID }
    let assetID: String
    let added: Date
    /// When the photo was taken, to show with it.
    var taken: Date?
    /// Nil for ones hidden before there were several vaults, which means the first.
    var vault: UUID?
    /// Seconds, for videos only. Nil too for ones hidden before Lasso copied videos.
    var duration: Double?
}

/// One of your vaults, such as one for each person.
struct Vault: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String

    static let main = Vault(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "My vault")
}

@Observable @MainActor
final class AppModel {
    // Step 1: who to find
    var references: [Reference] = []
    var referenceMessage: String?
    /// References that look like someone else. They're left out of matching.
    var oddReferences: Set<UUID> = []

    // Step 2: scan
    var scanLimit = 200
    /// Scan every photo from one period instead of a set number.
    var onePeriod = false
    var periodStart = Calendar.current.date(byAdding: .month, value: -3, to: .now) ?? .now
    var periodEnd = Date.now
    var useICloud = true
    var includeVideos = true
    var isScanning = false
    var scanned = 0
    var total = 0
    var skippedInCloud = 0
    /// Set when no photo has finished for a few seconds during a scan.
    var isWaiting = false
    /// iOS is letting the scan carry on in the background.
    var canLeave = false
    private var lastProgress = Date.now
    var failed = 0
    var scanSeconds: Double = 0
    var scored: [Scored] = []

    // Step 3: review
    var selected: Set<String> = [] { didSet { saveSoon() } }
    /// Everything the app ticked by itself, whether or not you agreed.
    private var autoPicked: Set<String> = []
    /// Ticked by you, one at a time, so Lasso can say which ones it ticked itself.
    private var byHand: Set<String> = []
    /// Everything you've taught the app, newest last, so any of it can be undone.
    private var lessons: [Lesson] = [] {
        didSet { taught = Lesson.taught(lessons); ruledOut = Lesson.ruledOut(lessons); saveSoon() }
    }
    private var taught: Set<String> = []
    private var ruledOut: Set<String> = []
    /// The quick check, once there's something worth asking.
    var checkFaces: [CheckFace] = []
    private var checkDone = false
    /// What came of the last thing you taught it.
    var learned: Learned?
    struct Learned { let title: String, detail: String, undo: String }
    /// What the last sort made of every photo. See `Matching`.
    private var likelyIDs: Set<String> = []
    private var unsureIDs: Set<String> = []
    private var clueTimes: [String: Double] = [:]
    /// Every copy of a picture, listed under each of them.
    private var copiesOf: [String: [String]] = [:]
    private var person = FaceMatcher.Person(average: [], examples: [])
    /// Looked at and left unticked, which helps the app learn what isn't them.
    private var passed: Set<String> = []
    /// Unticked in an earlier scan, so not ticked again in the next one.
    private var leftOut: Set<String> = []
    /// Unhidden in bulk. They come back unticked, but Lasso learns nothing from that until you decide.
    private var setAside: Set<String> = []
    /// The score means nothing until you've looked through the photos.
    var reviewed = false { didSet { saveSoon() } }
    /// Score at the moment photos were moved to the vault and left the lists.
    private var finalScore: Score?

    // Step 4: vault
    var vault: [VaultItem] = [] {
        didSet {
            // Once something leaves the vault, Lasso's copy of it goes too.
            VaultCopies.remove(Set(oldValue.map(\.assetID)).subtracting(vault.map(\.assetID)))
            vaultIDs = Set(vault.map(\.assetID))
            saveVault()
        }
    }
    struct Copying {
        var done = 0
        var total: Int
    }
    /// Set while photos are being copied for the vault.
    private(set) var copying: Copying?
    /// On their way to the vault, in order. They leave the lists straight away.
    private(set) var hiding: [Hiding] = [] { didSet { hidingIDs = Set(hiding.map(\.id)); saveHiding() } }
    private(set) var hidingIDs: Set<String> = []
    struct Hiding: Codable { let id: String, vault: Vault.ID }
    /// Goes up each time some photos have been hidden, so other lists know to refresh.
    private(set) var timesHidden = 0
    private(set) var vaultIDs: Set<String> = []
    var errorMessage: String?
    /// A photo is open full screen, which shows any problems itself.
    var isViewing = false

    init() {
        loadVault()
        connectBackgroundScan()
        Task {
            await openSaved()
            saveSoon() // opening can re-sort the lists
            hideNext() // anything still on its way when the app closed
        }
    }

    // MARK: - References

    func addReference(_ image: UIImage, assetID: String?) {
        guard let cg = image.uprightCGImage() else { return }
        let faces: [FaceMatcher.Face]
        do { faces = try FaceMatcher.faces(in: cg) } catch {
            errorMessage = "Face detection failed: \(error.localizedDescription)"
            return
        }
        guard let face = faces.max(by: { $0.area < $1.area }) else {
            referenceMessage = "One photo was left out because Lasso couldn't see a clear face. Try a closer one where they're looking at the camera."
            return
        }
        if faces.count > 1 { referenceMessage = "One photo has \(faces.count) people in it, so Lasso used the biggest face. Check every circle above is them, and tap any that isn't." }
        references.append(Reference(face: UIImage(cgImage: face.crop), print: face.print, assetID: assetID))
        referencesChanged()
    }

    func removeReference(_ ref: Reference) {
        references.removeAll { $0.id == ref.id }
        referencesChanged()
    }

    private func referencesChanged() {
        findOddReferences()
        lessons = []; passed = []; leftOut = []; setAside = []; remembered = []
        // Old scores were measured against the old references.
        scored = []; total = 0; scanned = 0; skippedInCloud = 0; failed = 0
        resetSelection()
        person = startingPerson
        dropSaved()
    }

    private func findOddReferences() {
        oddReferences = Set(FaceMatcher.oddOnesOut(references.map(\.print)).map { references[$0].id })
        if oddReferences.count == references.count { oddReferences = [] }
    }

    // MARK: - Scan

    private var scanTask: Task<Void, Never>?
    /// The scan on disk, so it survives the app closing.
    private var saved: SavedScan?
    /// Everything with a saved result, including photos since moved to the vault.
    private var done: Set<String> = []
    private var moved: Set<String> = [] { didSet { if moved.isEmpty { vaulted = [] } } }
    /// What we know about the ones in the vault. They aren't shown.
    private var vaulted: [Scored] = []
    /// Photos of them from earlier scans, now in the vault.
    private var remembered: [Scored] = []
    private var finished = true { didSet { saveSoon() } }
    private var isInBackground = false
    private var cameBack = Date.distantPast
    /// Paused because you left, so it starts again by itself when you're back.
    private var resumesOnReturn = false

    var canCarryOn: Bool { !isScanning && !finished && saved != nil }

    func startScan() { run { await self.newScan() } }

    /// Picks up a scan that was stopped, paused or cut short by the app closing.
    func carryOn() { run { await self.restOfScan() } }

    /// Keeps whatever has been found so far.
    func stopScan() {
        resumesOnReturn = false
        scanTask?.cancel()
    }

    private func run(_ photos: @escaping () async -> [PHAsset]?) {
        guard !isScanning, !isOpening else { return }
        isScanning = true
        resumesOnReturn = false
        if !isInBackground { BackgroundScan.shared.request() }
        scanTask = Task {
            UIApplication.shared.isIdleTimerDisabled = true // iCloud scans can take a while
            lastProgress = .now
            let watcher = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    BackgroundScan.shared.report(scanned, partly: PartDone.shared.total, of: total)
                    if canLeave != BackgroundScan.shared.isRunning { canLeave.toggle() }
                    isWaiting = Date.now.timeIntervalSince(lastProgress) > (includeVideos ? 10 : 4) // one video is up to 10 pictures' work
                }
            }
            if let photos = await photos() { await scan(photos) }
            watcher.cancel()
            isWaiting = false
            UIApplication.shared.isIdleTimerDisabled = false
            isScanning = false
            saveNow()
            // If we paused before iOS gave us background time, it may still be on its way.
            let stillHoping = resumesOnReturn && isInBackground && !BackgroundScan.shared.isRunning
            if !stillHoping { BackgroundScan.shared.end(success: finished) }
            releaseTime()
            if resumesOnReturn, !isInBackground { carryOn() }
        }
    }

    private func newScan() async -> [PHAsset]? {
        guard await hasPhotoAccess() else {
            errorMessage = "Lasso needs access to your photos. You can allow it in Settings › Apps › Lasso › Photos."
            return nil
        }
        let limit = scanLimit
        let dates = fetchAssets(references.compactMap(\.assetID)).compactMap(\.creationDate)
        let period = onePeriod ? wholeDays : nil
        let videos = includeVideos
        let assets = await Task.detached { Self.photosToScan(limit, near: dates, during: period, videos: videos) }.value

        carryOver(except: Set(assets.map(\.localIdentifier)))
        scanned = 0; total = assets.count; skippedInCloud = 0; failed = 0; scored = []; done = []; moved = []
        resetSelection()
        person = startingPerson
        finished = false
        let plan = SavedScan.Plan(references: references.compactMap { ref in
            ref.face.jpegData(compressionQuality: 0.8).map { .init(id: ref.id, face: $0, print: ref.print, assetID: ref.assetID) }
        }, queue: assets.map(\.localIdentifier), scanLimit: scanLimit, onePeriod: onePeriod, periodStart: periodStart,
           periodEnd: periodEnd, useICloud: useICloud, includeVideos: includeVideos, remembered: remembered)
        saved = nil
        do { saved = try SavedScan(starting: plan, review: review) } catch { couldNotSave(error) }
        return assets
    }

    /// Keeps everything you've told the app when a new scan starts.
    private func carryOver(except again: Set<String>) {
        if !newlyTicked.isEmpty { lessons.append(lesson(from: newlyTicked)) }
        leftOut.formUnion(newlyUnticked)
        leftOut.subtract(selected)
        if reviewed { notePassed() }
        let known = Set(known.map(\.assetID))
        remembered = (remembered + vaulted.filter { known.contains($0.assetID) }).filter { !again.contains($0.assetID) }.suffix(1000)
    }

    private func restOfScan() async -> [PHAsset]? {
        guard let queue = saved?.plan.queue, await hasPhotoAccess() else { return nil }
        let ids = queue.filter { !done.contains($0) }
        let assets = await Task.detached {
            // Photos hands these back in its own order, so put them back in ours.
            var found: [String: PHAsset] = [:]
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { a, _, _ in found[a.localIdentifier] = a }
            return ids.compactMap { found[$0] }
        }.value
        // Ones that couldn't be loaded last time get another go.
        scanned = done.count; total = done.count + assets.count; skippedInCloud = 0; failed = 0
        return assets
    }

    private func scan(_ assets: [PHAsset]) async {
        let cloud = useICloud
        let start = Date()
        var postponed = 0, inARow = 0, sortAt = max(200, done.count + 100)

        await withTaskGroup(of: ScanResult.self) { group in
            var queue = assets.makeIterator()
            for _ in 0..<6 { if let a = queue.next() { group.addTask { await Self.findFaces(a, cloud) } } }
            while let result = await group.next() {
                if Task.isCancelled { continue } // let running photos wind down uncounted
                lastProgress = .now
                if case .faces(let photo) = result {
                    inARow = 0
                    done.insert(photo.assetID)
                    add(photo)
                    keep(photo)
                } else if isInBackground {
                    // iOS holds some things back in the background, so don't call it a
                    // failure yet. It gets another go once you're back in the app.
                    postponed += 1; inARow += 1
                    if inARow >= 12 { pause() }
                } else if case .inCloud = result { skippedInCloud += 1 } else { failed += 1 }

                scanned = done.count + skippedInCloud + failed
                BackgroundScan.shared.report(scanned, partly: PartDone.shared.total, of: total)
                if scanned >= sortAt, scanned < total { sortAt = scanned + max(200, scanned / 2); sort(checkAtLeast: CheckPicker.count) }
                if !Task.isCancelled, let a = queue.next() { group.addTask { await Self.findFaces(a, cloud) } }
            }
        }
        scanSeconds = Date().timeIntervalSince(start)
        if !Task.isCancelled {
            if postponed > 0 { resumesOnReturn = true } else { finished = true }
        }
        await sort(checkAtLeast: CheckPicker.minimum).value
    }

    // MARK: - Leaving and coming back

    private var extraTime = UIBackgroundTaskIdentifier.invalid

    func leftApp() {
        isInBackground = true
        saveNow()
        guard isScanning, !BackgroundScan.shared.isRunning else { return }
        // No background time, so stop neatly. Otherwise iOS freezes photos halfway
        // through, and they'd be counted as failures.
        extraTime = UIApplication.shared.beginBackgroundTask { [weak self] in self?.releaseTime() }
        pause()
    }

    func returned() {
        isInBackground = false
        cameBack = .now
        // iOS can take the background time away partway through. It can only be asked for again
        // while the app is on screen, so without this the scan would pause the next time you leave.
        if isScanning, !resumesOnReturn { BackgroundScan.shared.request() }
        if resumesOnReturn { carryOn() }
    }

    private func pause() {
        resumesOnReturn = true
        scanTask?.cancel()
    }

    private func releaseTime() {
        guard extraTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(extraTime)
        extraTime = .invalid
    }

    private func connectBackgroundScan() {
        BackgroundScan.shared.started = { [weak self] in
            guard let self else { return }
            // It can arrive after we've already paused.
            if !isScanning, resumesOnReturn { carryOn() }
            if !isScanning { BackgroundScan.shared.end(success: finished) }
        }
        BackgroundScan.shared.expired = { [weak self] in
            guard let self else { return }
            // This might be you pressing stop, so wait to be asked before carrying on.
            if isInBackground, isScanning { stopScan() } else { BackgroundScan.shared.end(success: false) }
        }
    }

    // MARK: - Saving

    /// True while the last scan is being read back in.
    var isOpening = true
    private var saveTask: Task<Void, Never>?
    private var saveFailed = false
    /// One at a time, so an older save never lands on top of a newer one.
    private static let saving = DispatchQueue(label: "saving")

    private var review: SavedScan.Review {
        .init(covers: done.count, selected: selected, autoPicked: autoPicked, lessons: lessons, moved: moved,
              checkDone: checkDone, reviewed: reviewed, finalScore: finalScore, finished: finished,
              skippedInCloud: skippedInCloud, failed: failed, sortedByDay: true, passed: passed, leftOut: leftOut, byHand: byHand, setAside: setAside)
    }

    private func keep(_ photo: Scored) {
        do { try saved?.add(photo) } catch { couldNotSave(error) }
    }

    /// Groups quick changes together, so a scan isn't saving constantly.
    private func saveSoon() {
        guard !isOpening, saved != nil, saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            saveTask = nil
            guard !isOpening, let saved else { return }
            let review = review
            // Writing it takes a moment with thousands of photos, so it doesn't hold up the screen.
            Self.saving.async { do { try saved.save(review) } catch { Task { @MainActor in self.couldNotSave(error) } } }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard !isOpening, let saved else { return }
        let review = review
        do { try Self.saving.sync { try saved.save(review) } } catch { couldNotSave(error) }
    }

    private func couldNotSave(_ error: Error) {
        guard !saveFailed else { return }
        saveFailed = true
        errorMessage = "This scan can't be saved, so closing the app will lose it: \(error.localizedDescription)"
    }

    private func openSaved() async {
        let last = await Task.detached { SavedScan.open() }.value
        defer { isOpening = false }
        guard let last else { return }
        let plan = last.scan.plan, review = last.review
        references = plan.references.compactMap { ref in
            UIImage(data: ref.face).map { Reference(id: ref.id, face: $0, print: ref.print, assetID: ref.assetID) }
        }
        findOddReferences()
        scanLimit = plan.scanLimit; onePeriod = plan.onePeriod; useICloud = plan.useICloud; includeVideos = plan.includeVideos
        periodStart = plan.periodStart; periodEnd = plan.periodEnd
        lessons = review.lessons; selected = review.selected; autoPicked = review.autoPicked; moved = review.moved
        checkDone = review.checkDone; reviewed = review.reviewed; finalScore = review.finalScore; finished = review.finished
        skippedInCloud = review.skippedInCloud; failed = review.failed
        passed = review.passed ?? []; leftOut = review.leftOut ?? []; byHand = review.byHand ?? []; setAside = review.setAside ?? []; remembered = plan.remembered ?? []

        // "I've checked every list" was about lists that left obvious photos in Not sure, so ask again.
        // Anything you ticked, unticked or said wasn't them still stands.
        if review.sortedByDay != true, !passed.isEmpty { passed = []; reviewed = false; finalScore = nil }

        for photo in last.photos {
            // One result each, even if the same photo was somehow scanned twice.
            guard done.insert(photo.assetID).inserted else { continue }
            if moved.contains(photo.assetID) { vaulted.append(photo) } else { scored.append(photo) }
        }
        scanned = done.count + skippedInCloud + failed
        total = finished ? scanned : max(plan.queue.count, scanned)
        saved = last.scan
        await sort(checkAtLeast: finished ? CheckPicker.minimum : CheckPicker.count).value
        putBack()
    }

    /// Removes the saved faces, matches and lessons. Photos and the vault aren't touched.
    func deleteScan() {
        guard !isScanning else { return }
        references = []
        referenceMessage = nil
        referencesChanged()
    }

    private func dropSaved() {
        saveTask?.cancel()
        saveTask = nil
        saved = nil
        done = []; moved = []; finished = true; resumesOnReturn = false
        do { try Self.saving.sync { try SavedScan.delete() } } catch { errorMessage = "The saved scan couldn't be deleted: \(error.localizedDescription)" }
    }

    /// Photos taken closest to the ones you picked, because that's when this person
    /// was around. The newest photos may not have them in at all.
    /// With a period, it's everything from those days, however many that is.
    nonisolated private static func photosToScan(_ limit: Int, near dates: [Date], during period: DateInterval?, videos: Bool) -> [PHAsset] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let types = [PHAssetMediaType.image.rawValue] + (videos ? [PHAssetMediaType.video.rawValue] : [])
        options.predicate = NSPredicate(format: "mediaType IN %@", types)
        if let period {
            options.predicate = NSPredicate(format: "mediaType IN %@ AND creationDate >= %@ AND creationDate < %@", types, period.start as NSDate, period.end as NSDate)
        } else if dates.isEmpty { options.fetchLimit = limit }
        var photos: [(asset: PHAsset, gap: TimeInterval)] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            let gap = asset.creationDate.flatMap { taken in dates.map { abs($0.timeIntervalSince(taken)) }.min() }
            photos.append((asset, gap ?? .infinity))
        }
        if !dates.isEmpty { photos.sort { $0.gap < $1.gap } }
        return (period == nil ? Array(photos.prefix(limit)) : photos).map(\.asset)
    }

    /// The chosen days in full, from the start of the first to the end of the last.
    private var wholeDays: DateInterval {
        let calendar = Calendar.current
        let first = calendar.startOfDay(for: min(periodStart, periodEnd))
        let last = calendar.startOfDay(for: max(periodStart, periodEnd))
        return DateInterval(start: first, end: calendar.date(byAdding: .day, value: 1, to: last) ?? last)
    }

    /// Scores against what we know right now. Everything is sorted properly every so often, and at the end.
    private func add(_ found: Scored) {
        var photo = found
        Matching.score(&photo, against: person)
        // Hidden from another tab while it was waiting its turn.
        if vaultIDs.contains(photo.assetID) { moved.insert(photo.assetID); vaulted.append(photo); return }
        scored.append(photo)
    }

    private enum ScanResult { case faces(Scored), inCloud, failed }

    nonisolated private static func findFaces(_ asset: PHAsset, _ useICloud: Bool) async -> ScanResult {
        PartDone.shared.start(asset.localIdentifier)
        defer { PartDone.shared.finish(asset.localIdentifier) }
        if asset.mediaType == .video { return await findFacesInVideo(asset, useICloud) }
        guard let image = await PhotoLoader.load(asset, side: 1600, fill: false, useICloud: useICloud),
              let cg = image.uprightCGImage() else { return .inCloud }
        guard let (faces, bodies, scene) = try? await FaceMatcher.readInBackground(cg) else { return .failed }
        return .faces(Scored(assetID: asset.localIdentifier, date: asset.creationDate,
                             faces: faces.map { .init(print: $0.print, box: $0.box) },
                             bodies: bodies?.map { .init(outfit: $0.outfit, box: $0.box, face: $0.face, hair: $0.hair) },
                             scenes: scene.map { [.init(print: $0)] } ?? [], place: place(of: asset)))
    }

    nonisolated private static func place(of asset: PHAsset) -> Scored.Place? {
        asset.location.map { .init(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) }
    }

    nonisolated private static func findFacesInVideo(_ asset: PHAsset, _ useICloud: Bool) async -> ScanResult {
        var faces: [Scored.Face] = [], bodies: [Scored.Body]? = [], scenes: [Scored.Scene] = []
        do {
            let (read, wanted) = try await VideoFrames.read(asset, useICloud: useICloud) { frame in
                let found = try await FaceMatcher.readInBackground(frame.image)
                if found.bodies == nil { bodies = nil }
                guard !found.faces.isEmpty || found.bodies?.isEmpty == false else { return }
                let still = VideoFrames.still(frame.image)
                if let scene = found.scene { scenes.append(.init(print: scene, time: frame.time)) }
                let first = faces.count
                faces += found.faces.map { .init(print: $0.print, box: $0.box, time: frame.time, still: still) }
                bodies? += (found.bodies ?? []).enumerated().map { i, body in
                    .init(outfit: body.outfit, box: body.box, face: body.face.map { first + $0 }, hair: body.hair, time: frame.time,
                          still: i == 0 && found.faces.isEmpty ? still : nil)
                }
            }
            // "No face found" would be a guess if we'd only seen a bit of it.
            if read == 0 || (faces.isEmpty && read * 2 < wanted) { return .inCloud }
        } catch { return .failed }
        return .faces(Scored(assetID: asset.localIdentifier, date: asset.creationDate, faces: faces, duration: asset.duration, bodies: bodies, scenes: scenes, place: place(of: asset)))
    }

    // MARK: - Review

    // Each photo is in one list only, newest first. Copies of the same picture are shown once.
    private(set) var likely: [Scored] = []
    private(set) var toCheck: [Scored] = []
    private(set) var others: [Scored] = []
    private(set) var noFace: [Scored] = []

    /// Works the lists out once, instead of each time a screen redraws.
    private func arrange() {
        var lists: [[Scored]] = [[], [], [], []], seen: Set<String> = []
        for photo in scored.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) {
            let id = photo.assetID
            guard !hidingIDs.contains(id), seen.insert(id).inserted else { continue }
            if let copies = copiesOf[id] { seen.formUnion(copies) }
            lists[likelyIDs.contains(id) ? 0 : unsureIDs.contains(id) ? 1 : photo.faces.isEmpty ? 3 : 2].append(photo)
        }
        (likely, toCheck, others, noFace) = (lists[0], lists[1], lists[2], lists[3])
    }

    /// This photo and any copies of it that are still in the lists.
    func copies(of id: String) -> [String] { copiesOf[id]?.filter { !vaultIDs.contains($0) && !hidingIDs.contains($0) } ?? [id] }

    /// Everything ticked in these lists, copies included.
    func ticked(in lists: [[Scored]]) -> [String] {
        lists.joined().flatMap { selected.contains($0.assetID) ? copies(of: $0.assetID) : [] }
    }

    /// The frame to show for a video: whichever one looked like them.
    func still(for item: Scored) -> Data? {
        if item.distance > FaceMatcher.checkCutoff, let time = clueTimes[item.assetID] { return item.still(at: time) }
        return item.best.flatMap { item.faces[$0].still }
    }

    /// Photos from an older scan, which didn't look at the whole picture.
    var needsNewScan: Int { scored.count { $0.scenes == nil } }

    /// Photos they're in for certain: you said so, or we recognised their face.
    private var known: [Scored] {
        let unticked = newlyUnticked
        return (scored + vaulted + remembered).filter {
            taught.contains($0.assetID) || ($0.isFaceMatch
                && !ruledOut.contains($0.assetID) && !unticked.contains($0.assetID) && !leftOut.contains($0.assetID))
        }
    }

    /// You've been through every list, so anything still unticked isn't them.
    func finishReview() {
        notePassed()
        reviewed = true
    }

    private func notePassed() { passed.formUnion(scored.map(\.assetID)); passed.subtract(selected) }

    private var chosen: [FacePrint] { references.filter { !oddReferences.contains($0.id) }.map(\.print) }
    private var startingPerson: FaceMatcher.Person { .init(average: FaceMatcher.average(chosen), examples: chosen) }

    /// True while Lasso is working out which list everything goes in.
    private(set) var isSorting = false
    private var sorting: Task<Void, Never>?

    /// Sorts every photo again after what we know has changed, away from the screen. `then` gets
    /// how many are newly likely. Anything you've ticked or unticked yourself is left alone.
    @discardableResult
    private func sort(checkAtLeast: Int? = nil, then: ((Int) -> Void)? = nil) -> Task<Void, Never> {
        let before = sorting
        isSorting = true
        let task = Task {
            await before?.value
            let input = Matching.Input(shown: scored, hidden: vaulted + remembered, chosen: chosen, lessons: lessons,
                                       selected: selected, autoPicked: autoPicked, leftOut: leftOut, passed: passed, unticked: newlyUnticked,
                                       wantsCheck: checkFaces.isEmpty && !checkDone ? checkAtLeast : nil)
            let scan = saved?.plan.id
            let out = await Task.detached(priority: .userInitiated) { Matching.run(input) }.value
            // A different scan may have started, or been deleted, meanwhile.
            if scan == saved?.plan.id, input.chosen == chosen { let gained = apply(out); then?(gained) }
        }
        sorting = task
        Task { await task.value; if sorting == task { sorting = nil; isSorting = false } }
        return task
    }

    private func apply(_ out: Matching.Output) -> Int {
        person = out.person
        for i in scored.indices { if let place = out.places[scored[i].assetID] { scored[i].distance = place.distance; scored[i].best = place.best } }
        for i in vaulted.indices { if let place = out.places[vaulted[i].assetID] { vaulted[i].distance = place.distance; vaulted[i].best = place.best } }
        likelyIDs = out.likely; unsureIDs = out.unsure; clueTimes = out.times
        copiesOf = out.copies.reduce(into: [:]) { all, ids in for id in ids { all[id] = ids } }
        if checkFaces.isEmpty, !checkDone { checkFaces = out.check }

        let here = Set(scored.map(\.assetID)), now = out.likely.intersection(here)
        let gained = now.subtracting(autoPicked).subtracting(taught)
        // Lasso only takes back its own ticks, never yours.
        let lost = autoPicked.intersection(here).subtracting(now).subtracting(ruledOut).subtracting(byHand)
        autoPicked = autoPicked.union(gained).subtracting(lost)
        selected = selected.union(gained.subtracting(leftOut)).subtracting(lost)
        for ids in out.copies { agree(on: Set(ids).intersection(here)) }
        if !gained.isEmpty { reviewed = false }
        arrange()
        return gained.count
    }

    /// Copies of a picture show as one, so they're all ticked or none are.
    /// What you ticked yourself counts most, then what you unticked, then Lasso's guess.
    private func agree(on copies: Set<String>) {
        let ticked = copies.intersection(selected)
        guard !ticked.isEmpty, ticked.count < copies.count else { return }
        let refused = copies.intersection(newlyUnticked.union(leftOut)).subtracting(ticked)
        if refused.isEmpty || !ticked.isDisjoint(with: byHand.union(taught)) {
            selected.formUnion(copies)
            leftOut.subtract(copies); setAside.subtract(copies)
        } else {
            selected.subtract(copies)
            leftOut.formUnion(copies)
            if refused.isSubset(of: setAside) { setAside.formUnion(copies) }
        }
    }

    /// Photos are ticked as the scan finds them. See `add`.
    private func resetSelection() {
        autoPicked = []
        selected = []
        byHand = []
        checkFaces = []
        likelyIDs = []; unsureIDs = []; clueTimes = [:]; copiesOf = [:]
        arrange()
        checkDone = false
        reviewed = false
        finalScore = nil
        learned = nil
    }

    func toggle(_ id: String) { tick([id], !selected.contains(id)) }

    /// Ticks or unticks photos you chose yourself, along with any copies of them.
    func tick(_ ids: [String], _ on: Bool, byHand picked: Bool = true) {
        let ids = Set(ids.flatMap(copies))
        setAside.subtract(ids)
        if on { if picked { byHand.formUnion(ids) }; selected.formUnion(ids) } else { byHand.subtract(ids); selected.subtract(ids) }
    }

    /// How many of these Lasso ticked by itself.
    func tickedByLasso(_ ids: [String]) -> Int { ids.count { autoPicked.contains($0) && !byHand.contains($0) } }

    // MARK: - How sure Lasso is

    enum Sureness: CaseIterable {
        case doubtful, unchecked, clear

        var title: String {
            switch self {
            case .doubtful: "No clear face match"
            case .unchecked: "Not in your scan"
            case .clear: "Clear matches"
            }
        }
        var detail: String {
            switch self {
            case .doubtful: "Picked by their outfit, that day's other photos, or by you."
            case .unchecked: "Lasso can't tell who's in these."
            case .clear: "Their face matches."
            }
        }
    }

    struct SureGroup: Identifiable {
        let sureness: Sureness
        let ids: [String]
        var id: Sureness { sureness }
    }

    /// Groups photos by how likely they are to be a mistake, worst first.
    func bySureness(_ ids: [String]) -> [SureGroup] {
        let photos = Dictionary((scored + vaulted + remembered).map { ($0.assetID, $0) }, uniquingKeysWith: { a, _ in a })
        let wrong = ruledOut.union(leftOut)
        let groups = Dictionary(grouping: ids) { id -> Sureness in
            if taught.contains(id) { return .clear }
            guard let photo = photos[id] else { return .unchecked }
            return photo.isFaceMatch && !wrong.contains(id) ? .clear : .doubtful
        }
        return Sureness.allCases.compactMap { kind in groups[kind].map { SureGroup(sureness: kind, ids: $0) } }
    }

    // MARK: - Learning from you

    var hasBeenTaught: Bool { !lessons.isEmpty }

    /// Photos you ticked that the app missed and hasn't learned from yet.
    var newlyTicked: Set<String> { selected.subtracting(autoPicked).subtracting(taught) }
    /// Photos you unticked. That could mean "not them" or "I want to keep this",
    /// so nothing is learned until you say which.
    var newlyUnticked: Set<String> { autoPicked.subtracting(selected).subtracting(ruledOut).subtracting(setAside) }

    var canUndo: Bool { !lessons.isEmpty && learned != nil }

    /// Learns from everything in the photos you ticked, then looks for more.
    func learnFromTicked() {
        let teach = newlyTicked
        guard !teach.isEmpty else { return }
        let unsure = Set(toCheck.map(\.assetID))
        lessons.append(lesson(from: teach))
        sort { [self] found in
            learned = Learned(title: found == 0 ? "Thanks, Lasso will remember that" : "Found \(found.formatted()) more",
                              detail: [found == 0 ? "No new matches this time." : "Added to Likely them.", unsureNews(since: unsure)].compactMap { $0 }.joined(separator: " "),
                              undo: "Undo this")
        }
    }

    /// The faces are learned here. Clothes, hair, place and the rest come from the
    /// photos themselves, once they're confirmed. See `Clues`.
    private func lesson(from ids: Set<String>) -> Lesson {
        var lesson = Lesson(confirmed: ids)
        for photo in scored where ids.contains(photo.assetID) {
            let distances = photo.faces.map { person.distance(to: $0.print) }
            // The face might be a friend's, with them facing away next to it.
            let someoneHidden = photo.bodies?.contains { $0.face == nil } == true
            if someoneHidden, photo.distance > FaceMatcher.checkCutoff { continue }
            // With several faces we only learn one if it's clearly the closest.
            guard let best = distances.indices.min(by: { distances[$0] < distances[$1] }),
                  photo.otherPeople(than: best).allSatisfy({ distances[$0] - distances[best] > 0.15 }) else { continue }
            // It might be your own face, with theirs turned away. See also `Matching.person`.
            guard !person.isSomeoneElse(photo.faces[best].print) else { continue }
            lesson.them.append(photo.faces[best].print)
        }
        return lesson
    }

    private func unsureNews(since before: Set<String>) -> String? {
        let new = toCheck.count { !before.contains($0.assetID) }
        guard new > 0 else { return nil }
        // The lists aren't on screen during a scan.
        return "\(new.formatted()) more might be them. " + (isScanning ? "You can check those when the scan finishes." : "Check those in Not sure.")
    }

    /// You've said the photos you unticked are someone else, so every face in them is.
    func learnFromUnticked() { learnNotThem(newlyUnticked) }

    /// Puts photos back in the camera roll because they aren't them. Returns the ones that went back.
    func unhideNotThem(_ items: [VaultItem]) async -> Set<String> {
        let back = await restore(items)
        learnNotThem(back.intersection(scored.map(\.assetID)))
        return back
    }

    /// Puts photos Lasso isn't sure about back in the camera roll. They go back to Find unticked,
    /// and nothing is learned from them. Returns the ones that went back.
    func unhideUnsure(_ items: [VaultItem]) async -> Set<String> {
        // Marked first, because they go back to Find as soon as they're visible.
        let ids = Set(items.map(\.assetID)).intersection(vaulted.map(\.assetID))
        let newLeftOut = ids.subtracting(leftOut), newAside = ids.subtracting(setAside)
        leftOut.formUnion(ids); setAside.formUnion(ids)
        let back = await restore(items)
        leftOut.subtract(newLeftOut.subtracting(back)); setAside.subtract(newAside.subtracting(back))
        saveNow()
        return back
    }

    private func learnNotThem(_ wrong: Set<String>) {
        guard !wrong.isEmpty else { return }
        selected.subtract(wrong)
        let faces = scored.filter { wrong.contains($0.assetID) }.flatMap(\.faces).map(\.print)
        let before = likelyIDs.subtracting(wrong)
        lessons.append(Lesson(notThem: faces, ruledOut: wrong))
        sort { [self] _ in
            let removed = before.subtracting(likelyIDs).count
            learned = Learned(title: "Got it, not them",
                              detail: removed == 0 ? "" : "Lasso also took out \(removed.formatted()) more that looked the same.", undo: "Undo this")
        }
    }

    // MARK: - Quick check

    /// Answers are true for "yes, that's them". Skipped faces are left out.
    func finishCheck(_ answers: [CheckFace.ID: Bool], for faces: [CheckFace]) {
        guard !answers.isEmpty else { return }
        checkDone = true
        checkFaces = []
        var lesson = Lesson()
        for face in faces {
            guard let isThem = answers[face.id] else { continue }
            if isThem {
                lesson.them.append(face.face.print)
                lesson.confirmed.insert(face.assetID)
            } else {
                lesson.notThem.append(face.face.print)
                if face.isOnlyFace { lesson.ruledOut.insert(face.assetID) }
            }
        }
        lesson.ticked = lesson.confirmed.subtracting(selected)
        let unsure = Set(toCheck.map(\.assetID))
        lessons.append(lesson)
        selected.formUnion(lesson.ticked)
        reviewed = false
        sort { [self] found in
            learned = Learned(title: found == 0 ? "Thanks, that helps" : "Your answers found \(found.formatted()) more",
                              detail: [unsureNews(since: unsure), isScanning ? "Lasso will use your answers for the rest of the scan." : nil].compactMap { $0 }.joined(separator: " "),
                              undo: "Undo my answers")
        }
    }

    /// Takes back the last thing you taught the app, and everything it led to.
    func undoLesson() {
        guard let last = lessons.last else { return }
        lessons.removeLast()
        selected.subtract(last.ticked)
        sort()
        reviewed = false
        learned = nil
    }

    // MARK: - Score

    /// Counts what the app missed as well as what it got wrong.
    struct Score: Codable {
        var found = 0, missed = 0, wrong = 0
        var total: Int { found + missed }
    }

    var score: Score {
        finalScore ?? Score(found: autoPicked.intersection(selected).count,
                            missed: selected.subtracting(autoPicked).count,
                            wrong: autoPicked.subtracting(selected).subtracting(setAside).count)
    }

    /// Drops photos deleted elsewhere in the app from the results.
    func forget(deleted ids: Set<String>) {
        guard scored.contains(where: { ids.contains($0.assetID) }) else { return }
        takeOut(ids)
    }

    /// Takes hidden or deleted photos out of the lists. What they taught the app is kept with the
    /// scan, so it can still find more like them, and the score still counts them.
    private func takeOut(_ ids: Set<String>) {
        let going = scored.filter { ids.contains($0.assetID) }
        if reviewed, finalScore == nil, !going.isEmpty { finalScore = score }
        leftOut.formUnion(newlyUnticked.intersection(ids)) // still unticked if it ever comes back
        let ticked = selected.intersection(ids)
        leftOut.subtract(ticked); setAside.subtract(ticked)
        moved.formUnion(ids)
        vaulted += going
        scored.removeAll { ids.contains($0.assetID) }
        selected.subtract(ids); autoPicked.subtract(ids)
        arrange()
        saveNow()
    }

    /// Photos you've unhidden, or got back from Recently Deleted, go back in the lists. No new scan needed.
    private func putBack() {
        let hidden = Set(vault.map(\.assetID)), gone = vaulted.map(\.assetID).filter { !hidden.contains($0) }
        guard !gone.isEmpty else { return }
        let back = Set(fetchAssets(gone).filter { !$0.isHidden }.map(\.localIdentifier))
        guard !back.isEmpty else { return }
        let wasReviewed = reviewed, here = Set(scored.map(\.assetID))
        let returning = vaulted.filter { back.contains($0.assetID) && !here.contains($0.assetID) }
        vaulted.removeAll { back.contains($0.assetID) }
        moved.subtract(back)
        scored += returning
        selected.formUnion(taught.intersection(back).subtracting(leftOut))
        if vaulted.isEmpty { finalScore = nil }
        arrange()
        sort { [self] _ in reviewed = wasReviewed; saveNow() }
    }

    // MARK: - Vault

    /// Adds photos to the ones on their way to the vault. They leave the lists straight away, and
    /// you can carry on adding more. They stay hidden until you unhide or delete them.
    func hide(_ ids: [String], into place: Vault.ID = Vault.main.id) {
        var seen = hidingIDs.union(vaultIDs)
        let new = ids.filter { seen.insert($0).inserted }
        guard !new.isEmpty else { return }
        hiding += new.map { Hiding(id: $0, vault: place) }
        if hider != nil, copying != nil { copying?.total += new.count; countedEarly += new.count }
        arrange()
        hideNext()
    }

    private var hider: Task<Void, Never>?

    /// Copies everything waiting, then hides it all at once, so iOS only has to ask you one time.
    private func hideNext() {
        guard hider == nil, !hiding.isEmpty else { return }
        hider = Task {
            copyProblem = nil
            let had = vaultIDs
            let copied = await copy { [self] tried in hiding.map(\.id).filter { !tried.contains($0) } }
            // iOS can only ask you while Lasso is on screen.
            while isInBackground { try? await Task.sleep(for: .seconds(1)) }
            let wanted = hiding, ids = wanted.map(\.id).filter(copied.contains)
            let missed = wanted.count - ids.count
            if missed > 0 {
                errorMessage = "\(missed.of("item")) couldn't be copied for the vault, so Lasso left \(missed == 1 ? "it" : "them") in your camera roll. \(copyProblem ?? "Try again in a moment.")"
            }
            let done = ids.isEmpty ? [] : await finishHiding(ids, places: Dictionary(wanted.map { ($0.id, $0.vault) }, uniquingKeysWith: { a, _ in a }))
            VaultCopies.remove(copied.subtracting(done).subtracting(had))
            // Any added while iOS was asking are still waiting.
            let settled = Set(wanted.map(\.id))
            hiding.removeAll { settled.contains($0.id) }
            arrange()
            if !done.isEmpty { timesHidden += 1 }
            hider = nil
            hideNext()
        }
    }

    private func finishHiding(_ ids: [String], places: [String: Vault.ID]) async -> Set<String> {
        let assets = fetchAssets(ids)
        guard !assets.isEmpty else { return [] }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isHidden = true }
            }
            let hidden = Set(assets.map(\.localIdentifier))
            // A photo is only ever in the vault once, however many times you hide it.
            vault = assets.map { VaultItem(assetID: $0.localIdentifier, added: .now, taken: $0.creationDate, vault: places[$0.localIdentifier], duration: $0.mediaType == .video ? $0.duration : nil) } + vault.filter { !hidden.contains($0.assetID) }
            takeOut(hidden)
            syncVault()
            return hidden
        } catch where Self.isCancel(error) {
        } catch {
            errorMessage = "Couldn't move them: \(error.localizedDescription)"
        }
        return []
    }

    private static let hidingKey = "hiding"
    private func saveHiding() {
        UserDefaults.standard.set(hiding.isEmpty ? nil : try? JSONEncoder().encode(hiding), forKey: Self.hidingKey)
    }

    /// iOS locks the Hidden album behind Face ID by default, and then no app can
    /// see hidden photos, not even the app that hid them. Such photos just go
    /// missing from fetches, so anything we can't fetch must stay in the vault.
    var showUnlockHelp = false

    /// The ones iOS lets us see right now. None while the Hidden album is locked.
    private(set) var reachable: Set<String> = []
    var vaultIsLocked: Bool { !vault.isEmpty && reachable.isEmpty }

    /// Whether the vault has something to show for this one.
    func canShow(_ id: String) -> Bool { reachable.contains(id) || VaultCopies.has(id) }

    /// Why the last copies didn't work, in words you can act on.
    private(set) var copyProblem: String?

    private var copiers = 0
    /// Added to the total as soon as you hide them, before their turn comes.
    private var countedEarly = 0

    /// Returns the ones that now have a copy. Asks `waiting` for more until there are none, so photos can
    /// be added while it's going. Gives up if nothing is coming through.
    private func copy(_ waiting: (_ tried: Set<String>) -> [String]) async -> Set<String> {
        copiers += 1
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            copiers -= 1
            if copiers == 0 { copying = nil; countedEarly = 0; if !isScanning { UIApplication.shared.isIdleTimerDisabled = false } }
        }
        var copied: Set<String> = [], tried: Set<String> = [], failedInARow = 0
        while failedInARow < 8 {
            let ids = waiting(tried)
            guard !ids.isEmpty else { break }
            tried.formUnion(ids)
            copying = Copying(done: copying?.done ?? 0, total: (copying?.total ?? 0) + ids.count - countedEarly)
            countedEarly = 0
            let assets = await Task.detached { Self.assets(ids) }.value
            copying?.done += ids.count - assets.count // deleted, or out of reach
            await withTaskGroup(of: (String, VaultCopies.Outcome).self) { group in
                var queue = assets.makeIterator()
                for _ in 0..<4 { if let a = queue.next() { group.addTask { (a.localIdentifier, await VaultCopies.save(a)) } } }
                while let (id, outcome) = await group.next() {
                    if outcome == .saved { copied.insert(id); failedInARow = 0 } else if isInBackground || Date.now.timeIntervalSince(cameBack) < 5 {
                        tried.remove(id) // iOS stopped it because you left, so it gets another go
                        while isInBackground { try? await Task.sleep(for: .seconds(1)) }
                    } else {
                        failedInARow += 1
                        if case .failed(let why) = outcome { copyProblem = why } else { copyProblem = "iCloud is taking too long to send them. Try again on Wi-Fi." }
                    }
                    copying?.done += 1
                    if failedInARow < 8, let a = queue.next() { group.addTask { (a.localIdentifier, await VaultCopies.save(a)) } }
                }
            }
        }
        return copied
    }

    private var isCopyingMissing = false

    /// For photos hidden before Lasso kept copies. Only works while the Hidden album is unlocked.
    private func copyMissing(_ hidden: [PHAsset]) {
        let assets = hidden.filter { !VaultCopies.isComplete($0) }, missing = Set(assets.map(\.localIdentifier))
        guard !isCopyingMissing, !missing.isEmpty else { return }
        let byID = Dictionary(assets.map { ($0.localIdentifier, $0) }, uniquingKeysWith: { a, _ in a })
        isCopyingMissing = true
        Task {
            copyProblem = nil
            let copied = await copy { missing.subtracting($0).sorted() }
            isCopyingMissing = false
            vault = vault.map { item in
                var item = item
                guard let asset = byID[item.assetID] else { return item }
                if item.taken == nil { item.taken = asset.creationDate }
                item.duration = asset.mediaType == .video ? asset.duration : nil
                return item
            }
            // Any that left the vault meanwhile shouldn't keep a copy.
            VaultCopies.remove(missing.subtracting(vault.map(\.assetID)))
            // Some are often held up by leaving the app, so go round again while it's getting somewhere.
            if !copied.isEmpty, copied.count < assets.count { syncVault() }
        }
    }

    // MARK: - Different vaults

    /// The first one is always there. The rest are yours to add.
    private(set) var vaults = [Vault.main] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(vaults), forKey: "vaults") }
    }

    func items(in id: Vault.ID) -> [VaultItem] {
        vault.filter { item in (vaults.contains { $0.id == item.vault } ? item.vault : Vault.main.id) == id }
    }

    /// The same name twice means the same vault.
    func addVault(_ name: String) -> Vault.ID {
        if let same = vaults.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) { return same.id }
        let new = Vault(id: UUID(), name: name)
        vaults.append(new)
        return new.id
    }

    func rename(_ id: Vault.ID, to name: String) {
        guard let i = vaults.firstIndex(where: { $0.id == id }) else { return }
        vaults[i].name = name
    }

    /// Only the vault goes. Its photos move to the first one.
    func removeVault(_ id: Vault.ID) {
        guard id != Vault.main.id else { return }
        move(items(in: id), to: Vault.main.id)
        vaults.removeAll { $0.id == id }
    }

    func move(_ items: [VaultItem], to id: Vault.ID) {
        let moving = Set(items.map(\.assetID))
        vault = vault.map { item in
            var item = item
            if moving.contains(item.assetID) { item.vault = id }
            return item
        }
    }

    /// Returns the ones that were unhidden.
    @discardableResult
    func restore(_ items: [VaultItem]) async -> Set<String> {
        let assets = fetchAssets(items.map(\.assetID))
        if assets.count < items.count { showUnlockHelp = true }
        guard !assets.isEmpty else { return [] }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isHidden = false }
            }
            syncVault()
            return Set(assets.map(\.localIdentifier))
        } catch where Self.isCancel(error) {
        } catch {
            errorMessage = "Couldn't unhide them: \(error.localizedDescription)"
        }
        return []
    }

    /// Drops photos that are visible in the library again, including ones
    /// you unhid yourself in the Photos app.
    func syncVault() {
        let found = fetchAssets(vault.map(\.assetID))
        reachable = Set(found.filter(\.isHidden).map(\.localIdentifier))
        let visible = Set(found.filter { !$0.isHidden }.map(\.localIdentifier))
        if !visible.isEmpty { vault.removeAll { visible.contains($0.assetID) } }
        putBack()
        copyMissing(found.filter(\.isHidden))
    }

    /// Removes the list entry and Lasso's copy. The originals aren't touched.
    func forget(_ items: [VaultItem]) {
        let ids = Set(items.map(\.assetID))
        vault.removeAll { ids.contains($0.assetID) }
    }

    /// The only way photos in the vault get deleted. They go to Recently Deleted, and iOS asks
    /// you to confirm first.
    func delete(_ items: [VaultItem]) async {
        let assets = fetchAssets(items.map(\.assetID)).filter(\.isHidden)
        if assets.count < items.count { showUnlockHelp = true }
        guard !assets.isEmpty else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.deleteAssets(assets as NSArray)
            }
            let deleted = Set(assets.map(\.localIdentifier))
            vault.removeAll { deleted.contains($0.assetID) }
            syncVault()
        } catch where Self.isCancel(error) {
        } catch {
            errorMessage = "Nothing was deleted: \(error.localizedDescription)"
        }
    }

    /// Tapping "Don't Allow" on iOS's own prompt isn't an error.
    private static func isCancel(_ error: Error) -> Bool {
        (error as? PHPhotosError)?.code == .userCancelled
    }

    // MARK: - Helpers

    private func hasPhotoAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private func fetchAssets(_ ids: [String]) -> [PHAsset] { Self.assets(ids) }

    nonisolated private static func assets(_ ids: [String]) -> [PHAsset] {
        let options = PHFetchOptions()
        options.includeHiddenAssets = true
        var out: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options).enumerateObjects { a, _, _ in out.append(a) }
        return out
    }

    private static let vaultKey = "vault"
    private func saveVault() {
        UserDefaults.standard.set(try? JSONEncoder().encode(vault), forKey: Self.vaultKey)
    }
    private func loadVault() {
        if let data = UserDefaults.standard.data(forKey: Self.hidingKey), let waiting = try? JSONDecoder().decode([Hiding].self, from: data) {
            hiding = waiting
            hidingIDs = Set(waiting.map(\.id))
        }
        if let data = UserDefaults.standard.data(forKey: "vaults"), let saved = try? JSONDecoder().decode([Vault].self, from: data),
           saved.contains(where: { $0.id == Vault.main.id }) { vaults = saved }
        guard let data = UserDefaults.standard.data(forKey: Self.vaultKey),
              let items = try? JSONDecoder().decode([VaultItem].self, from: data) else { return }
        // Older versions could list the same photo more than once.
        var seen: Set<String> = []
        let once = items.sorted { $0.added > $1.added }.filter { seen.insert($0.assetID).inserted }
        vault = once
        vaultIDs = seen
        VaultCopies.removeAll(except: seen.union(hidingIDs))
        if once.count < items.count { saveVault() } // changes made while starting up aren't saved by themselves
    }
}

/// Loads photos, fetching them from the user's own iCloud when they aren't on
/// the phone. Gives up on a photo after `timeout` so one bad download can't
/// stall a scan.
enum PhotoLoader {
    static func load(_ asset: PHAsset, side: CGFloat, fill: Bool, useICloud: Bool, timeout: Double = 20) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat // one callback, never a blurry preview
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = useICloud
        let id = asset.localIdentifier
        options.progressHandler = { part, _, _, _ in PartDone.shared.update(id, part * 0.9) }
        return await request(timeout: timeout) { finish in
            PHImageManager.default().requestImage(
                for: asset, targetSize: CGSize(width: side, height: side),
                contentMode: fill ? .aspectFill : .aspectFit, options: options
            ) { image, _ in finish(image) }
        }
    }

    /// Waits for anything Photos hands back through a callback, such as a photo or video.
    static func request<Value>(timeout: Double, _ start: @escaping (@escaping (Value?) -> Void) -> PHImageRequestID) async -> Value? {
        let once = Once<Value>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.start(continuation)
                once.setRequest(start { once.finish($0) })
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.cancel() }
            }
        } onCancel: { once.cancel() }
    }

    /// Resumes its continuation exactly once, whichever of the result, the
    /// timeout or a cancellation comes first.
    private final class Once<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value?, Never>?
        private var request: PHImageRequestID?
        private var done = false

        func start(_ c: CheckedContinuation<Value?, Never>) {
            lock.lock()
            if done { lock.unlock(); c.resume(returning: nil); return }
            continuation = c
            lock.unlock()
        }

        func setRequest(_ id: PHImageRequestID) {
            lock.lock()
            let late = done
            request = id
            lock.unlock()
            if late { PHImageManager.default().cancelImageRequest(id) }
        }

        func finish(_ value: Value?) {
            lock.lock()
            let c = continuation
            continuation = nil
            done = true
            lock.unlock()
            c?.resume(returning: value)
        }

        func cancel() {
            lock.lock()
            let id = done ? nil : request
            lock.unlock()
            finish(nil)
            if let id { PHImageManager.default().cancelImageRequest(id) }
        }
    }
}
