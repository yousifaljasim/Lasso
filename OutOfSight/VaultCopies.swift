import AVFoundation
import ImageIO
import Photos
import UIKit

/// Lasso's own copy of each photo in the vault, so you can look at them while Apple's
/// Hidden album is locked. They stay on this phone, encrypted whenever it's locked, and
/// are left out of backups. The originals are still in the Hidden album.
enum VaultCopies {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Vault")

    private static func file(_ id: String) -> URL { folder.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".jpg") }

    static func has(_ id: String) -> Bool { names.contains(file(id).lastPathComponent) }

    /// What's in the folder, remembered so that drawing a grid never waits for the disk.
    private static let names = Names()
    private final class Names: @unchecked Sendable {
        private let lock = NSLock()
        private lazy var all = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        func contains(_ name: String) -> Bool { lock.withLock { all.contains(name) } }
        func add(_ name: String) { lock.withLock { _ = all.insert(name) } }
        func remove(_ name: String) { lock.withLock { _ = all.remove(name) } }
    }

    /// A copy of a video that plays. Smaller than the original, which stays in the Hidden album.
    static func movie(_ id: String) -> URL? {
        let url = movieFile(id)
        return names.contains(url.lastPathComponent) ? url : nil
    }
    private static func movieFile(_ id: String) -> URL { file(id).deletingPathExtension().appendingPathExtension("mp4") }

    static func isComplete(_ asset: PHAsset) -> Bool {
        has(asset.localIdentifier) && (asset.mediaType != .video || movie(asset.localIdentifier) != nil)
    }

    enum Outcome: Equatable { case saved, tooSlow, failed(String) }

    /// Big enough to fill the screen and zoom in a little. A video gets a still and a copy that plays.
    static func save(_ asset: PHAsset) async -> Outcome {
        if isComplete(asset) { return .saved }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let result: Result<UIImage, Error>? = await PhotoLoader.request(timeout: 60) { finish in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2000, height: 2000), contentMode: .aspectFit, options: options) { image, info in
                if let image { finish(.success(image)) } else { finish(.failure(info?[PHImageErrorKey] as? Error ?? CocoaError(.fileReadUnknown))) }
            }
        }
        guard let result else { return .tooSlow }
        let image: UIImage
        switch result {
        case .success(let loaded): image = loaded
        case .failure(let error): return .failed(error.localizedDescription)
        }
        guard let data = image.jpegData(compressionQuality: 0.85) else { return .failed("The photo couldn't be read.") }
        do {
            var folder = folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            // The video first, so there's never a still without it.
            if asset.mediaType == .video, movie(asset.localIdentifier) == nil {
                let outcome = await saveMovie(asset)
                guard outcome == .saved else { return outcome }
            }
            try data.write(to: file(asset.localIdentifier), options: [.atomic, .completeFileProtection])
            names.add(file(asset.localIdentifier).lastPathComponent)
            return .saved
        } catch { return .failed(error.localizedDescription) }
    }

    private static func saveMovie(_ asset: PHAsset) async -> Outcome {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        // Long videos can take a while to come down from iCloud.
        let session: AVAssetExportSession? = await PhotoLoader.request(timeout: 600) { finish in
            PHImageManager.default().requestExportSession(forVideo: asset, options: options, exportPreset: AVAssetExportPreset1280x720) { session, _ in finish(session) }
        }
        guard let session else { return .tooSlow }
        let draft = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: draft) }
        session.outputURL = draft
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        await withCheckedContinuation { done in session.exportAsynchronously { done.resume() } }
        guard session.status == .completed else { return .failed(session.error?.localizedDescription ?? "The video couldn't be copied.") }
        do {
            let place = movieFile(asset.localIdentifier)
            try? FileManager.default.removeItem(at: place)
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: draft.path)
            try FileManager.default.moveItem(at: draft, to: place)
            names.add(place.lastPathComponent)
            return .saved
        } catch { return .failed(error.localizedDescription) }
    }

    static func remove(_ ids: some Sequence<String>) {
        for id in ids { for url in [file(id), movieFile(id)] where names.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
            names.remove(url.lastPathComponent)
        } }
    }

    /// Clears up after the app was closed partway through hiding something.
    static func removeAll(except ids: Set<String>) {
        let wanted = Set(ids.flatMap { [file($0).lastPathComponent, movieFile($0).lastPathComponent] })
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !wanted.contains(old.lastPathComponent) { try? FileManager.default.removeItem(at: old); names.remove(old.lastPathComponent) }
    }

    /// Reads it at the size it's needed, so a long grid doesn't fill the memory.
    static func image(_ id: String, side: CGFloat) async -> UIImage? {
        let url = file(id)
        return await Task.detached {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}
