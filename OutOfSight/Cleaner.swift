import Photos
import SwiftUI

/// Works out what's in the photo library and what might be worth clearing.
@Observable @MainActor
final class Cleaner {
    struct Item: Identifiable, Sendable {
        let id: String
        let date: Date?
        let modified: Date?
        /// Seconds, for videos only.
        let duration: Double?
        let isScreenshot: Bool
        let isFavourite: Bool
        let canDelete: Bool
        let pixels: Int
        var bytes: Int?
        var isVideo: Bool { duration != nil }
    }

    /// Photos where you'd probably only want one. The best comes first.
    struct Match: Identifiable, Sendable {
        let ids: [String]
        let isCopies: Bool
        var id: String { ids[0] }
        var extras: ArraySlice<String> { ids.dropFirst() }
    }

    enum Category: String, CaseIterable, Identifiable {
        case lookalikes = "Copies & lookalikes", screenshots = "Screenshots", videos = "Videos", bad = "Blurry & bad shots"
        var id: Self { self }
    }

    private(set) var items: [Item] = [] // newest first
    private(set) var byID: [String: Item] = [:]
    private(set) var matches: [Match] = []
    private(set) var screenshots: [Item] = [] // oldest first
    private(set) var videos: [Item] = [] // biggest first, or longest where sizes aren't known
    private(set) var bad: [Item] = []
    private(set) var noAccess = false
    private(set) var isChecking = false
    private(set) var checked = 0
    private(set) var toCheck = 0
    private(set) var hasChecked = false
    /// Photos too small or only in iCloud, with nothing on the phone to look at.
    private(set) var unread = 0
    private(set) var cleared = UserDefaults.standard.integer(forKey: "clearedCount")
    private(set) var clearedBytes = UserDefaults.standard.integer(forKey: "clearedBytes")
    var problem: String?

    private var facts: [String: Facts] = [:]
    private var openedFacts = false
    private var showing = 0
    private var kept = Set(UserDefaults.standard.stringArray(forKey: "keptPhotos") ?? [])
    var keptCount: Int { kept.count }

    private(set) var photoCount = 0
    private(set) var videoCount = 0
    private(set) var bytes = 0

    /// What a tile on Home shows. Worked out once, not each time Home redraws.
    struct Summary { let cover: String, count: Int, bytes: Int }
    private(set) var summaries: [Category: Summary] = [:]

    func fault(_ id: String) -> Look.Fault? { facts[id]?.look?.fault }

    func count(_ category: Category) -> Int {
        switch category {
        case .lookalikes: matches.reduce(0) { $0 + $1.extras.count }
        case .screenshots: screenshots.count
        case .videos: videos.count
        case .bad: bad.count
        }
    }

    func ids(_ category: Category) -> [String] {
        switch category {
        case .lookalikes: matches.flatMap(\.extras)
        case .screenshots: screenshots.map(\.id)
        case .videos: videos.map(\.id)
        case .bad: bad.map(\.id)
        }
    }

    func bytes(of ids: some Sequence<String>) -> Int { ids.reduce(0) { $0 + (byID[$1]?.bytes ?? 0) } }

    /// Such as "1.2 GB", or nil if none of their sizes are known.
    func size(of ids: some Sequence<String>) -> String? {
        let bytes = bytes(of: ids)
        return bytes > 0 ? bytes.asSize : nil
    }

    // MARK: - Checking

    /// Reads the library, then checks anything new. Runs on the phone and never downloads from iCloud.
    func load() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        noAccess = status != .authorized && status != .limited
        guard !noAccess else { return }
        if !openedFacts { facts = await Task.detached { FactsFile.open() }.value; openedFacts = true }
        await show { Self.read() }

        let (now, known) = (items, facts)
        let new = await Task.detached { now.filter { item in known[item.id].map { $0.modified != item.modified } ?? true } }.value
        checked = 0; toCheck = new.count
        for start in stride(from: 0, to: new.count, by: 24) {
            let batch = Array(new[start..<min(start + 24, new.count)])
            facts.merge(await Task.detached(priority: .utility) { await Self.examine(batch) }.value) { $1 }
            checked += batch.count
            if start % 1200 == 0, start > 0 { await saveFacts() }
        }

        // Apple's image model is slower, so it only looks at photos taken within a minute of another.
        let (everything, looks) = (items, facts)
        let close = await Task.detached { Self.closeTogether(everything).filter { looks[$0]?.look != nil && looks[$0]?.scene == nil } }.value
        for start in stride(from: 0, to: close.count, by: 12) {
            let batch = Array(close[start..<min(start + 12, close.count)])
            for (id, scene) in await Task.detached(priority: .utility, operation: { await Self.scenes(batch) }).value { facts[id]?.scene = scene }
        }
        let sized = await fillInSizes()
        if !new.isEmpty || !close.isEmpty || sized {
            let here = Set(items.map(\.id))
            facts = facts.filter { here.contains($0.key) }
            await saveFacts()
        }
        await sortOut()
        hasChecked = true
    }

    private func saveFacts() async {
        let facts = facts
        await Task.detached(priority: .utility) { FactsFile.save(facts) }.value
    }

    private func show(_ read: @escaping @Sendable () -> [Item]) async {
        showing += 1
        let mine = showing, facts = facts
        let (all, index) = await Task.detached(priority: .userInitiated) {
            let all = read().map { item in
                var item = item
                item.bytes = facts[item.id]?.bytes
                return item
            }
            return (all, Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }))
        }.value
        guard mine == showing else { return } // a newer one is on its way, perhaps after a delete
        items = all; byID = index
        videoCount = all.count { $0.isVideo }
        photoCount = all.count - videoCount
        bytes = all.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    private struct Sorted: Sendable {
        var screenshots: [Item] = [], videos: [Item] = [], bad: [Item] = [], matches: [Match] = [], unread = 0
    }

    private func sortOut() async {
        let now = items
        await show { now }
        let (items, byID, facts, kept) = (items, byID, facts, kept)
        let sorted = await Task.detached(priority: .userInitiated) { Self.sort(items, byID: byID, facts: facts, kept: kept) }.value
        // Something may have been deleted or kept meanwhile. That asks for its own fresh sort.
        guard self.kept == kept, self.items.count == items.count else { return }
        screenshots = sorted.screenshots; videos = sorted.videos; bad = sorted.bad
        unread = sorted.unread; matches = sorted.matches
        summaries = Dictionary(uniqueKeysWithValues: Category.allCases.compactMap { category in
            let ids = ids(category)
            return ids.first.map { (category, Summary(cover: $0, count: ids.count, bytes: bytes(of: ids))) }
        })
    }

    nonisolated private static func sort(_ items: [Item], byID: [String: Item], facts: [String: Facts], kept: Set<String>) -> Sorted {
        var out = Sorted()
        let open = items.filter { $0.canDelete && !kept.contains($0.id) }
        out.screenshots = open.filter(\.isScreenshot).reversed()
        out.videos = open.filter { $0.isVideo && !$0.isScreenshot }.sorted { ($0.bytes ?? 0, $0.duration ?? 0) > ($1.bytes ?? 0, $1.duration ?? 0) }
        out.bad = open.filter { !$0.isScreenshot && !$0.isFavourite && !$0.isVideo && facts[$0.id]?.look?.fault != nil }
        out.unread = items.count { !$0.isVideo && facts[$0.id]?.look == nil }

        let photos = items.compactMap { item in
            item.canDelete ? facts[item.id]?.look.map {
                Lookalikes.Photo(id: item.id, date: item.date, isScreenshot: item.isScreenshot, look: $0, scene: facts[item.id]?.scene?.floats)
            } : nil
        }
        func size(_ match: Match) -> Int { match.extras.reduce(0) { $0 + (byID[$1]?.bytes ?? 0) } }
        out.matches = Lookalikes.groups(in: photos).compactMap { group in
            let members = group.map { photos[$0] }.sorted { better($0, $1, byID) }
            guard !members.allSatisfy({ kept.contains($0.id) }) else { return nil }
            return Match(ids: members.map(\.id), isCopies: members.dropFirst().allSatisfy { $0.look.isCopy(of: members[0].look, strict: false) })
        }.sorted { size($0) > size($1) }
        return out
    }

    /// Favourites win, then the bigger picture, then the crisper one, then the original.
    nonisolated private static func better(_ a: Lookalikes.Photo, _ b: Lookalikes.Photo, _ byID: [String: Item]) -> Bool {
        guard let x = byID[a.id], let y = byID[b.id] else { return a.id < b.id }
        if x.isFavourite != y.isFavourite { return x.isFavourite }
        let size = Double(x.pixels) / Double(max(y.pixels, 1))
        if size > 1.2 || size < 0.83 { return size > 1 }
        let sharpA = a.look.sharp ?? 0, sharpB = b.look.sharp ?? 0
        if sharpA != sharpB { return sharpA > sharpB }
        if x.date != y.date { return (x.date ?? .distantFuture) < (y.date ?? .distantFuture) }
        return a.id < b.id
    }

    // MARK: - Deciding

    /// Kept photos stop being suggested.
    func keep(_ ids: some Sequence<String>) {
        kept.formUnion(ids)
        UserDefaults.standard.set(Array(kept), forKey: "keptPhotos")
        Task { await sortOut() }
    }

    func forgetKept() {
        kept = []
        UserDefaults.standard.removeObject(forKey: "keptPhotos")
        Task { await sortOut() }
    }

    /// Sends photos to Recently Deleted. iOS always asks first. Returns the ones that went.
    func delete(_ ids: [String]) async -> Set<String> {
        var assets: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            if asset.canPerform(.delete) { assets.append(asset) }
        }
        guard !assets.isEmpty else { return [] }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets(assets as NSArray) }
        } catch where (error as? PHPhotosError)?.code == .userCancelled {
            return []
        } catch {
            problem = "Nothing was deleted: \(error.localizedDescription)"
            return []
        }
        let gone = Set(assets.map(\.localIdentifier))
        cleared += gone.count
        clearedBytes += bytes(of: gone)
        UserDefaults.standard.set(cleared, forKey: "clearedCount")
        UserDefaults.standard.set(clearedBytes, forKey: "clearedBytes")
        items.removeAll { gone.contains($0.id) }
        await sortOut()
        return gone
    }

    // MARK: - Reading, away from the main thread

    nonisolated private static func read() -> [Item] {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType IN %@", [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
        var out: [Item] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            let kind = asset.mediaSubtypes
            out.append(Item(id: asset.localIdentifier, date: asset.creationDate, modified: asset.modificationDate,
                            duration: asset.mediaType == .video ? asset.duration : nil,
                            isScreenshot: kind.contains(.photoScreenshot) || (asset.mediaType == .video && kind.contains(.videoScreenRecording)),
                            isFavourite: asset.isFavorite, canDelete: asset.canPerform(.delete),
                            pixels: asset.pixelWidth * asset.pixelHeight))
        }
        return out
    }

    nonisolated private static func closeTogether(_ items: [Item]) -> [String] {
        let photos = items.filter { !$0.isVideo && !$0.isScreenshot && $0.date != nil }
        var out: Set<String> = []
        for (a, b) in zip(photos, photos.dropFirst()) where a.date!.timeIntervalSince(b.date!) <= Lookalikes.window { out.insert(a.id); out.insert(b.id) }
        return photos.map(\.id).filter(out.contains)
    }

    nonisolated private static func assets(_ ids: [String]) -> [PHAsset] {
        var out: [PHAsset] = []
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in out.append(asset) }
        return out
    }

    nonisolated private static func examine(_ batch: [Item]) async -> [String: Facts] {
        await withTaskGroup(of: (String, Facts).self) { group in
            for asset in assets(batch.map(\.id)) {
                group.addTask {
                    var look: Look?
                    if asset.mediaType == .image, let image = await onPhone(asset, side: 360)?.uprightCGImage(maxDimension: 360) { look = Look(image) }
                    return (asset.localIdentifier, Facts(modified: asset.modificationDate, bytes: size(of: asset), look: look, scene: nil))
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    nonisolated private static func scenes(_ ids: [String]) async -> [(String, Halves)] {
        var out: [(String, Halves)] = []
        for asset in assets(ids) {
            guard let image = await onPhone(asset, side: 600)?.uprightCGImage(maxDimension: 600),
                  let scene = try? BodyMatcher.scene(of: image) else { continue }
            out.append((asset.localIdentifier, Halves(scene)))
        }
        return out
    }

    /// The best picture already on the phone: the photo itself, or just its thumbnail if the rest is in iCloud.
    nonisolated private static func onPhone(_ asset: PHAsset, side: CGFloat) async -> UIImage? {
        if let image = await PhotoLoader.load(asset, side: side, fill: false, useICloud: false) { return image }
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        options.isNetworkAccessAllowed = false
        return await PhotoLoader.request(timeout: 10) { finish in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFit, options: options) { image, _ in finish(image) }
        }
    }

    /// Everything stored for a photo or video, such as the original, edits and a Live Photo's clip.
    /// Nil when it isn't known: Apple only gives sizes from iOS 27, and new ones can take a moment.
    nonisolated private static func size(of asset: PHAsset) -> Int? {
        guard #available(iOS 27, *) else { return nil }
        let sizes = PHAssetResource.assetResources(for: asset).compactMap(\.dataSize)
        return sizes.isEmpty ? nil : sizes.reduce(0, +)
    }

    /// Asks again about recent photos and videos that had no size yet.
    private func fillInSizes() async -> Bool {
        guard #available(iOS 27, *) else { return false }
        let recent = Date.now.addingTimeInterval(-7 * 86400)
        let missing = items.filter { ($0.date ?? .distantPast) > recent && facts[$0.id] != nil && facts[$0.id]?.bytes == nil }.map(\.id)
        guard !missing.isEmpty else { return false }
        let found = await Task.detached(priority: .utility) {
            Self.assets(missing).compactMap { asset in Self.size(of: asset).map { (asset.localIdentifier, $0) } }
        }.value
        for (id, bytes) in found { facts[id]?.bytes = bytes }
        return !found.isEmpty
    }
}

/// What was learned about one photo or video, kept so it's only checked once.
struct Facts: Codable, Sendable {
    let modified: Date?
    var bytes: Int?
    let look: Look?
    var scene: Halves?
}

/// Numbers stored at half size.
struct Halves: Codable, Sendable {
    private let data: Data
    init(_ values: [Float]) { data = values.map { Float16($0) }.withUnsafeBufferPointer { Data(buffer: $0) } }
    var floats: [Float] { data.withUnsafeBytes { $0.bindMemory(to: Float16.self).map { Float($0) } } }
}

/// Lives with the caches: losing it only means checking the photos again.
private enum FactsFile {
    static let url = URL.cachesDirectory.appending(path: "photo-facts-1.plist")
    static func open() -> [String: Facts] {
        (try? Data(contentsOf: url)).flatMap { try? PropertyListDecoder().decode([String: Facts].self, from: $0) } ?? [:]
    }
    static func save(_ facts: [String: Facts]) {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try? encoder.encode(facts).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

extension Int {
    /// Such as "1.2 GB".
    var asSize: String {
        let units = ["KB", "MB", "GB", "TB"]
        var value = self > 0 ? Swift.max(1, Double(self) / 1000) : 0, unit = 0
        while value >= 999.5, unit < units.count - 1 { value /= 1000; unit += 1 }
        return value.formatted(.number.precision(.fractionLength(value < 10 && unit > 0 ? 1 : 0))) + " " + units[unit]
    }
}
