import Photos
import UIKit

/// Small pictures for grids. Looked up away from the screen, and kept for when you scroll back.
enum Thumbs {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 150_000_000
        return cache
    }()

    static func cached(_ id: String, side: CGFloat) -> UIImage? { cache.object(forKey: "\(id) \(Int(side))" as NSString) }

    /// Any size of it, to show while the right one loads.
    static func rough(_ id: String) -> UIImage? { [600, 320, 200].lazy.compactMap { cached(id, side: $0) }.first }

    static func keep(_ image: UIImage, _ id: String, side: CGFloat) {
        cache.setObject(image, forKey: "\(id) \(Int(side))" as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }

    /// A rough picture first if there is one, then the proper one.
    static func load(_ id: String, side: CGFloat) -> AsyncStream<UIImage> {
        AsyncStream { stream in
            let request = Request()
            stream.onTermination = { _ in request.cancel() }
            queue.async {
                let fetch = PHFetchOptions()
                fetch.includeHiddenAssets = true
                guard !request.isCancelled, let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: fetch).firstObject else { stream.finish(); return }
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.resizeMode = .fast
                options.isNetworkAccessAllowed = true
                request.set(PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options) { image, info in
                    let isRough = info?[PHImageResultIsDegradedKey] as? Bool ?? false
                    if let image {
                        if !isRough { keep(image, id, side: side) }
                        stream.yield(image)
                    }
                    if !isRough { stream.finish() }
                })
            }
        }
    }
    private static let queue = DispatchQueue(label: "thumbnails", qos: .userInitiated, attributes: .concurrent)

    private final class Request: @unchecked Sendable {
        private let lock = NSLock()
        private var id: PHImageRequestID?, stopped = false
        var isCancelled: Bool { lock.withLock { stopped } }

        func set(_ new: PHImageRequestID) {
            let late = lock.withLock { id = new; return stopped }
            if late { PHImageManager.default().cancelImageRequest(new) }
        }
        func cancel() {
            let old = lock.withLock { stopped = true; return id }
            if let old { PHImageManager.default().cancelImageRequest(old) }
        }
    }
}
