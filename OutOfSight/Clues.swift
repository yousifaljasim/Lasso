import Accelerate
import Foundation

/// Finds more photos of someone when their face isn't enough, by weighing up everything
/// else: how alike two photos look, clothes, hair, time and place. No single clue
/// settles it. How much each one counts starts as a sensible guess, then shifts to fit
/// the photos you've ticked and left out.
struct Clues {
    struct Match {
        let id: String
        /// From 0 to 1. A guide for sorting, not a true probability.
        let chance: Float
        /// Nearly the same shot as one they're known to be in, moments apart.
        let isSameShot: Bool
        /// For videos, the moment that matched.
        let time: Double?
    }

    /// Every clue about one photo. Each is roughly 0 to 1.
    enum Clue: Int, CaseIterable {
        case lookalike, clothes, hair, near, samePlace, placeOften, around, face, someoneThere, wrongClothes, someoneElse

        /// How much it counts before you've taught it anything.
        var weight: Float {
            switch self {
            case .lookalike: 5
            case .clothes: 4
            case .hair: 0.8
            case .near: 1.4
            case .samePlace: 0.7
            case .placeOften: 0.8
            case .around: 1
            case .face: 1.5
            case .someoneThere: 0.5
            case .wrongClothes: -2.5
            case .someoneElse: -2
            }
        }
    }
    private static let startingPoint: Float = -4.8

    private static let sameDay: TimeInterval = 12 * 3600
    private static let sameSpot = 150.0 // metres
    static let worthShowing: Float = 0.5

    /// - Parameters:
    ///   - photos: everything scanned, including photos since moved to the vault.
    ///   - known: ones they're in, because of their face or because you said so.
    ///   - ruledOut: ones you said are someone else.
    ///   - passed: ones you looked at and left unticked.
    init(photos: [Scored], known: Set<String>, ruledOut: Set<String>, passed: Set<String>) {
        let dated = photos.filter { $0.date != nil }.sorted { $0.date! < $1.date! }
        self.photos = dated
        times = dated.map { $0.date!.timeIntervalSinceReferenceDate }
        isKnown = dated.map { known.contains($0.assetID) }
        isWrong = dated.map { ruledOut.contains($0.assetID) }
        self.passed = passed
        theirs = Self.theirBodies(dated, times, isKnown)
        for (i, photo) in dated.enumerated() {
            guard let cell = Self.cell(photo.place) else { continue }
            places[cell, default: (0, 0)].all += 1
            if isKnown[i] { places[cell]!.known += 1 }
        }
        var sum = [0]
        for k in isKnown { sum.append(sum.last! + (k ? 1 : 0)) }
        knownBefore = sum
        clues = dated.indices.map(read)
        weights = learn()
    }

    /// Photos that aren't known yet but probably have them in, best first.
    func matches(for candidates: Set<String>) -> [Match] {
        photos.indices.compactMap { i in
            let photo = photos[i], found = clues[i]
            guard !isKnown[i], candidates.contains(photo.assetID) else { return nil }
            let chance = chance(found.values)
            guard chance >= Self.worthShowing else { return nil }
            return Match(id: photo.assetID, chance: chance,
                         isSameShot: found.isSameShot && !passed.contains(photo.assetID), time: found.time)
        }
        .sorted { $0.chance > $1.chance }
    }

    // MARK: - What we know

    private let photos: [Scored]
    private let times: [Double]
    private let isKnown: [Bool], isWrong: [Bool]
    private let passed: Set<String>
    /// Which person could be them in each known photo. More than one means we can't tell.
    private let theirs: [[Int]]
    private var places: [[Int]: (known: Int, all: Int)] = [:]
    private var knownBefore: [Int] = []
    private var clues: [Found] = []
    private(set) var weights: [Float] = []

    /// Works out which person is them: by face, by being the only one there, or by
    /// matching their clothes in another photo from that day.
    private static func theirBodies(_ photos: [Scored], _ times: [Double], _ isKnown: [Bool]) -> [[Int]] {
        let sure: [Int?] = photos.indices.map { i in
            guard isKnown[i], let bodies = photos[i].bodies else { return nil }
            if photos[i].distance <= FaceMatcher.checkCutoff, let b = bodies.firstIndex(where: { $0.face != nil && $0.face == photos[i].best }) { return b }
            return bodies.count == 1 ? 0 : nil
        }
        let anchors = photos.indices.filter { sure[$0] != nil }
        return photos.indices.map { i in
            guard isKnown[i], let bodies = photos[i].bodies else { return [] }
            if let b = sure[i] { return [b] }
            var best: (body: Int, distance: Float)?
            for a in anchors where abs(times[a] - times[i]) <= sameDay {
                for b in bodies.indices {
                    let d = BodyMatcher.distance(bodies[b].outfit, photos[a].bodies![sure[a]!].outfit)
                    if d < best?.distance ?? 0.35 { best = (b, d) }
                }
            }
            if let best { return [best.body] }
            return Array(bodies.indices)
        }
    }

    // MARK: - Reading the clues

    private struct Found {
        var values = [Float](repeating: 0, count: Clue.allCases.count)
        var isSameShot = false
        var time: Double?
        subscript(_ clue: Clue) -> Float {
            get { values[clue.rawValue] }
            set { values[clue.rawValue] = newValue }
        }
    }

    /// Never counts a photo as evidence about itself, so known photos can be used to learn.
    private func read(_ i: Int) -> Found {
        let photo = photos[i], bodies = photo.bodies ?? []
        var found = Found()
        found[.someoneThere] = bodies.isEmpty && photo.faces.isEmpty ? 0 : 1
        if photo.distance.isFinite { found[.face] = min(1, max(0, (1 - photo.distance) / 0.4)) }
        if let cell = Self.cell(photo.place), let here = places[cell] {
            found[.placeOften] = Float(here.known - (isKnown[i] ? 1 : 0)) / Float(here.all - 1 + 5)
        }
        let hour = range(i, within: 3600)
        found[.around] = Float(knownBefore[hour.upperBound] - knownBefore[hour.lowerBound] - (isKnown[i] ? 1 : 0)) / Float(hour.count - 1 + 3)

        var closest = Float.infinity, compared = false, rival = Float.infinity, sameShotClash = false
        var lookTime: Double?, clothesTime: Double?
        for k in range(i, within: Self.sameDay) where k != i && (isKnown[k] || isWrong[k]) {
            let other = photos[k], gap = abs(times[k] - times[i])
            let otherBodies = other.bodies ?? []
            // People who are with them, or in photos you ruled out, are definitely someone else.
            for r in otherBodies.indices where isWrong[k] || (theirs[k].count == 1 && theirs[k][0] != r) {
                for body in bodies { rival = min(rival, BodyMatcher.distance(body.outfit, otherBodies[r].outfit)) }
            }
            guard isKnown[k] else { continue }

            found[.near] = max(found[.near], Float(exp(-gap / 1200)))
            if let metres = Self.metres(photo.place, other.place), metres < Self.sameSpot { found[.samePlace] = 1 }

            for scene in photo.scenes ?? [] {
                for theirScene in other.scenes ?? [] {
                    let look = Self.likeness(scene.print, theirScene.print)
                    if look > found[.lookalike] { found[.lookalike] = look; lookTime = scene.time }
                    if look >= Self.sameShot, gap <= 600, bodies.count >= min(1, otherBodies.count) { found.isSameShot = true }
                }
            }
            let certainty: Float = theirs[k].count == 1 ? 1 : 0.5
            for t in theirs[k] {
                for body in bodies {
                    let d = BodyMatcher.distance(body.outfit, otherBodies[t].outfit)
                    if certainty == 1, gap <= 2 * 3600 { compared = true }
                    closest = min(closest, d)
                    let clothes = min(1, max(0, (0.5 - d) / 0.35)) * certainty
                    if clothes > found[.clothes] {
                        found[.clothes] = clothes
                        clothesTime = body.time
                        if let a = body.hair, let b = otherBodies[t].hair { found[.hair] = max(0, 1 - 1.5 * BodyMatcher.colourDistance(a, b)) }
                    }
                }
            }
        }
        if compared, closest > 0.5 { found[.wrongClothes] = 1; sameShotClash = true }
        if rival < closest, rival < 0.35 { found[.someoneElse] = 1; sameShotClash = true }
        if sameShotClash { found.isSameShot = false }
        found.time = found[.clothes] > 0 ? clothesTime : lookTime
        return found
    }

    /// The same moment shot twice scores near 1. Two photos of different things score 0.
    static func likeness(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        return min(1, max(0, 1 - (1 - vDSP.dot(a, b)) / 0.4))
    }
    private static let sameShot: Float = 0.9

    private func range(_ i: Int, within seconds: Double) -> Range<Int> {
        func first(_ isPast: (Double) -> Bool) -> Int {
            var low = 0, high = times.count
            while low < high { let mid = (low + high) / 2; if isPast(times[mid]) { high = mid } else { low = mid + 1 } }
            return low
        }
        return first { $0 >= times[i] - seconds }..<first { $0 > times[i] + seconds }
    }

    private static func metres(_ a: Scored.Place?, _ b: Scored.Place?) -> Double? {
        guard let a, let b else { return nil }
        let north = (a.latitude - b.latitude) * 111_000
        let east = (a.longitude - b.longitude) * 111_000 * cos(a.latitude * .pi / 180)
        return hypot(north, east)
    }

    /// A square of roughly 200 metres.
    private static func cell(_ place: Scored.Place?) -> [Int]? {
        place.map { [Int(($0.latitude * 500).rounded()), Int(($0.longitude * 500 * cos($0.latitude.rounded() * .pi / 180)).rounded())] }
    }

    // MARK: - Learning what counts

    private func chance(_ values: [Float]) -> Float { Self.chance(values, weights) }

    private static func chance(_ values: [Float], _ weights: [Float]) -> Float {
        var total = weights[values.count]
        for i in values.indices { total += values[i] * weights[i] }
        return 1 / (1 + exp(-total))
    }

    /// Nudges the weights until they'd have found the photos you ticked and skipped the
    /// ones you didn't (logistic regression, held near the starting weights so a few odd
    /// photos can't throw it off). Photos you haven't looked at yet are left out, because
    /// they may well be ones it should be finding.
    private func learn() -> [Float] {
        let start = Clue.allCases.map(\.weight) + [Self.startingPoint]
        let examples = photos.indices.compactMap { i -> (values: [Float], isThem: Bool)? in
            if isKnown[i] { return (clues[i].values, true) }
            return isWrong[i] || passed.contains(photos[i].assetID) ? (clues[i].values, false) : nil
        }
        let yes = Float(examples.count { $0.isThem }), no = Float(examples.count) - yes
        guard yes >= 8, no >= 8 else { return start }
        // Usually there are far more photos without them. Don't let those drown out your ticks.
        let balance = min(1, 2 * yes / no)

        var weights = start
        let size = yes + no * balance, pull = 4 / (size + 40)
        for _ in 0..<150 {
            var change = [Float](repeating: 0, count: weights.count)
            for example in examples {
                let error = (Self.chance(example.values, weights) - (example.isThem ? 1 : 0)) * (example.isThem ? 1 : balance)
                for i in example.values.indices { change[i] += error * example.values[i] }
                change[weights.count - 1] += error
            }
            for i in weights.indices {
                weights[i] -= 1.5 * (change[i] / size + pull * 0.1 * (weights[i] - start[i]))
                // A clue can matter more or less, but never flip its meaning.
                let limits = i == weights.count - 1 ? [start[i] - 1, start[i] + 1] : [start[i] * 0.4, start[i] * 1.8]
                weights[i] = min(limits.max()!, max(limits.min()!, weights[i]))
            }
        }
        return weights
    }
}
