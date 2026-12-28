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
    /// Everything you've taught the app, newest last, so any of it can be undone.
    private var lessons: [Lesson] = [] { didSet { saveSoon() } }
    /// The quick check, once there's something worth asking.
    var checkFaces: [CheckFace] = []
    private var checkDone = false
    /// What came of the last thing you taught it.
    var learned: Learned?
    struct Learned { let title: String, detail: String, undo: String }
    /// Photos the other clues point to, when their face alone doesn't.
    private var clueMatches: [String: Clues.Match] = [:]
    /// Photos settled by what else was taken that day. See `DayMatcher`.
    private var dayMatches: [String: DayMatcher.Match] = [:]
    /// Looked at and left unticked, which helps the app learn what isn't them.
    private var passed: Set<String> = []
    /// Unticked in an earlier scan, so not ticked again in the next one.
    private var leftOut: Set<String> = []
    /// The score means nothing until you've looked through the photos.
    var reviewed = false { didSet { saveSoon() } }
    /// Score at the moment photos were moved to the vault and left the lists.
    private var finalScore: Score?

    // Step 4: vault
    var vault: [VaultItem] = [] {
        didSet {
            // Once something leaves the vault, Lasso's copy of it goes too.
            VaultCopies.remove(Set(oldValue.map(\.assetID)).subtracting(vault.map(\.assetID)))
            saveVault()
        }
    }
    struct Copying {
        var done = 0
        let total: Int
    }
    /// Set while photos are being copied for the vault.
    private(set) var copying: Copying?
    var errorMessage: String?

    init() {
        loadVault()
        connectBackgroundScan()
        Task {
            await openSaved()
            saveSoon() // opening can re-sort the lists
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
        lessons = []; passed = []; leftOut = []; remembered = []
        // Old scores were measured against the old references.
        scored = []; total = 0; scanned = 0; skippedInCloud = 0; failed = 0
        resetSelection()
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
        var postponed = 0, inARow = 0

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
                if scanned >= 200, scanned.isMultiple(of: 50) { prepareCheck(atLeast: CheckPicker.count) }
                if !Task.isCancelled, let a = queue.next() { group.addTask { await Self.findFaces(a, cloud) } }
            }
        }
        scanSeconds = Date().timeIntervalSince(start)
        if !Task.isCancelled {
            if postponed > 0 { resumesOnReturn = true } else { finished = true }
        }
        prepareCheck(atLeast: CheckPicker.minimum)
        _ = recheck {}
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

    private var review: SavedScan.Review {
        .init(covers: done.count, selected: selected, autoPicked: autoPicked, lessons: lessons, moved: moved,
              checkDone: checkDone, reviewed: reviewed, finalScore: finalScore, finished: finished,
              skippedInCloud: skippedInCloud, failed: failed, sortedByDay: true, passed: passed, leftOut: leftOut)
    }

    private func keep(_ photo: Scored) {
        do { try saved?.add(photo) } catch { couldNotSave(error) }
    }

    /// Groups quick changes together, so a scan isn't saving constantly.
    private func saveSoon() {
        guard !isOpening, saved != nil, saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { saveNow() }
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard !isOpening else { return }
        do { try saved?.save(review) } catch { couldNotSave(error) }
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
        passed = review.passed ?? []; leftOut = review.leftOut ?? []; remembered = plan.remembered ?? []

        // "I've checked every list" was about lists that left obvious photos in Not sure, so ask again.
        // Anything you ticked, unticked or said wasn't them still stands.
        if review.sortedByDay != true, !passed.isEmpty { passed = []; reviewed = false; finalScore = nil }

        let known = person
        for (i, photo) in last.photos.enumerated() {
            done.insert(photo.assetID)
            if moved.contains(photo.assetID) {
                var photo = photo
                score(&photo, against: known)
                vaulted.append(photo)
                continue
            }
            if i >= review.covers { add(photo); continue } // arrived after the last save
            var photo = photo
            score(&photo, against: known)
            scored.append(photo)
        }
        scanned = done.count + skippedInCloud + failed
        total = finished ? scanned : max(plan.queue.count, scanned)
        saved = last.scan
        prepareCheck(atLeast: finished ? CheckPicker.minimum : CheckPicker.count)
        _ = recheck {}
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
        do { try SavedScan.delete() } catch { errorMessage = "The saved scan couldn't be deleted: \(error.localizedDescription)" }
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

    /// Scores against what we know right now, so lessons learned mid-scan count.
    private func add(_ found: Scored) {
        var photo = found
        score(&photo, against: person)
        scored.append(photo)
        guard isLikely(photo) else { return }
        if !leftOut.contains(photo.assetID) { selected.insert(photo.assetID) }
        if !taught.contains(photo.assetID) { autoPicked.insert(photo.assetID) }
    }

    private func score(_ photo: inout Scored, against person: FaceMatcher.Person) {
        let distances = photo.faces.map { person.distance(to: $0.print) }
        photo.best = distances.indices.min { distances[$0] < distances[$1] }
        photo.distance = photo.best.map { distances[$0] } ?? .infinity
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

    // The lists don't overlap, so each photo only needs checking once.
    var likely: [Scored] { sorted { isLikely($0) } }
    /// Unsure faces, and photos the other clues point to. Strongest first.
    var toCheck: [Scored] {
        scored.filter(isUnsure).map { ($0, strength($0)) }.sorted { $0.1 > $1.1 }.map(\.0)
    }
    var others: [Scored] { sorted { !isLikely($0) && !isUnsure($0) && !$0.faces.isEmpty } }
    /// Photos with someone in them come first, since the rest are mostly scenery.
    var noFace: [Scored] {
        let all = sorted { !isLikely($0) && !isUnsure($0) && $0.faces.isEmpty }
        return all.filter { $0.bodies?.isEmpty == false } + all.filter { $0.bodies?.isEmpty != false }
    }

    private func isUnsure(_ photo: Scored) -> Bool {
        !isLikely(photo) && (photo.distance <= FaceMatcher.checkCutoff || clueMatches[photo.assetID] != nil)
    }

    private func strength(_ photo: Scored) -> Float {
        // An unsure face runs from 0.8 down to 0.5, to sit alongside the clues.
        let face = photo.distance <= FaceMatcher.checkCutoff
            ? 0.5 + 0.3 * (FaceMatcher.checkCutoff - photo.distance) / (FaceMatcher.checkCutoff - FaceMatcher.likelyCutoff) : 0
        return max(face, clueMatches[photo.assetID]?.chance ?? 0)
    }

    /// The frame to show for a video: whichever one looked like them.
    func still(for item: Scored) -> Data? {
        if item.distance > FaceMatcher.checkCutoff, let time = clueMatches[item.assetID]?.time { return item.still(at: time) }
        return item.best.flatMap { item.faces[$0].still }
    }

    /// Photos from an older scan, which didn't look at the whole picture.
    var needsNewScan: Int { scored.count { $0.scenes == nil } }

    /// Photos they're in for certain: you said so, or we recognised their face.
    private var known: [Scored] {
        let unticked = newlyUnticked, taught = taught, ruledOut = ruledOut
        return (scored + vaulted + remembered).filter {
            taught.contains($0.assetID) || ($0.distance <= FaceMatcher.likelyCutoff
                && !ruledOut.contains($0.assetID) && !unticked.contains($0.assetID) && !leftOut.contains($0.assetID))
        }
    }

    private func findByClues() {
        let known = Set(known.map(\.assetID))
        clueMatches = [:]; dayMatches = [:]
        guard !known.isEmpty else { return }
        let ruledOut = ruledOut, photos = scored + vaulted + remembered, unticked = newlyUnticked.union(leftOut)
        dayMatches = DayMatcher.find(in: photos, person: person, known: known, blocked: ruledOut.union(passed.subtracting(selected).subtracting(autoPicked)), unticked: unticked)
        let certain = known.union(dayMatches.keys.filter { !unticked.contains($0) })
        let clues = Clues(photos: photos, known: certain, ruledOut: ruledOut,
                          passed: passed.subtracting(selected))
        let candidates = Set(scored.map(\.assetID)).subtracting(ruledOut)
        for match in clues.matches(for: candidates) { clueMatches[match.id] = match }
    }

    /// You've been through every list, so anything still unticked isn't them.
    func finishReview() {
        notePassed()
        reviewed = true
    }

    private func notePassed() { passed.formUnion(scored.map(\.assetID)); passed.subtract(selected) }

    private func isLikely(_ photo: Scored) -> Bool {
        if taught.contains(photo.assetID) { return true }
        guard !ruledOut.contains(photo.assetID) else { return false }
        return photo.distance <= FaceMatcher.likelyCutoff || dayMatches[photo.assetID] != nil || clueMatches[photo.assetID]?.isSameShot == true
    }

    private func sorted(_ include: (Scored) -> Bool) -> [Scored] {
        scored.filter(include).sorted { $0.distance < $1.distance }
    }

    private var person: FaceMatcher.Person {
        let chosen = references.filter { !oddReferences.contains($0.id) }.map(\.print)
        return .init(average: FaceMatcher.average(chosen), examples: chosen + lessons.flatMap(\.them),
                     notThem: lessons.flatMap(\.notThem))
    }

    /// Photos are ticked as the scan finds them. See `add`.
    private func resetSelection() {
        autoPicked = []
        selected = []
        checkFaces = []
        clueMatches = [:]; dayMatches = [:]
        checkDone = false
        reviewed = false
        finalScore = nil
        learned = nil
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    // MARK: - Learning from you

    private var taught: Set<String> { lessons.reduce(into: []) { $0.formUnion($1.confirmed) } }
    var hasBeenTaught: Bool { !lessons.isEmpty }
    private var ruledOut: Set<String> { lessons.reduce(into: []) { $0.formUnion($1.ruledOut) } }

    /// Photos you ticked that the app missed and hasn't learned from yet.
    var newlyTicked: Set<String> { selected.subtracting(autoPicked).subtracting(taught) }
    /// Photos you unticked. That could mean "not them" or "I want to keep this",
    /// so nothing is learned until you say which.
    var newlyUnticked: Set<String> { autoPicked.subtracting(selected).subtracting(ruledOut) }

    var canUndo: Bool { !lessons.isEmpty && learned != nil }

    /// Re-checks every photo after what we know has changed. Returns how many are newly
    /// likely. Anything you've ticked or unticked yourself is left alone.
    private func recheck(after change: () -> Void) -> Int {
        let before = Set(scored.filter(isLikely).map(\.assetID))
        change()
        let updated = person
        for i in scored.indices { score(&scored[i], against: updated) }
        for i in vaulted.indices { score(&vaulted[i], against: updated) }
        findByClues()
        let now = Set(scored.filter(isLikely).map(\.assetID))

        let gained = now.subtracting(before).subtracting(autoPicked).subtracting(taught)
        let lost = autoPicked.subtracting(now).subtracting(ruledOut)
        autoPicked = autoPicked.union(gained).subtracting(lost)
        selected = selected.union(gained.subtracting(leftOut)).subtracting(lost)
        if !gained.isEmpty { reviewed = false }
        return gained.count
    }

    /// Learns from everything in the photos you ticked, then looks for more.
    func learnFromTicked() {
        let teach = newlyTicked
        guard !teach.isEmpty else { return }
        let unsure = Set(toCheck.map(\.assetID))
        let found = recheck { lessons.append(lesson(from: teach)) }
        learned = Learned(title: found == 0 ? "Thanks, Lasso will remember that" : "Found \(found.formatted()) more",
                          detail: [found == 0 ? "No new matches this time." : "Added to Likely them.", unsureNews(since: unsure)].compactMap { $0 }.joined(separator: " "),
                          undo: "Undo this")
    }

    /// The faces are learned here. Clothes, hair, place and the rest come from the
    /// photos themselves, once they're confirmed. See `Clues`.
    private func lesson(from ids: Set<String>) -> Lesson {
        let known = person
        var lesson = Lesson(confirmed: ids)
        for photo in scored where ids.contains(photo.assetID) {
            let distances = photo.faces.map { known.distance(to: $0.print) }
            // The face might be a friend's, with them facing away next to it.
            let someoneHidden = photo.bodies?.contains { $0.face == nil } == true
            if someoneHidden, photo.distance > FaceMatcher.checkCutoff { continue }
            // With several faces we only learn one if it's clearly the closest.
            guard let best = distances.indices.min(by: { distances[$0] < distances[$1] }),
                  photo.otherPeople(than: best).allSatisfy({ distances[$0] - distances[best] > 0.15 }) else { continue }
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
    func learnFromUnticked() {
        let wrong = newlyUnticked
        guard !wrong.isEmpty else { return }
        let faces = scored.filter { wrong.contains($0.assetID) }.flatMap(\.faces).map(\.print)
        let before = likely.count
        _ = recheck { lessons.append(Lesson(notThem: faces, ruledOut: wrong)) }
        let removed = max(0, before - likely.count - wrong.count)
        learned = Learned(title: "Got it, not them",
                          detail: removed == 0 ? "" : "Lasso also took out \(removed.formatted()) more that looked the same.", undo: "Undo this")
    }

    // MARK: - Quick check

    private func prepareCheck(atLeast minimum: Int) {
        guard checkFaces.isEmpty, !checkDone else { return }
        let settled = taught.union(ruledOut)
        let faces = CheckPicker.pick(from: scored, person: person, isLikely: isLikely,
                                     isSettled: { settled.contains($0.assetID) })
        if faces.count >= minimum { checkFaces = faces }
    }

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
        let found = recheck { lessons.append(lesson) }
        selected.formUnion(lesson.ticked)
        reviewed = false
        learned = Learned(title: found == 0 ? "Thanks, that helps" : "Your answers found \(found.formatted()) more",
                          detail: [unsureNews(since: unsure), isScanning ? "Lasso will use your answers for the rest of the scan." : nil].compactMap { $0 }.joined(separator: " "),
                          undo: "Undo my answers")
    }

    /// Takes back the last thing you taught the app, and everything it led to.
    func undoLesson() {
        guard let last = lessons.last else { return }
        _ = recheck { lessons.removeLast() }
        selected.subtract(last.ticked)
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
                            wrong: autoPicked.subtracting(selected).count)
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
        moved.formUnion(ids)
        vaulted += going
        scored.removeAll { ids.contains($0.assetID) }
        selected.subtract(ids); autoPicked.subtract(ids)
        saveNow()
    }

    // MARK: - Vault

    /// Hides the photos. They stay hidden until you unhide or delete them.
    /// iOS will ask you to confirm.
    /// Returns the ones that were hidden.
    @discardableResult
    func moveToVault(_ ids: [String], into place: Vault.ID = Vault.main.id) async -> Set<String> {
        let found = fetchAssets(ids)
        guard !found.isEmpty else {
            if !ids.isEmpty { errorMessage = "Those photos are already hidden, or aren't in your library any more." }
            return []
        }
        guard copying == nil else { return [] }
        // Copy first, because once they're hidden iOS may not let Lasso see them.
        let had = Set(vault.map(\.assetID)), copied = await copy(found)
        let assets = found.filter { copied.contains($0.localIdentifier) }, missed = ids.count - assets.count
        if missed > 0 {
            errorMessage = "\(missed.of("item")) couldn't be copied for the vault, so Lasso left \(missed == 1 ? "it" : "them") in your camera roll. \(copyProblem ?? "Try again in a moment.")"
        }
        guard !assets.isEmpty else { return [] }
        var isHidden = false
        defer { if !isHidden { VaultCopies.remove(copied.subtracting(had)) } }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isHidden = true }
            }
            isHidden = true
            let hidden = Set(assets.map(\.localIdentifier))
            // A photo is only ever in the vault once, however many times you hide it.
            vault = assets.map { VaultItem(assetID: $0.localIdentifier, added: .now, taken: $0.creationDate, vault: place) } + vault.filter { !hidden.contains($0.assetID) }
            takeOut(hidden)
            syncVault()
            return hidden
        } catch where Self.isCancel(error) {
        } catch {
            errorMessage = "Couldn't move them: \(error.localizedDescription)"
        }
        return []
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

    /// Returns the ones that now have a copy. Gives up if nothing is coming through.
    private func copy(_ assets: [PHAsset]) async -> Set<String> {
        copying = Copying(total: assets.count)
        copyProblem = nil
        UIApplication.shared.isIdleTimerDisabled = true
        defer { copying = nil; if !isScanning { UIApplication.shared.isIdleTimerDisabled = false } }
        var copied: Set<String> = [], failedInARow = 0
        await withTaskGroup(of: (String, VaultCopies.Outcome).self) { group in
            var queue = assets.makeIterator()
            for _ in 0..<4 { if let a = queue.next() { group.addTask { (a.localIdentifier, await VaultCopies.save(a)) } } }
            while let (id, outcome) = await group.next() {
                switch outcome {
                case .saved: copied.insert(id); failedInARow = 0
                case .tooSlow: failedInARow += 1; copyProblem = "iCloud is taking too long to send them. Try again on Wi-Fi."
                case .failed(let why): failedInARow += 1; copyProblem = why
                }
                copying?.done += 1
                if failedInARow < 8, let a = queue.next() { group.addTask { (a.localIdentifier, await VaultCopies.save(a)) } }
            }
        }
        return copied
    }

    /// For photos hidden before Lasso kept copies. Only works while the Hidden album is unlocked.
    private func copyMissing() {
        let missing = Set(reachable.filter { !VaultCopies.has($0) })
        guard copying == nil, !missing.isEmpty else { return }
        let assets = fetchAssets(Array(missing))
        let taken = Dictionary(assets.map { ($0.localIdentifier, $0.creationDate) }, uniquingKeysWith: { a, _ in a })
        copying = Copying(total: assets.count)
        Task {
            let copied = await copy(assets)
            vault = vault.map { item in
                var item = item
                if item.taken == nil { item.taken = taken[item.assetID] ?? nil }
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

    func restore(_ items: [VaultItem]) async {
        let assets = fetchAssets(items.map(\.assetID))
        if assets.count < items.count { showUnlockHelp = true }
        guard !assets.isEmpty else { return }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                for asset in assets { PHAssetChangeRequest(for: asset).isHidden = false }
            }
            syncVault()
        } catch where Self.isCancel(error) {
        } catch {
            errorMessage = "Couldn't unhide them: \(error.localizedDescription)"
        }
    }

    /// Drops photos that are visible in the library again, including ones
    /// you unhid yourself in the Photos app.
    func syncVault() {
        let found = fetchAssets(vault.map(\.assetID))
        reachable = Set(found.filter(\.isHidden).map(\.localIdentifier))
        let visible = Set(found.filter { !$0.isHidden }.map(\.localIdentifier))
        if !visible.isEmpty { vault.removeAll { visible.contains($0.assetID) } }
        copyMissing()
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

    private func fetchAssets(_ ids: [String]) -> [PHAsset] {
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
        if let data = UserDefaults.standard.data(forKey: "vaults"), let saved = try? JSONDecoder().decode([Vault].self, from: data),
           saved.contains(where: { $0.id == Vault.main.id }) { vaults = saved }
        guard let data = UserDefaults.standard.data(forKey: Self.vaultKey),
              let items = try? JSONDecoder().decode([VaultItem].self, from: data) else { return }
        // Older versions could list the same photo more than once.
        var seen: Set<String> = []
        let once = items.sorted { $0.added > $1.added }.filter { seen.insert($0.assetID).inserted }
        vault = once
        VaultCopies.removeAll(except: seen)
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
