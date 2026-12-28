import CoreGraphics
import Foundation

/// A small summary of a photo: enough to spot copies, near-identical shots and bad ones.
struct Look: Codable {
    static let side = 24

    /// The photo shrunk to 24 × 24 greys, 0–255.
    let grey: Data
    /// Average red, green and blue, 0–1.
    let colour: [Float]
    /// Which neighbouring squares get brighter from left to right, on an 8 × 8 grid.
    let hash: UInt64
    /// Average brightness, and how much it varies, 0–1.
    let light: Float
    let spread: Float
    /// How crisp the crispest part is. Nil if the picture was too small to tell.
    let sharp: Float?
    /// Width divided by height.
    let shape: Float

    init?(_ image: CGImage) {
        // Drawing straight to 24 × 24 would skip most of the pixels, and then a resized copy
        // looks different. So draw it larger and average each block.
        let block = 10, wide = Self.side * block
        guard let small = Self.draw(image, wide, wide, colour: true) else { return nil }
        var sums: [Float] = [0, 0, 0], greys = [UInt8]()
        var steps = [Float](repeating: 0, count: 64)
        for y in 0..<Self.side { for x in 0..<Self.side {
            var r = 0, g = 0, b = 0
            for py in y * block..<(y + 1) * block { for px in x * block..<(x + 1) * block {
                let i = (py * wide + px) * 4
                r += Int(small[i]); g += Int(small[i + 1]); b += Int(small[i + 2])
            } }
            let n = Float(block * block)
            sums[0] += Float(r) / n; sums[1] += Float(g) / n; sums[2] += Float(b) / n
            let grey = (0.299 * Float(r) + 0.587 * Float(g) + 0.114 * Float(b)) / n
            greys.append(UInt8(min(255, grey.rounded())))
            steps[y / 3 * 8 + x / 3] += grey / 9
        } }
        let count = Float(greys.count)
        let mean = greys.reduce(Float(0)) { $0 + Float($1) } / count
        grey = Data(greys)
        colour = sums.map { $0 / count / 255 }
        light = mean / 255
        spread = (greys.reduce(Float(0)) { $0 + (Float($1) - mean) * (Float($1) - mean) } / count).squareRoot() / 255
        shape = Float(image.width) / Float(max(image.height, 1))
        var bits: UInt64 = 0
        for y in 0..<8 { for x in 0..<7 where steps[y * 8 + x] < steps[y * 8 + x + 1] { bits |= 1 << UInt64(y * 8 + x) } }
        hash = bits
        sharp = max(image.width, image.height) < 240 ? nil : Self.sharpness(image)
    }

    private static func draw(_ image: CGImage, _ width: Int, _ height: Int, colour: Bool) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * (colour ? 4 : 1))
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * (colour ? 4 : 1),
                space: colour ? CGColorSpace(name: CGColorSpace.sRGB)! : CGColorSpaceCreateDeviceGray(),
                bitmapInfo: colour ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height)) // behind any see-through parts
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    /// Fine detail compared with overall contrast, in the crispest part of the photo. Using the
    /// crispest part means a portrait with a soft background doesn't count as blurry.
    private static func sharpness(_ image: CGImage) -> Float? {
        let scale = 256 / Float(max(image.width, image.height))
        let w = Int(Float(image.width) * scale), h = Int(Float(image.height) * scale)
        guard w >= 48, h >= 48, let p = draw(image, w, h, colour: false) else { return nil }
        var tiles: [Float] = []
        let size = 24
        for ty in stride(from: 1, to: h - size, by: size) {
            for tx in stride(from: 1, to: w - size, by: size) {
                var sum: Float = 0, squares: Float = 0, detail: Float = 0
                for y in ty..<ty + size { for x in tx..<tx + size {
                    let i = y * w + x, v = Float(p[i])
                    let d = 4 * v - Float(p[i - 1]) - Float(p[i + 1]) - Float(p[i - w]) - Float(p[i + w])
                    sum += v; squares += v * v; detail += d * d
                } }
                let n = Float(size * size), variance = squares / n - (sum / n) * (sum / n)
                if variance > 60 { tiles.append(detail / n / variance) } // flat areas such as sky say nothing
            }
        }
        guard tiles.count >= 4 else { return nil }
        tiles.sort()
        return tiles[tiles.count * 9 / 10]
    }

    // MARK: - Comparing

    /// 1 when the light and dark parts line up exactly.
    func likeness(to other: Look) -> Float {
        guard spread > 0.01, other.spread > 0.01 else { return difference(from: other) < 0.01 ? 1 : 0 }
        let a = light * 255, b = other.light * 255
        var top: Float = 0
        grey.withUnsafeBytes { x in other.grey.withUnsafeBytes { y in
            for i in 0..<x.count { top += (Float(x[i]) - a) * (Float(y[i]) - b) }
        } }
        return top / Float(grey.count) / (spread * other.spread * 255 * 255)
    }

    /// Average gap between matching squares, 0–1.
    func difference(from other: Look) -> Float {
        var sum = 0
        grey.withUnsafeBytes { x in other.grey.withUnsafeBytes { y in
            for i in 0..<x.count { sum += abs(Int(x[i]) - Int(y[i])) }
        } }
        return Float(sum) / Float(grey.count) / 255
    }

    func tint(from other: Look) -> Float { zip(colour, other.colour).map { abs($0 - $1) }.max() ?? 1 }

    /// The same picture, perhaps saved again at another size or quality.
    func isCopy(of other: Look, strict: Bool) -> Bool {
        guard abs(shape - other.shape) < 0.03 * shape, tint(from: other) < 0.035 else { return false }
        return strict ? difference(from: other) < 0.003 && likeness(to: other) > 0.9995
                      : difference(from: other) < 0.022 && likeness(to: other) > 0.985
    }

    /// The same scene, a moment apart.
    func isSameMoment(as other: Look) -> Bool {
        abs(shape - other.shape) < 0.05 * shape && tint(from: other) < 0.08 && likeness(to: other) > 0.86
    }

    // MARK: - Bad shots

    enum Fault: String, Codable { case blurry = "Blurry", dark = "Very dark", blank = "Blank" }

    static let blurryBelow: Float = 0.06

    var fault: Fault? {
        if light < 0.05, spread < 0.06 { return .dark }
        if spread < 0.012 { return .blank }
        if let sharp, sharp < Self.blurryBelow { return .blurry }
        return nil
    }
}

/// Finds sets of photos where you'd probably only want one.
enum Lookalikes {
    struct Photo {
        let id: String
        let date: Date?
        let isScreenshot: Bool
        let look: Look
        /// What Apple's image model makes of it. Only read for photos taken close together.
        var scene: [Float]?
    }

    static let window: TimeInterval = 60

    /// Sets of positions in `photos`, each with two or more.
    static func groups(in photos: [Photo]) -> [[Int]] {
        var parent = Array(photos.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }

        // Copies can be from any time, such as a photo someone sent back to you.
        let hashes = photos.map(\.look.hash)
        for i in photos.indices {
            for j in (i + 1)..<max(photos.count, i + 1) where (hashes[i] ^ hashes[j]).nonzeroBitCount <= 10 {
                guard root(i) != root(j) else { continue }
                // Two chats look much the same when shrunk, so screenshots have to match far more closely.
                let strict = photos[i].isScreenshot || photos[j].isScreenshot
                if photos[i].look.isCopy(of: photos[j].look, strict: strict) { parent[root(j)] = root(i) }
            }
        }

        // Shots taken moments apart. Each has to match the first in its set, so a slow pan
        // doesn't chain into one big set.
        let timed = photos.indices.filter { photos[$0].date != nil && !photos[$0].isScreenshot }.sorted { photos[$0].date! < photos[$1].date! }
        var first: Int?, last: Int?
        for i in timed {
            if let start = first, let previous = last, photos[i].date!.timeIntervalSince(photos[previous].date!) <= window,
               isSameMoment(photos[start], photos[i]) {
                if root(start) != root(i) { parent[root(i)] = root(start) }
            } else { first = i }
            last = i
        }
        return Dictionary(grouping: photos.indices, by: root).values.filter { $0.count > 1 }.map { $0.sorted() }
    }

    private static func isSameMoment(_ a: Photo, _ b: Photo) -> Bool {
        if a.look.isSameMoment(as: b.look) { return true }
        guard let x = a.scene, let y = b.scene, x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 + $1.0 * $1.1 } > 0.9
    }
}
