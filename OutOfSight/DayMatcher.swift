import Foundation

/// Settles faces that are close but not certain, using the rest of that day.
///
/// It starts from photos they're definitely in, then adds up what the others taken around
/// then have in common with those: the face, the outfit, and how soon before or after.
/// Ones that are clearly them become starting points for the next round.
enum DayMatcher {
    struct Match {
        let chance: Float
        /// False when only their clothes gave them away. That's a suggestion, not a match.
        let byFace: Bool
    }

    private static let sameDay: TimeInterval = 12 * 3600
    private static let rounds = 4
    /// Only the closest in time are compared, so a day with hundreds of photos stays quick.
    private static let mostAnchors = 60
    /// Total evidence needed. Around 92% sure if every clue were independent.
    private static let enough: Float = 2.5
    /// A face that can be seen but looks less like them than this is never matched on clothes.
    private static let faceLimit = FaceMatcher.checkCutoff
    /// How close it has to be to their face in another photo from that day instead.
    private static let sameFace: Float = 0.5

    /// Someone in a photo: a face, the clothes that go with it, or both.
    private struct Someone {
        let face: Int?
        let outfit: BodyMatcher.Outfit?
        /// How far the face is from the person we're looking for.
        let distance: Float
    }

    /// - Parameters:
    ///   - known: photos they're in for certain.
    ///   - blocked: photos you've said no to, or looked at and left.
    ///   - unticked: ones you unticked, which may not be them, so nothing is worked out from those.
    static func find(in photos: [Scored], person: FaceMatcher.Person, known: Set<String>, blocked: Set<String>, unticked: Set<String> = []) -> [String: Match] {
        let photos = photos.filter { $0.date != nil }.sorted { $0.date! < $1.date! }
        let times = photos.map { $0.date!.timeIntervalSinceReferenceDate }
        let people = photos.map { everyone(in: $0, person) }

        /// Which one is them, in photos where that's settled.
        var them: [Int: Someone] = [:]
        for i in photos.indices where known.contains(photos[i].assetID) {
            let closest = people[i].filter { $0.face != nil }.min { $0.distance < $1.distance }
            if let closest, closest.distance <= FaceMatcher.checkCutoff { them[i] = closest } else if people[i].count == 1, people[i][0].face == nil { them[i] = people[i][0] }
        }
        // Nobody is in a photo twice, so anyone else in one with them is someone else. The ones who
        // look a bit like them, such as a sister, are worth remembering for every other day.
        var lookalikes: [FacePrint] = []
        for (i, who) in them {
            for other in others(in: photos[i], than: who) where person.distance(to: photos[i].faces[other].print) < 0.9 {
                lookalikes.append(photos[i].faces[other].print)
            }
        }
        func isLookalike(_ who: Someone, in photo: Scored) -> Bool {
            guard let f = who.face, !lookalikes.isEmpty else { return false }
            let print = photo.faces[f].print
            return lookalikes.contains { FaceMatcher.distance($0, print) < min(who.distance, FaceMatcher.checkCutoff) }
        }
        them = them.filter { !isLookalike($0.value, in: photos[$0.key]) }
        guard !them.isEmpty else { return [:] }
        let clothes = Clothes(them, people, photos, times)
        var found: [String: Match] = [:], settled = Set(them.keys)

        for _ in 0..<rounds {
            let anchors = them.keys.sorted()
            var new: [Int: Someone] = [:]
            for i in photos.indices where !settled.contains(i) && !known.contains(photos[i].assetID) && !blocked.contains(photos[i].assetID) {
                let near = nearest(anchors, to: i, times)
                guard !near.isEmpty else { continue }
                let gap = near.map { abs(times[$0] - times[i]) }.min()!
                // Friends who were there too, by their faces. If they're dressed alike, the outfit says little.
                let friends = near.flatMap { a in Self.others(in: photos[a], than: them[a]!).compactMap { people[a][$0].outfit } }
                var best: (who: Someone, total: Float)?
                for who in people[i] where !isLookalike(who, in: photos[i]) {
                    let total = evidence(for: who, in: photos[i], gap: gap, near: near, them: them, photos: photos, times: times, at: times[i], friends: friends, clothes: clothes)
                    if total > best?.total ?? -.infinity { best = (who, total) }
                }
                if let best, best.total >= enough {
                    // Working outwards from a guess about clothes would pull in strangers.
                    if best.who.face != nil { new[i] = best.who }
                    found[photos[i].assetID] = Match(chance: 1 / (1 + exp(-best.total)), byFace: best.who.face != nil)
                }
            }
            if new.isEmpty { break }
            settled.formUnion(new.keys)
            them.merge(new.filter { !unticked.contains(photos[$0.key].assetID) }) { old, _ in old }
        }
        return found
    }

    /// Above 0 points to them, below 0 points away.
    private static func evidence(for who: Someone, in photo: Scored, gap: TimeInterval, near: [Int], them: [Int: Someone], photos: [Scored],
                                 times: [Double], at time: Double, friends: [BodyMatcher.Outfit], clothes: Clothes) -> Float {
        var total: Float = -2
        // Photos of someone come in runs.
        total += Float(exp(-gap / 3600)) + (gap <= 600 ? 0.5 : 0)

        if let f = who.face {
            // The same face later that day, in the same light with the same hair, is often far closer than your chosen photos.
            let thatDay = near.compactMap { a in them[a]!.face.map { FaceMatcher.distance(photos[a].faces[$0].print, photo.faces[f].print) } }.min() ?? .infinity
            guard who.distance <= faceLimit || (thatDay <= sameFace && who.distance < 1) else { return -.infinity }
            total += min(4, max(-3, 20 * max(0.76 - who.distance, 0.7 - thatDay)))
        }

        guard let outfit = who.outfit else { return who.face == nil ? -.infinity : total }
        var closest = Float.infinity, soon = Float.infinity
        for a in near {
            guard let theirs = them[a]!.outfit else { continue }
            let d = BodyMatcher.distance(outfit, theirs)
            closest = min(closest, d)
            if abs(times[a] - time) <= 2 * 3600 { soon = min(soon, d) }
        }
        var worn: Float = 0
        if closest.isFinite {
            worn = clothes.evidence(closest)
            // A different outfit later on just means they got changed.
            if worn < 0, !soon.isFinite { worn = 0 }
            let friend = friends.map { BodyMatcher.distance(outfit, $0) }.min() ?? .infinity
            if friend.isFinite { worn -= max(0, clothes.evidence(friend)) }
        }
        // With no face to go on, the outfit has to be a very good match and from the same outing.
        if who.face == nil, worn < 3 || gap > 1800 { return -.infinity }
        return total + worn
    }

    private static func everyone(in photo: Scored, _ person: FaceMatcher.Person) -> [Someone] {
        let bodies = photo.bodies ?? []
        return photo.faces.indices.map { f in
            Someone(face: f, outfit: bodies.first { $0.face == f }?.outfit, distance: person.distance(to: photo.faces[f].print))
        } + bodies.filter { $0.face == nil }.map { Someone(face: nil, outfit: $0.outfit, distance: .infinity) }
    }

    /// The faces in this photo that can't be theirs. `everyone` lists faces first, in the same order.
    private static func others(in photo: Scored, than who: Someone) -> [Int] {
        // Two very similar faces are more likely to be a mirror or a photo of a photo.
        guard let f = who.face else { return [] }
        return photo.otherPeople(than: f).filter { FaceMatcher.distance(photo.faces[f].print, photo.faces[$0].print) > 0.3 }
    }

    /// The settled photos from the same day, closest first.
    private static func nearest(_ anchors: [Int], to i: Int, _ times: [Double]) -> [Int] {
        var low = 0, high = anchors.count
        while low < high { let mid = (low + high) / 2; if anchors[mid] < i { low = mid + 1 } else { high = mid } }
        var before = low - 1, after = low, out: [Int] = []
        while out.count < mostAnchors {
            let a = before >= 0 ? times[i] - times[anchors[before]] : .infinity, b = after < anchors.count ? times[anchors[after]] - times[i] : .infinity
            guard min(a, b) <= sameDay else { break }
            if a <= b { out.append(anchors[before]); before -= 1 } else { out.append(anchors[after]); after += 1 }
        }
        return out
    }

    /// What counts as the same outfit, measured from this library: how much their own clothes
    /// vary between photos a couple of hours apart, against how different their friends' are.
    private struct Clothes {
        private var middle: Float, steep: Float

        init(_ them: [Int: Someone], _ people: [[Someone]], _ photos: [Scored], _ times: [Double]) {
            // Typical values, which count as 30 pairs until there's enough to measure.
            var same: [Float] = Array(repeating: 0.24, count: 30), different: [Float] = Array(repeating: 0.5, count: 30)
            let settled = them.keys.sorted()
            for (n, a) in settled.enumerated() {
                guard let mine = them[a]!.outfit else { continue }
                for other in DayMatcher.others(in: photos[a], than: them[a]!) {
                    if let theirs = people[a][other].outfit { different.append(BodyMatcher.distance(mine, theirs)) }
                }
                for b in settled[(n + 1)...].prefix(4) where times[b] - times[a] <= 2 * 3600 {
                    if let later = them[b]!.outfit { same.append(BodyMatcher.distance(mine, later)) }
                }
            }
            func middleOf(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
            let a = middleOf(same), b = max(middleOf(different), a + 0.12)
            middle = (a + b) / 2
            steep = min(30, 5.5 / (b - a))
        }

        func evidence(_ distance: Float) -> Float { min(3.5, max(-2.5, (middle - distance) * steep * 1.3)) }
    }
}
