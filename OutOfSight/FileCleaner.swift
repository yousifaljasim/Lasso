import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

struct FileItem: Identifiable, Hashable, Sendable {
    let url: URL
    let folder: String
    let bytes: Int
    let changed: Date
    let kind: Kind
    /// False if it's in iCloud and hasn't been downloaded.
    let isHere: Bool
    var id: String { url.path }
    var name: String { url.lastPathComponent }

    enum Kind: String, CaseIterable, Sendable {
        case pdf = "PDFs", image = "Images", video = "Videos", audio = "Audio", document = "Documents", zip = "Zips", other = "Other"

        init(_ type: UTType?) {
            guard let type else { self = .other; return }
            let documents: [UTType] = [.text, .presentation, .spreadsheet, .compositeContent, .epub]
            self = if type.conforms(to: .pdf) { .pdf } else if type.conforms(to: .image) { .image }
                else if type.conforms(to: .audio) { .audio } else if type.conforms(to: .audiovisualContent) { .video }
                else if type.conforms(to: .archive) { .zip } else if documents.contains(where: type.conforms) { .document } else { .other }
        }

        var icon: String {
            switch self {
            case .pdf: "doc.richtext.fill"
            case .image: "photo.fill"
            case .video: "film.fill"
            case .audio: "waveform"
            case .document: "doc.text.fill"
            case .zip: "doc.zipper"
            case .other: "doc.fill"
            }
        }
    }
}

/// The work on files that doesn't touch the screen.
enum FileWork {
    /// Everything inside a folder, however deep. Bundles such as Pages documents count as one file.
    static func list(_ folder: URL, id: String) -> [FileItem] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey,
                                         .contentTypeKey, .ubiquitousItemDownloadingStatusKey]
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var out: [FileItem] = []
        for case let url as URL in walk {
            guard let v = try? url.resourceValues(forKeys: keys), v.isSymbolicLink != true else { continue }
            let isPackage = v.isPackage == true
            guard v.isRegularFile == true || isPackage else { continue }
            out.append(FileItem(url: url.standardizedFileURL, folder: id, bytes: isPackage ? packageSize(url) : v.fileSize ?? 0,
                                changed: v.contentModificationDate ?? .now, kind: .init(v.contentType),
                                isHere: v.ubiquitousItemDownloadingStatus != .notDownloaded))
        }
        return out
    }

    private static func packageSize(_ url: URL) -> Int {
        guard let walk = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return walk.reduce(0) { $0 + ((($1 as? URL).flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }) ?? 0) }
    }

    /// Sets of files with exactly the same contents. The one to keep comes first.
    static func duplicates(in files: [FileItem]) -> [[FileItem]] {
        let sameSize = Dictionary(grouping: files.filter { $0.isHere && $0.bytes > 0 }, by: \.bytes).values.filter { $0.count > 1 }
        return sameSize.flatMap { set in
            Dictionary(grouping: set.compactMap { file in fingerprint(file.url).map { ($0, file) } }, by: \.0).values
                .filter { $0.count > 1 }.map { $0.map(\.1).sorted(by: isBetter) }
        }.sorted { $0[0].bytes * ($0.count - 1) > $1[0].bytes * ($1.count - 1) }
    }

    private static func fingerprint(_ url: URL) -> SHA256.Digest? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        do {
            while let part = try autoreleasepool(invoking: { try file.read(upToCount: 1 << 20) }), !part.isEmpty { hash.update(data: part) }
        } catch { return nil } // half-read is not a match
        return hash.finalize()
    }

    /// "Report.pdf" over "Report 2.pdf" or "Report copy.pdf", then the older one.
    private static func isBetter(_ a: FileItem, _ b: FileItem) -> Bool {
        let x = looksCopied(a), y = looksCopied(b)
        if x != y { return !x }
        return a.changed == b.changed ? a.id < b.id : a.changed < b.changed
    }

    private static func looksCopied(_ file: FileItem) -> Bool {
        file.url.deletingPathExtension().lastPathComponent.range(of: #"( copy( \d+)?| ?\(\d+\)| \d)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: - Sorting into folders

    enum Way: String, CaseIterable { case type = "By type", date = "By date" }

    struct Plan: Identifiable {
        let name: String
        let files: [FileItem]
        var id: String { name }
    }

    /// Where each loose file would go. Files already in a folder inside this one stay put, and so do ones of no known type.
    static func plan(_ files: [FileItem], in folder: URL, by way: Way) -> [Plan] {
        let top = folder.standardizedFileURL.path
        let loose = files.filter { $0.url.deletingLastPathComponent().path == top }
        let groups: [String: [FileItem]] = switch way {
        case .type: Dictionary(grouping: loose.filter { $0.kind != .other }) { $0.kind.rawValue }
        case .date: Dictionary(grouping: loose) {
            let day = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: $0.changed)
            return String(format: "%04d-%02d", day.year ?? 0, day.month ?? 0)
        }
        }
        return groups.map { Plan(name: $0.key, files: $0.value.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) }
            .sorted { way == .date ? $0.name > $1.name : $0.files.count > $1.files.count }
    }

    struct Move: Sendable { let from: URL, to: URL }

    static func move(_ url: URL, into folder: URL) throws -> Move {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let to = free(folder.appending(path: url.lastPathComponent))
        try move(url, to: to)
        return Move(from: url, to: to)
    }

    static func undo(_ moves: [Move]) -> Int {
        var back = 0
        for move in moves.reversed() where (try? Self.move(move.to, to: free(move.from))) != nil { back += 1 }
        // Only folders left empty go, which can only be ones with nothing of yours in them.
        for folder in Set(moves.map { $0.to.deletingLastPathComponent() }) where (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
        return back
    }

    /// Never writes over a file that's already there: "Report.pdf" becomes "Report 2.pdf".
    private static func free(_ url: URL) -> URL {
        var out = url, n = 2
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        while FileManager.default.fileExists(atPath: out.path) {
            out = url.deletingLastPathComponent().appending(path: "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            n += 1
        }
        return out
    }

    private static func move(_ from: URL, to: URL) throws {
        var problem: NSError?, failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: from, options: .forMoving, writingItemAt: to, options: .forReplacing, error: &problem) { a, b in
            do { try FileManager.default.moveItem(at: a, to: b) } catch { failure = error }
        }
        if let error = problem ?? failure { throw error }
    }

    /// Puts a file in the Files app's Recently Deleted. iOS coordinates this with other apps
    /// itself, and wrapping it in our own NSFileCoordinator makes it wait for itself forever.
    static func bin(_ url: URL) throws { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
}

/// The folders you've added, and what's in them.
@Observable @MainActor
final class FileCleaner {
    struct Folder: Identifiable {
        let id: String
        let url: URL
        var name: String { url.lastPathComponent }
    }

    private(set) var folders: [Folder] = []
    private(set) var files: [FileItem] = []
    private(set) var duplicates: [[FileItem]] = []
    private(set) var isLoading = false
    private(set) var cleared = UserDefaults.standard.integer(forKey: "clearedFiles")
    private(set) var clearedBytes = UserDefaults.standard.integer(forKey: "clearedFileBytes")
    private(set) var lastMoves: [FileWork.Move] = []
    var problem: String?

    /// How long since a file was changed before it counts as old, in months.
    var oldAfter = UserDefaults.standard.object(forKey: "oldAfter") as? Int ?? 12 { didSet { UserDefaults.standard.set(oldAfter, forKey: "oldAfter") } }

    private var bookmarks = UserDefaults.standard.dictionary(forKey: "folders") as? [String: Data] ?? [:] {
        didSet { UserDefaults.standard.set(bookmarks, forKey: "folders") }
    }
    private var opened = false
    private var loadAgain = false

    var bytes: Int { files.reduce(0) { $0 + $1.bytes } }
    var biggest: [FileItem] { Array(files.filter { $0.bytes >= 1_000_000 }.sorted { $0.bytes > $1.bytes }.prefix(200)) }
    var notHere: Int { files.count { !$0.isHere } }
    var old: [FileItem] {
        let limit = Calendar.current.date(byAdding: .month, value: -oldAfter, to: .now) ?? .distantPast
        return files.filter { $0.changed < limit }.sorted { $0.changed < $1.changed }
    }

    func add(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { problem = "iPhone wouldn't let Lasso open that folder."; return }
        if folders.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) { url.stopAccessingSecurityScopedResource(); return }
        do {
            let id = UUID().uuidString
            bookmarks[id] = try url.bookmarkData()
            folders.append(Folder(id: id, url: url))
        } catch { problem = "Couldn't remember that folder: \(error.localizedDescription)" }
        Task { await load() }
    }

    /// Stops looking at a folder. Its files aren't touched.
    func remove(_ folder: Folder) {
        folder.url.stopAccessingSecurityScopedResource()
        bookmarks[folder.id] = nil
        folders.removeAll { $0.id == folder.id }
        Task { await load() }
    }

    func load() async {
        guard !isLoading else { loadAgain = true; return }
        isLoading = true
        openFolders()
        repeat {
            loadAgain = false
            let places = folders.map { ($0.id, $0.url) }
            (files, duplicates) = await Task.detached(priority: .userInitiated) {
                // A folder inside another one you've added would list its files twice.
                var seen: Set<String> = []
                let files = places.flatMap { FileWork.list($0.1, id: $0.0) }.filter { seen.insert($0.url.resolvingSymlinksInPath().path).inserted }
                return (files, FileWork.duplicates(in: files))
            }.value
        } while loadAgain
        isLoading = false
    }

    private func openFolders() {
        guard !opened else { return }
        opened = true
        for (id, data) in bookmarks {
            var isStale = false
            guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &isStale), url.startAccessingSecurityScopedResource() else { continue }
            if isStale, let fresh = try? url.bookmarkData() { bookmarks[id] = fresh }
            folders.append(Folder(id: id, url: url))
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func delete(_ items: [FileItem]) async {
        let results = await Task.detached { items.map { item in (item, Result { try FileWork.bin(item.url) }) } }.value
        var failed = 0, reason = ""
        for (item, result) in results {
            switch result {
            case .success: cleared += 1; clearedBytes += item.bytes
            case .failure(let error): failed += 1; reason = error.localizedDescription
            }
        }
        UserDefaults.standard.set(cleared, forKey: "clearedFiles")
        UserDefaults.standard.set(clearedBytes, forKey: "clearedFileBytes")
        if failed > 0 { problem = "\(failed.formatted()) couldn't be deleted and \(failed == 1 ? "is" : "are") still there. \(reason)" }
        await load()
    }

    func sort(_ plans: [FileWork.Plan], in folder: Folder) async {
        let root = folder.url
        let (moves, failed) = await Task.detached {
            var moves: [FileWork.Move] = [], failed = 0
            for plan in plans { for file in plan.files {
                do { moves.append(try FileWork.move(file.url, into: root.appending(path: plan.name))) } catch { failed += 1 }
            } }
            return (moves, failed)
        }.value
        lastMoves = moves
        if failed > 0 { problem = "\(failed.formatted()) couldn't be moved and stayed where they were." }
        await load()
    }

    func undoSort() async {
        let moves = lastMoves
        lastMoves = []
        let back = await Task.detached { FileWork.undo(moves) }.value
        if back < moves.count { problem = "\((moves.count - back).formatted()) couldn't be moved back." }
        await load()
    }
}
