import ImageIO
import Photos
import UIKit

/// Lasso's own copy of each photo in the vault, so you can look at them while Apple's
/// Hidden album is locked. They stay on this phone, encrypted whenever it's locked, and
/// are left out of backups. The originals are still in the Hidden album.
enum VaultCopies {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Vault")

    private static func file(_ id: String) -> URL { folder.appending(path: id.replacingOccurrences(of: "/", with: "_") + ".jpg") }

    static func has(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    enum Outcome: Equatable { case saved, tooSlow, failed(String) }

    /// Big enough to fill the screen and zoom in a little. For a video, it's a still.
    static func save(_ asset: PHAsset) async -> Outcome {
        if has(asset.localIdentifier) { return .saved }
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
            try data.write(to: file(asset.localIdentifier), options: [.atomic, .completeFileProtection])
            return .saved
        } catch { return .failed(error.localizedDescription) }
    }

    static func remove(_ ids: some Sequence<String>) {
        for id in ids { try? FileManager.default.removeItem(at: file(id)) }
    }

    /// Clears up after the app was closed partway through hiding something.
    static func removeAll(except ids: Set<String>) {
        let wanted = Set(ids.map { file($0).lastPathComponent })
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !wanted.contains(old.lastPathComponent) { try? FileManager.default.removeItem(at: old) }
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
