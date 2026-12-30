import Foundation

/// One thing you taught the app.
struct Lesson: Codable {
    var them: [FacePrint] = []
    var notThem: [FacePrint] = []
    /// Photos you confirmed, and photos you ruled out.
    var confirmed: Set<String> = []
    var ruledOut: Set<String> = []
    /// Confirmed photos that this lesson ticked for you.
    var ticked: Set<String> = []
}

/// Keeps a scan on this phone, so closing the app loses nothing.
///
/// Results are added to the end of a file as they arrive, which stays quick however
/// big the scan gets. A photo that never made it into the file just gets scanned again.
struct SavedScan {
    /// Fixed when the scan starts.
    struct Plan: Codable {
        var id = UUID()
        var references: [SavedReference]
        /// Everything to scan, in order.
        var queue: [String]
        var scanLimit: Int
        var onePeriod: Bool
        var periodStart: Date
        var periodEnd: Date
        var useICloud: Bool
        var includeVideos: Bool
        /// Photos of them from earlier scans that are in the vault now, so what they show
        /// still counts. Optional so that older saved scans still open.
        var remembered: [Scored]?
    }

    struct SavedReference: Codable {
        let id: UUID
        let face: Data
        let print: FacePrint
        let assetID: String?
    }

    /// Changes as you review.
    struct Review: Codable {
        /// How many results this covers. Later ones haven't been ticked or not yet.
        var covers = 0
        var selected: Set<String> = []
        var autoPicked: Set<String> = []
        var lessons: [Lesson] = []
        /// Moved to the vault, so no longer in the lists.
        var moved: Set<String> = []
        var checkDone = false
        var reviewed = false
        var finalScore: AppModel.Score?
        var finished = false
        var skippedInCloud = 0
        var failed = 0
        // Optional so that older saved scans still open.
        /// True once the lists have been sorted with `DayMatcher`. Nil before that existed.
        var sortedByDay: Bool?
        /// Looked at and left unticked.
        var passed: Set<String>?
        /// Unticked in an earlier scan.
        var leftOut: Set<String>?
        /// Ticked by you, one at a time.
        var byHand: Set<String>?
        /// Unhidden in bulk, so being unticked doesn't mean you said no.
        var setAside: Set<String>?
    }

    let plan: Plan
    private let results: FileHandle

    // MARK: - Files

    private static let folder = URL.applicationSupportDirectory.appending(path: "Scan")
    private static let planFile = folder.appending(path: "plan.plist")
    private static func resultsFile(_ id: UUID) -> URL { folder.appending(path: "\(id).results") }
    private static func reviewFile(_ id: UUID) -> URL { folder.appending(path: "\(id).review") }

    /// Encrypted, but still usable during a scan after the phone locks.
    private static let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    private static func encode(_ value: some Encodable) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(value)
    }

    /// Starts a new save. The old one is only replaced once the new one is in place.
    init(starting plan: Plan, review: Review) throws {
        var folder = Self.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true // faces stay on this phone, not in iCloud backups
        try folder.setResourceValues(values)

        let file = Self.resultsFile(plan.id)
        try Data().write(to: file, options: Self.options)
        try Self.encode(review).write(to: Self.reviewFile(plan.id), options: Self.options)
        try Self.encode(plan).write(to: Self.planFile, options: Self.options)
        self.plan = plan
        results = try FileHandle(forWritingTo: file)

        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where old.lastPathComponent != Self.planFile.lastPathComponent && !old.lastPathComponent.hasPrefix(plan.id.uuidString) {
            try? FileManager.default.removeItem(at: old)
        }
    }

    private init(plan: Plan, results: FileHandle) {
        self.plan = plan
        self.results = results
    }

    func add(_ photo: Scored) throws {
        let data = try Self.encode(photo)
        var length = UInt32(data.count).littleEndian
        try results.write(contentsOf: Data(bytes: &length, count: 4) + data)
    }

    func save(_ review: Review) throws {
        try Self.encode(review).write(to: Self.reviewFile(plan.id), options: Self.options)
    }

    static func delete() throws {
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        try FileManager.default.removeItem(at: folder)
    }

    /// The last scan, if there is one.
    static func open() -> (scan: SavedScan, review: Review, photos: [Scored])? {
        let decoder = PropertyListDecoder()
        guard let plan = try? decoder.decode(Plan.self, from: Data(contentsOf: planFile)),
              let data = try? Data(contentsOf: resultsFile(plan.id)),
              let file = try? FileHandle(forWritingTo: resultsFile(plan.id)) else { return nil }
        let review = (try? decoder.decode(Review.self, from: Data(contentsOf: reviewFile(plan.id)))) ?? Review()

        var photos: [Scored] = []
        var end = 0
        while end + 4 <= data.count {
            let length = data[end..<end + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
            guard end + 4 + length <= data.count,
                  let photo = try? decoder.decode(Scored.self, from: data[(end + 4)..<(end + 4 + length)]) else { break }
            photos.append(photo)
            end += 4 + length
        }
        // The app may have been closed halfway through writing the last one.
        do { try file.truncate(atOffset: UInt64(end)) } catch { return nil }
        return (SavedScan(plan: plan, results: file), review, photos)
    }
}

// Face numbers are stored as raw bytes. As a list they'd take several times the space.
extension Scored.Face: Codable {
    private enum Key: CodingKey { case print, box, time, still }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        let bytes = try values.decode(Data.self, forKey: .print)
        var numbers = FacePrint(repeating: 0, count: bytes.count / MemoryLayout<Float>.size)
        _ = numbers.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
        self.init(print: numbers, box: try values.decode(CGRect.self, forKey: .box),
                  time: try values.decodeIfPresent(Double.self, forKey: .time),
                  still: try values.decodeIfPresent(Data.self, forKey: .still))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(print.withUnsafeBytes { Data($0) }, forKey: .print)
        try values.encode(box, forKey: .box)
        try values.encodeIfPresent(time, forKey: .time)
        try values.encodeIfPresent(still, forKey: .still)
    }
}

extension BodyMatcher.Outfit: Codable {
    private enum Key: CodingKey { case pattern, colours }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self.init(pattern: [Float](halfSize: try values.decode(Data.self, forKey: .pattern)),
                  colours: [Float](halfSize: try values.decode(Data.self, forKey: .colours)))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(pattern.halfSize, forKey: .pattern)
        try values.encode(colours.halfSize, forKey: .colours)
    }
}

extension Scored.Scene: Codable {
    private enum Key: CodingKey { case print, time }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: Key.self)
        self.init(print: [Float](halfSize: try values.decode(Data.self, forKey: .print)),
                  time: try values.decodeIfPresent(Double.self, forKey: .time))
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: Key.self)
        try values.encode(print.halfSize, forKey: .print)
        try values.encodeIfPresent(time, forKey: .time)
    }
}

/// Clothes and scenes don't need full precision, so they're saved at half the size.
private extension [Float] {
    var halfSize: Data { map(Float16.init).withUnsafeBytes { Data($0) } }

    init(halfSize bytes: Data) {
        var half = [Float16](repeating: 0, count: bytes.count / MemoryLayout<Float16>.size)
        _ = half.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
        self = half.map(Float.init)
    }
}
