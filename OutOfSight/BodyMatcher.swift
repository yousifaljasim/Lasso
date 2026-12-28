import Accelerate
import CoreGraphics
import Vision

/// Recognises someone by what they're wearing, for photos where their face can't be
/// seen. Clothes change from day to day, so this only means anything between photos
/// taken around the same time. It's much weaker evidence than a face.
enum BodyMatcher {
    /// What someone's clothes look like.
    struct Outfit {
        /// Shapes and patterns, as numbers from Apple's image model.
        var pattern: [Float]
        /// How much of each colour there is. Adds up to 1.
        var colours: [Float]
    }

    struct Body {
        let outfit: Outfit
        /// The colours where their hair should be.
        let hair: [Float]?
        /// Head and upper body, from 0 to 1 with the origin at the bottom left.
        let box: CGRect
        /// Which of the photo's faces is theirs. Nil if their face can't be seen.
        let face: Int?
    }

    /// People further away than this are too small to tell what they're wearing.
    private static let minWidth: CGFloat = 60
    private static let most = 5

    /// Finds the people in a picture and works out which face belongs to whom.
    static func bodies(in image: CGImage, faces: [CGRect]) throws -> [Body] {
        let boxes = try find(in: image)
            .filter { $0.width * CGFloat(image.width) >= minWidth }
            .sorted { $0.width * $0.height > $1.width * $1.height }
        var people = match(faces: faces, to: boxes)
        // A face without a body still tells us where the clothes are: just below it.
        for (f, face) in faces.enumerated() where !people.contains(where: { $0.face == f }) {
            let below = CGRect(x: face.midX - face.width * 1.4, y: face.minY - face.height * 2.2,
                               width: face.width * 2.8, height: face.height * 3.5)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            if !below.isNull, face.minY - below.minY > face.height { people.append((below, f)) }
        }
        return try people.prefix(most).compactMap { person in
            guard let outfit = try outfit(in: image, box: person.box) else { return nil }
            let hair = hair(in: image, box: person.box, face: person.face.map { faces[$0] })
            return Body(outfit: outfit, hair: hair, box: person.box, face: person.face)
        }
    }

    /// Vision's body detector often misses people facing away. Its pose detector, which
    /// looks for shoulders and hips, catches many of those, so use both.
    private static func find(in image: CGImage) throws -> [CGRect] {
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up)
        let people = VNDetectHumanRectanglesRequest()
        try FaceMatcher.run(people, on: handler)
        let boxes = (people.results ?? []).map(\.boundingBox)

        #if targetEnvironment(simulator)
        return boxes // the simulator can't run the pose detector
        #else
        let poses = VNDetectHumanBodyPoseRequest()
        try FaceMatcher.run(poses, on: handler)
        let size = CGSize(width: image.width, height: image.height)
        return (poses.results ?? []).compactMap { upperBody($0, in: size) }.reduce(into: boxes) { found, new in
            if !found.contains(where: { isSame($0, new) }) { found.append(new) }
        }
        #endif
    }

    private static func isSame(_ a: CGRect, _ b: CGRect) -> Bool {
        let shared = a.intersection(b)
        guard !shared.isNull else { return false }
        return shared.width * shared.height > 0.5 * min(a.width * a.height, b.width * b.height)
    }

    /// The same sort of box the body detector gives, worked out from the shoulders and hips.
    private static func upperBody(_ pose: VNHumanBodyPoseObservation, in size: CGSize) -> CGRect? {
        guard let joints = try? pose.recognizedPoints(.all) else { return nil }
        func place(_ name: VNHumanBodyPoseObservation.JointName) -> CGPoint? {
            guard let joint = joints[name], joint.confidence > 0.3 else { return nil }
            return CGPoint(x: joint.x * size.width, y: joint.y * size.height)
        }
        guard let left = place(.leftShoulder), let right = place(.rightShoulder) else { return nil }
        let shoulders = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        var across = abs(left.x - right.x)
        let hips = [place(.leftHip), place(.rightHip)].compactMap { $0?.y }
        let tall = hips.isEmpty ? across * 1.4 : shoulders.y - hips.reduce(0, +) / CGFloat(hips.count)
        guard tall > 0 else { return nil } // lying down or upside down
        across = max(across, tall * 0.55) // side-on, the shoulders nearly overlap
        let box = CGRect(x: (shoulders.x - across * 0.7) / size.width, y: (shoulders.y - tall) / size.height,
                         width: across * 1.4 / size.width, height: (tall + across * 0.95) / size.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        return box.isNull || box.isEmpty ? nil : box
    }

    /// Each face goes to the body it sits highest and most centrally in, one each.
    private static func match(faces: [CGRect], to bodies: [CGRect]) -> [(box: CGRect, face: Int?)] {
        var pairs: [(body: Int, face: Int, gap: CGFloat)] = []
        for (b, body) in bodies.enumerated() {
            for (f, face) in faces.enumerated() where body.insetBy(dx: 0, dy: -body.height * 0.15).contains(CGPoint(x: face.midX, y: face.midY)) {
                let sideways = abs(face.midX - body.midX) / body.width
                let below = max(0, body.maxY - face.midY) / body.height
                if below < 0.65 { pairs.append((b, f, sideways + below)) }
            }
        }
        var owners: [Int: Int] = [:]
        for pair in pairs.sorted(by: { $0.gap < $1.gap })
        where owners[pair.body] == nil && !owners.values.contains(pair.face) { owners[pair.body] = pair.face }
        return bodies.enumerated().map { ($1, owners[$0]) }
    }

    // MARK: - Comparing

    /// 0 for the same clothes in the same light, 1 or so for nothing alike.
    static func distance(_ a: Outfit, _ b: Outfit) -> Float {
        guard a.pattern.count == b.pattern.count, a.colours.count == b.colours.count else { return .infinity }
        let colours = colourDistance(a.colours, b.colours)
        return a.pattern.isEmpty ? colours : (1 - vDSP.dot(a.pattern, b.pattern)) * 0.5 + colours * 0.5
    }

    /// 0 for the same mix of colours, 1 for none in common.
    static func colourDistance(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 1 }
        var shared: Float = 0
        for i in a.indices { shared += min(a[i], b[i]) }
        return 1 - shared
    }

    // MARK: - Reading a whole photo

    /// What the photo as a whole looks like, as numbers from Apple's image model.
    /// Nil if the model isn't working here.
    static func scene(of image: CGImage) throws -> [Float]? { modelWorks ? try numbers(for: image) : nil }

    /// Where the model can't run properly, such as in the simulator, it gives every
    /// picture the same numbers instead of failing. Everything would then look like a
    /// match, so first make sure it can tell two very different pictures apart.
    private static let modelWorks: Bool = {
        func picture(_ draw: (CGContext) -> Void) -> CGImage? {
            guard let context = CGContext(data: nil, width: 300, height: 300, bitsPerComponent: 8, bytesPerRow: 1200,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            draw(context)
            return context.makeImage()
        }
        let stripes = picture { context in
            context.setFillColor(red: 1, green: 0.85, blue: 0.1, alpha: 1)
            for x in stride(from: 0, to: 300, by: 40) { context.fill(CGRect(x: x, y: 0, width: 20, height: 300)) }
        }
        let circle = picture { context in
            context.setFillColor(red: 0.1, green: 0.3, blue: 0.8, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fillEllipse(in: CGRect(x: 80, y: 80, width: 140, height: 140))
        }
        guard let stripes, let circle, let a = try? numbers(for: stripes), let b = try? numbers(for: circle), a.count == b.count else { return false }
        return vDSP.dot(a, b) < 0.9
    }()

    private static func numbers(for image: CGImage) throws -> [Float]? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .scaleFill
        try FaceMatcher.run(request, on: VNImageRequestHandler(cgImage: image, orientation: .up))
        guard let result = request.results?.first, result.elementType == .float else { return nil }
        return FaceMatcher.normalised(result.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
    }

    // MARK: - Reading hair and an outfit

    /// Just above the face, or the back of the head if they're facing away.
    private static func hair(in image: CGImage, box: CGRect, face: CGRect?) -> [Float]? {
        let area = if let face {
            CGRect(x: face.midX - face.width * 0.4, y: face.maxY - face.height * 0.02, width: face.width * 0.8, height: face.height * 0.22)
        } else {
            CGRect(x: box.midX - box.width * 0.13, y: box.maxY - box.height * 0.25, width: box.width * 0.26, height: box.height * 0.2)
        }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let pixels = CGRect(x: area.minX * w, y: (1 - area.maxY) * h, width: area.width * w, height: area.height * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard pixels.width >= 8, pixels.height >= 8 else { return nil }
        return image.cropping(to: pixels).flatMap(colours)
    }

    private static func outfit(in image: CGImage, box: CGRect) throws -> Outfit? {
        // Skip the head, and the edges, where the background shows.
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let clothes = CGRect(x: box.minX + box.width * 0.15, y: box.minY, width: box.width * 0.7, height: box.height * 0.55)
        let pixels = CGRect(x: clothes.minX * w, y: (1 - clothes.maxY) * h, width: clothes.width * w, height: clothes.height * h)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h)).integral
        guard pixels.width >= 24, pixels.height >= 24, let crop = image.cropping(to: pixels),
              let colours = colours(in: crop) else { return nil }

        return Outfit(pattern: try scene(of: crop) ?? [], colours: colours)
    }

    private static let hues = 12

    /// Twelve hues, each pale, strong or dark, then five greys from black to white.
    /// Pixels between two hues or greys are shared, so a change of light moves things gradually.
    private static func colours(in image: CGImage) -> [Float]? {
        let side = 32
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        var bins = [Float](repeating: 0, count: hues * 3 + 5)
        for i in 0..<side * side {
            let r = Float(data[i * 4]) / 255, g = Float(data[i * 4 + 1]) / 255, b = Float(data[i * 4 + 2]) / 255
            let top = max(r, g, b), range = top - min(r, g, b)
            let saturation = top > 0 ? range / top : 0
            // Dark or washed-out pixels have no reliable hue.
            let colourful = min(1, max(0, (saturation - 0.12) / 0.15)) * min(1, max(0, (top - 0.1) / 0.12))
            if colourful > 0 {
                var hue: Float
                if top == r { hue = (g - b) / range } else if top == g { hue = 2 + (b - r) / range } else { hue = 4 + (r - g) / range }
                hue = (hue < 0 ? hue + 6 : hue) / 6 * Float(hues)
                let low = Int(hue) % hues, part = hue - hue.rounded(.down)
                let shade = top < 0.4 ? 2 : (saturation > 0.5 ? 1 : 0)
                bins[low * 3 + shade] += colourful * (1 - part)
                bins[(low + 1) % hues * 3 + shade] += colourful * part
            }
            let grey = top * 4, low = min(3, Int(grey))
            bins[hues * 3 + low] += (1 - colourful) * (1 - (grey - Float(low)))
            bins[hues * 3 + low + 1] += (1 - colourful) * (grey - Float(low))
        }
        return bins.map { $0 / Float(side * side) }
    }
}
