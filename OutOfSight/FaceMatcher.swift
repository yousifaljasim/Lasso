import Accelerate
import CoreML
import UIKit
import Vision

/// The numeric fingerprint of one face, scaled to length 1.
typealias FacePrint = [Float]

/// On-device face matching. Nothing here touches the network.
///
/// 1. Vision finds each face and its eyes and mouth.
/// 2. We rotate, scale and crop so the eyes and mouth land in fixed places.
/// 3. SFace, a face-recognition model, turns that into 128 numbers. Photos of
///    the same person give similar numbers whatever the light or background.
enum FaceMatcher {
    struct Face {
        let print: FacePrint
        let crop: CGImage
        /// Share of the photo's area this face covers.
        let area: CGFloat
        let box: CGRect
    }

    enum MatchError: LocalizedError {
        case modelUnavailable
        var errorDescription: String? { "The face-recognition model couldn't be loaded." }
    }

    /// Faces smaller than this many pixels wide are skipped: too blurry to match.
    static let minFaceWidth: CGFloat = 40

    /// Throws if Vision or the model fails, so a broken scan never looks like "no faces".
    static func faces(in image: CGImage) throws -> [Face] {
        return try detect(in: image).compactMap { face in
            let box = face.boundingBox
            guard box.width * CGFloat(image.width) >= minFaceWidth,
                  let aligned = align(face, in: image),
                  let crop = crop(image, box: box) else { return nil }
            return Face(print: try embed(aligned), crop: crop, area: box.width * box.height, box: box)
        }
    }

    /// Vision has two face detectors and each misses faces the other finds. Asking for
    /// eyes and mouths uses the older one, which places them best, so it goes first.
    /// The newer one then adds what it missed. Each needs its own handler, because a
    /// handler caches faces and would give the first detector's answer to the second.
    private static func detect(in image: CGImage) throws -> [VNFaceObservation] {
        let older = VNDetectFaceLandmarksRequest()
        try run(older, on: VNImageRequestHandler(cgImage: image, orientation: .up))
        let faces = older.results ?? []

        let newer = VNDetectFaceRectanglesRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        try run(newer, on: handler)
        let extra = (newer.results ?? []).filter { new in
            let centre = CGPoint(x: new.boundingBox.midX, y: new.boundingBox.midY)
            return !faces.contains { $0.boundingBox.contains(centre) }
        }
        guard !extra.isEmpty else { return faces }
        let landmarks = VNDetectFaceLandmarksRequest()
        landmarks.inputFaceObservations = extra
        try run(landmarks, on: handler)
        return faces + (landmarks.results ?? extra)
    }

    static func run(_ request: VNImageBasedRequest, on handler: VNImageRequestHandler) throws {
        // iOS doesn't let us use the GPU in the background, and the simulator can't run
        // Vision on it at all. So use the Neural Engine, or the CPU where there isn't one.
        for (stage, devices) in try request.supportedComputeStageDevices {
            let engine = devices.first { if case .neuralEngine = $0 { true } else { false } }
            let cpu = devices.first { if case .cpu = $0 { true } else { false } }
            if let device = engine ?? cpu { request.setComputeDevice(device, for: stage) }
        }
        try handler.perform([request])
    }

    // MARK: - Comparing

    /// 0 for identical faces, about 1 for unrelated ones.
    static func distance(_ a: FacePrint, _ b: FacePrint) -> Float {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return 1 - vDSP.dot(a, b)
    }

    /// Everything we know about how one person looks.
    struct Person {
        /// The chosen photos, blended.
        var average: FacePrint
        /// Single faces: the chosen photos plus any you ticked later. These catch
        /// side-on or oddly lit photos that look nothing like the average.
        var examples: [FacePrint]
        /// Faces you said are someone else.
        var notThem: [FacePrint] = []

        /// People they've been photographed with, such as you or a friend.
        var others: [FacePrint] = []
        /// Faces that are certainly them, found during the scan.
        var sure: [FacePrint] = []

        /// Closer to someone they've been photographed with than to them.
        func isSomeoneElse(_ face: FacePrint) -> Bool {
            let other = others.map { FaceMatcher.distance($0, face) }.min() ?? .infinity
            return other < min(FaceMatcher.distance(average, face), examples.map { FaceMatcher.distance($0, face) }.min() ?? .infinity)
        }

        /// One example is weaker evidence than the average, so it has to be a closer match.
        func distance(to face: FacePrint) -> Float {
            let near = Self.closest(examples, to: face, 2)
            let nearest = near.first ?? .infinity, blended = FaceMatcher.distance(average, face)
            // With plenty of examples, a stranger can look like one of them by chance. Two is much less likely.
            let example = examples.count > 5 ? (near[0] + near[1]) / 2 : nearest
            var result = min(blended, example + 0.1)
            if sure.count >= 5 { result = min(result, Self.closest(sure, to: face, 3).reduce(0, +) / 3 + 0.16) }

            // Looks more like someone you ruled out than like them? Move it down a list.
            // Only a near-identical face is ruled out completely, so that one "No"
            // to a lookalike can't hide the real person.
            let ruledOut = notThem.map { FaceMatcher.distance($0, face) }.min() ?? .infinity
            let other = others.map { FaceMatcher.distance($0, face) }.min() ?? .infinity
            let mine = min(blended, nearest)
            if ruledOut < min(mine, 0.2) || (other < mine && other < 0.5) { return max(result, 1) }
            return min(ruledOut, other) < mine ? result + 0.15 : result
        }

        static func closest(_ prints: [FacePrint], to face: FacePrint, _ count: Int) -> [Float] {
            var best: [Float] = []
            for print in prints {
                let d = FaceMatcher.distance(print, face)
                if best.count < count { best.append(d); best.sort() } else if d < best[count - 1] { best[count - 1] = d; best.sort() }
            }
            return best
        }
    }

    /// Averages the reference faces, which cancels out one-off lighting and expressions.
    static func average(_ prints: [FacePrint]) -> FacePrint {
        guard let first = prints.first else { return [] }
        return normalised(prints.dropFirst().reduce(first) { zip($0, $1).map(+) })
    }

    /// Reference faces that don't look like the rest, such as a friend from a group photo.
    static func oddOnesOut(_ prints: [FacePrint]) -> [Int] {
        guard prints.count >= 3 else { return [] }
        return prints.indices.filter { i in
            let others = prints.indices.filter { $0 != i }.map { prints[$0] }
            return distance(prints[i], average(others)) > checkCutoff
        }
    }

    /// OpenCV's published "same person" cut-off for this model is 0.637. "Likely"
    /// is stricter than that and "worth a look" is looser.
    static let likelyCutoff: Float = 0.58
    static let checkCutoff: Float = 0.72

    // MARK: - Running in the background

    /// Vision blocks its thread while it waits for work it hands to other threads.
    /// Run it on Swift's shared task threads and, once every core is taken, nothing
    /// is left to do that work and the scan freezes for good. So it gets its own.
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "face-matching"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        return queue
    }()

    /// Bodies and scene are nil if they couldn't be checked. Faces matter more, so that
    /// never stops the faces from counting.
    static func readInBackground(_ image: CGImage) async throws -> (faces: [Face], bodies: [BodyMatcher.Body]?, scene: [Float]?) {
        try await withCheckedThrowingContinuation { continuation in
            queue.addOperation {
                continuation.resume(with: Result {
                    let faces = try faces(in: image)
                    return (faces, try? BodyMatcher.bodies(in: image, faces: faces.map(\.box)), try? BodyMatcher.scene(of: image))
                })
            }
        }
    }

    // MARK: - Lining up the face

    private static let side = 112

    /// Where SFace expects the eyes and mouth corners, in a 112×112 image with y
    /// pointing up. Left and right are as seen in the picture.
    private static let template: [CGPoint] = [
        CGPoint(x: 38.29, y: 60.30), CGPoint(x: 73.53, y: 60.50), // eyes
        CGPoint(x: 41.55, y: 19.63), CGPoint(x: 70.73, y: 19.80), // mouth corners
    ]

    /// Where Vision's face box usually lands once a face is lined up.
    private static let usualBox = CGRect(x: 6, y: 0, width: 98, height: 98)

    private static func align(_ face: VNFaceObservation, in image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        let box = VNImageRectForNormalizedRect(face.boundingBox, image.width, image.height)
        context.interpolationQuality = .high
        context.concatenate(landmarkTransform(face, box: box, size: size) ?? boxTransform(box))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    /// Lines the face up by its eyes and mouth. Nil if they're missing or, as happens
    /// on blurry and side-on faces, clearly in the wrong place for a face this size.
    private static func landmarkTransform(_ face: VNFaceObservation, box: CGRect, size: CGSize) -> CGAffineTransform? {
        guard let marks = face.landmarks,
              let eyeA = marks.leftEye?.pointsInImage(imageSize: size), !eyeA.isEmpty,
              let eyeB = marks.rightEye?.pointsInImage(imageSize: size), !eyeB.isEmpty,
              let lips = marks.outerLips?.pointsInImage(imageSize: size), lips.count >= 2 else { return nil }

        var left = centre(eyeA), right = centre(eyeB)
        let mouth = centre(lips), eyes = centre([left, right])
        // Order the eyes by the face's own direction, so tilted heads work too.
        let down = CGVector(dx: mouth.x - eyes.x, dy: mouth.y - eyes.y)
        if down.dx * (right.y - left.y) - down.dy * (right.x - left.x) < 0 { swap(&left, &right) }
        let across = CGVector(dx: right.x - left.x, dy: right.y - left.y)
        let along = { (p: CGPoint) in p.x * across.dx + p.y * across.dy }
        guard let mouthLeft = lips.min(by: { along($0) < along($1) }),
              let mouthRight = lips.max(by: { along($0) < along($1) }),
              let transform = similarity(from: [left, right, mouthLeft, mouthRight], to: template) else { return nil }

        let placed = CGPoint(x: box.midX, y: box.midY).applying(transform)
        let width = box.width * hypot(transform.a, transform.b)
        guard (0.7...1.35).contains(width / usualBox.width),
              hypot(placed.x - usualBox.midX, placed.y - usualBox.midY) <= usualBox.width * 0.2 else { return nil }
        // The tilt we worked out should roughly agree with the one Vision reports.
        if let roll = face.roll?.doubleValue,
           abs(abs(atan2(transform.b, transform.a)) - abs(roll)) > 0.7 { return nil }
        return transform
    }

    /// Rough fallback: puts the face box where it usually ends up.
    private static func boxTransform(_ box: CGRect) -> CGAffineTransform {
        let scale = usualBox.width / box.width
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: usualBox.midX - scale * box.midX, ty: usualBox.midY - scale * box.midY)
    }

    private static func centre(_ points: [CGPoint]) -> CGPoint {
        let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        return CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
    }

    /// Best-fit rotate, scale and move (no stretching or mirroring).
    private static func similarity(from: [CGPoint], to: [CGPoint]) -> CGAffineTransform? {
        let p0 = centre(from), q0 = centre(to)
        var a: CGFloat = 0, b: CGFloat = 0, spread: CGFloat = 0
        for (p, q) in zip(from, to) {
            let px = p.x - p0.x, py = p.y - p0.y, qx = q.x - q0.x, qy = q.y - q0.y
            a += px * qx + py * qy
            b += px * qy - py * qx
            spread += px * px + py * py
        }
        guard spread > 0 else { return nil }
        a /= spread; b /= spread
        return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: q0.x - a * p0.x + b * p0.y, ty: q0.y - b * p0.x - a * p0.y)
    }

    // MARK: - The model

    private static let model: MLModel? = {
        let configuration = MLModelConfiguration()
        #if targetEnvironment(simulator)
        configuration.computeUnits = .cpuOnly
        #else
        configuration.computeUnits = .cpuAndNeuralEngine
        #endif
        guard let url = Bundle.main.url(forResource: "SFace", withExtension: "mlmodelc") else { return nil }
        return try? MLModel(contentsOf: url, configuration: configuration)
    }()

    private static func embed(_ face: CGImage) throws -> FacePrint {
        guard let model, let data = face.dataProvider?.data as Data? else { throw MatchError.modelUnavailable }
        let input = try MLMultiArray(shape: [1, 3, NSNumber(value: side), NSNumber(value: side)], dataType: .float32)
        let rowBytes = face.bytesPerRow
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { out, strides in
            data.withUnsafeBytes { (pixels: UnsafeRawBufferPointer) in
                for y in 0..<side { for x in 0..<side { for channel in 0..<3 {
                    out[channel * strides[1] + y * strides[2] + x * strides[3]] = Float(pixels[y * rowBytes + x * 4 + channel])
                } } }
            }
        }
        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": input]))
        guard let name = result.featureNames.first, let output = result.featureValue(for: name)?.multiArrayValue
        else { throw MatchError.modelUnavailable }
        return normalised((0..<output.count).map { output[$0].floatValue })
    }

    static func normalised(_ v: [Float]) -> [Float] {
        let length = v.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? v.map { $0 / length } : v
    }

    /// The face with a little margin, for showing on screen.
    /// Vision's box is normalised with the origin at the bottom left.
    static func crop(_ image: CGImage, box: CGRect) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var rect = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        rect = rect.insetBy(dx: -rect.width * 0.2, dy: -rect.height * 0.2)
        rect = rect.intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        return rect.isEmpty ? nil : image.cropping(to: rect)
    }
}

extension UIImage {
    /// An upright CGImage no larger than `maxDimension`, so EXIF rotation
    /// doesn't confuse face detection.
    func uprightCGImage(maxDimension: CGFloat = 1600) -> CGImage? {
        let scale = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        guard target.width > 0, target.height > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        return UIGraphicsImageRenderer(size: target, format: format)
            .image { _ in draw(in: CGRect(origin: .zero, size: target)) }
            .cgImage
    }
}
