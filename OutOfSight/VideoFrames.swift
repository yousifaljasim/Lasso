import AVFoundation
import Photos
import UIKit

/// Turns a video into a handful of still frames, so it can be checked like photos.
enum VideoFrames {
    /// More frames catch shorter appearances but make every video slower to check.
    static let most = 10
    /// Seconds to spend loading one video. iCloud ones can be huge.
    private static let patience: Double = 60

    struct Frame {
        let image: CGImage
        /// Seconds from the start.
        let time: Double
    }

    /// Spread evenly, avoiding the very start and end, which are often blurry.
    static func times(duration: Double) -> [Double] {
        guard duration > 0 else { return [0] }
        let count = min(most, max(3, Int((duration / 2).rounded(.up))))
        return (0..<count).map { duration * (Double($0) + 0.5) / Double(count) }
    }

    /// Hands over one frame at a time, so a long video never fills up the memory.
    /// Returns how many frames could be read out of how many were wanted.
    static func read(_ asset: PHAsset, useICloud: Bool, each: (Frame) async throws -> Void) async rethrows -> (read: Int, wanted: Int) {
        let times = times(duration: asset.duration)
        guard let generator = await generator(for: asset, useICloud: useICloud) else { return (0, times.count) }
        // Any frame close by will do, and those are much quicker to reach.
        let slack = CMTime(seconds: min(0.5, asset.duration / 20), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack

        var read = 0, spent = 0.0
        for (index, time) in times.enumerated() where spent < patience && !Task.isCancelled {
            // The first half is for downloading it, the rest for looking through it.
            defer { PartDone.shared.update(asset.localIdentifier, 0.5 + 0.5 * Double(index + 1) / Double(times.count)) }
            let start = Date.now
            let frame = await frame(from: generator, at: time, timeout: patience - spent)
            spent += Date.now.timeIntervalSince(start)
            guard let frame else { continue }
            read += 1
            try await each(frame)
        }
        return (read, times.count)
    }

    /// The exact frame seen during the scan, in full detail.
    static func frame(of asset: PHAsset, at time: Double, useICloud: Bool) async -> CGImage? {
        guard let generator = await generator(for: asset, useICloud: useICloud) else { return nil }
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return await frame(from: generator, at: time, timeout: 20)?.image
    }

    private static func frame(from generator: AVAssetImageGenerator, at time: Double, timeout: Double) async -> Frame? {
        let giveUp = DispatchWorkItem { generator.cancelAllCGImageGeneration() }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: giveUp)
        defer { giveUp.cancel() }
        let result = await withTaskCancellationHandler {
            try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600))
        } onCancel: { generator.cancelAllCGImageGeneration() }
        guard let result, let image = UIImage(cgImage: result.image).uprightCGImage() else { return nil }
        return Frame(image: image, time: result.actualTime.seconds)
    }

    private static func generator(for asset: PHAsset, useICloud: Bool) async -> AVAssetImageGenerator? {
        let options = PHVideoRequestOptions()
        options.deliveryMode = .mediumQualityFormat // a smaller iCloud download, still sharp enough for faces
        options.isNetworkAccessAllowed = useICloud
        let id = asset.localIdentifier
        options.progressHandler = { part, _, _, _ in PartDone.shared.update(id, part * 0.5) }
        let video: AVAsset? = await PhotoLoader.request(timeout: patience) { finish in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { video, _, _ in finish(video) }
        }
        guard let video else { return nil }
        let generator = AVAssetImageGenerator(asset: video)
        generator.appliesPreferredTrackTransform = true // sideways videos come out upright
        generator.maximumSize = CGSize(width: 1600, height: 1600)
        return generator
    }

    /// A small copy for the lists, so scrolling doesn't mean reopening videos.
    static func still(_ image: CGImage) -> Data? {
        UIImage(cgImage: image).uprightCGImage(maxDimension: 400).flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.6) }
    }
}
