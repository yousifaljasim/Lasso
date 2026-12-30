import Foundation

/// Decides which list every photo belongs in. It looks at the whole scan at once, which takes a
/// moment with thousands of photos, so it runs away from the screen.
enum Matching {
    struct Input {
        /// Photos in the lists, then ones that only count as evidence because they're in the vault.
        var shown: [Scored], hidden: [Scored]
        /// The faces you picked at the start.
        var chosen: [FacePrint]
        var lessons: [Lesson]
        var selected: Set<String>, autoPicked: Set<String>, leftOut: Set<String>, passed: Set<String>, unticked: Set<String>
        var wantsCheck: Int?
    }

    struct Place {
        var distance: Float
        var best: Int?
    }

    struct Output {
        var person: FaceMatcher.Person
        var places: [String: Place] = [:]
        /// Every photo that's likely them, and every one that might be.
        var likely: Set<String> = [], unsure: Set<String> = []
        /// For videos, the moment that gave them away when their face didn't.
        var times: [String: Double] = [:]
        /// The same picture saved more than once.
        var copies: [[String]] = []
        var check: [CheckFace] = []
    }

    static func run(_ input: Input) -> Output {
        let ruledOut = Lesson.ruledOut(input.lessons), taught = Lesson.taught(input.lessons)
        var photos = input.shown + input.hidden
        let person = person(from: photos, chosen: input.chosen, lessons: input.lessons)
        for i in photos.indices { score(&photos[i], against: person) }

        var out = Output(person: person)
        for photo in photos { out.places[photo.assetID] = Place(distance: photo.distance, best: photo.best) }

        let doubted = ruledOut.union(input.unticked).union(input.leftOut)
        let known = Set(photos.filter { taught.contains($0.assetID) || ($0.isFaceMatch && !doubted.contains($0.assetID)) }.map(\.assetID))
        var byDay: [String: DayMatcher.Match] = [:], byClues: Set<String> = []
        if !known.isEmpty {
            let unticked = input.unticked.union(input.leftOut)
            byDay = DayMatcher.find(in: photos, person: person, known: known,
                                    blocked: ruledOut.union(input.passed.subtracting(input.selected).subtracting(input.autoPicked)), unticked: unticked)
            let certain = known.union(byDay.filter { $0.value.byFace && !unticked.contains($0.key) }.keys)
            let clues = Clues(photos: photos, known: certain, ruledOut: ruledOut, passed: input.passed.subtracting(input.selected))
            for match in clues.matches(for: Set(input.shown.map(\.assetID)).subtracting(ruledOut)) {
                byClues.insert(match.id)
                if let time = match.time { out.times[match.id] = time }
            }
        }

        // Only a face, or your say-so, makes a photo likely. Clothes and places on their own can only suggest one.
        for photo in photos {
            let id = photo.assetID
            if taught.contains(id) { out.likely.insert(id); continue }
            if ruledOut.contains(id) {
                if photo.distance <= FaceMatcher.checkCutoff { out.unsure.insert(id) }
            } else if photo.isFaceMatch || byDay[id]?.byFace == true { out.likely.insert(id)
            } else if photo.distance <= FaceMatcher.checkCutoff || byDay[id] != nil || byClues.contains(id) { out.unsure.insert(id) }
        }

        // Copies of one picture always go in the same list, as one.
        out.copies = copies(in: input.shown)
        for ids in out.copies {
            if ids.contains(where: out.likely.contains), !ids.contains(where: ruledOut.contains) { out.likely.formUnion(ids) }
            else if ids.contains(where: { out.unsure.contains($0) || out.likely.contains($0) }) { out.unsure.formUnion(ids.filter { !out.likely.contains($0) }) }
        }
        out.unsure.subtract(out.likely)

        if let least = input.wantsCheck {
            let settled = taught.union(ruledOut), likely = out.likely
            let faces = CheckPicker.pick(from: Array(photos.prefix(input.shown.count)), person: person,
                                         isLikely: { likely.contains($0.assetID) }, isSettled: { settled.contains($0.assetID) })
            if faces.count >= least { out.check = faces }
        }
        return out
    }

    static func score(_ photo: inout Scored, against person: FaceMatcher.Person) {
        let distances = photo.faces.map { person.distance(to: $0.print) }
        photo.best = distances.indices.min { distances[$0] < distances[$1] }
        photo.distance = photo.best.map { distances[$0] } ?? .infinity
    }

    // MARK: - Who is who

    /// Works out what they look like, and what the people they're photographed with look like.
    static func person(from photos: [Scored], chosen: [FacePrint], lessons: [Lesson]) -> FaceMatcher.Person {
        var them: [FacePrint] = [], notThem: [FacePrint] = []
        for lesson in lessons { // the latest answer about a face counts
            them.removeAll { lesson.notThem.contains($0) }
            notThem.removeAll { lesson.them.contains($0) }
            them += lesson.them; notThem += lesson.notThem
        }
        var person = FaceMatcher.Person(average: FaceMatcher.average(chosen), examples: chosen, notThem: notThem)
        guard !chosen.isEmpty else { return person }
        // Worked out from the photos you picked and nothing else, so one bad lesson can't spoil it.
        person.others = companions(in: photos, person)
        // Then add faces that are certainly them, from every angle, so harder ones have something to match.
        person.sure = sureFaces(in: photos, person)
        // You may have ticked a photo where only your own face was visible. That face isn't theirs, so
        // a learned one has to look something like them.
        let certain = chosen + person.sure
        person.examples += them.filter { face in
            let near = FaceMatcher.Person.closest(certain, to: face, 3)
            return !person.isSomeoneElse(face) && near.reduce(0, +) / Float(max(near.count, 1)) < 0.65
        }
        person.sure = sureFaces(in: photos, person)
        return person
    }

    private static func sureFaces(in photos: [Scored], _ person: FaceMatcher.Person) -> [FacePrint] {
        let sure = photos.compactMap { photo -> FacePrint? in
            let near = photo.faces.filter { !$0.isSmall }.map { (print: $0.print, d: person.distance(to: $0.print)) }.min { $0.d < $1.d }
            return near.flatMap { $0.d <= 0.5 ? $0.print : nil }
        }
        return stride(from: 0, to: sure.count, by: (sure.count + mostSure - 1) / mostSure + (sure.isEmpty ? 1 : 0)).map { sure[$0] }
    }
    private static let mostSure = 300

    /// Nobody is in a photo twice. So anyone else beside a face that's certainly them is a different
    /// person, and photos of that person alone can be ruled out.
    private static func companions(in photos: [Scored], _ person: FaceMatcher.Person) -> [FacePrint] {
        var groups: [(sum: [Float], centre: FacePrint, count: Int)] = []
        for photo in photos {
            let distances = photo.faces.map { person.distance(to: $0.print) }
            guard let me = distances.indices.min(by: { distances[$0] < distances[$1] }), distances[me] <= 0.5 else { continue }
            for other in photo.faces.indices where other != me && photo.faces[other].time == photo.faces[me].time && !photo.faces[other].isSmall {
                let print = photo.faces[other].print
                // A mirror, or a photo of a photo, would look like them.
                guard distances[other] > 0.65, FaceMatcher.distance(photo.faces[me].print, print) > 0.55 else { continue }
                let closest = groups.indices.map { ($0, FaceMatcher.distance(groups[$0].centre, print)) }.min { $0.1 < $1.1 }
                if let closest, closest.1 < 0.5 {
                    let sum = zip(groups[closest.0].sum, print).map(+)
                    groups[closest.0] = (sum, FaceMatcher.normalised(sum), groups[closest.0].count + 1)
                } else { groups.append((print, print, 1)) }
            }
        }
        // Once could be a mistake.
        return groups.filter { $0.count >= 2 }.map(\.centre)
    }

    // MARK: - Copies

    /// Sets of photos that are the same picture, such as one saved from two chats.
    static func copies(in photos: [Scored]) -> [[String]] {
        var groups: [[String]] = [], taken = Set<Int>()
        let faces = photos.indices.filter { !photos[$0].faces.isEmpty }
        for (n, i) in faces.enumerated() where !taken.contains(i) {
            var same = [i]
            for j in faces[(n + 1)...] where photos[i].faces.count == photos[j].faces.count && !taken.contains(j) && isCopy(photos[i], photos[j]) { same.append(j); taken.insert(j) }
            if same.count > 1 { groups.append(same.map { photos[$0].assetID }) }
        }
        let rest = photos.indices.filter { photos[$0].faces.isEmpty && photos[$0].duration == nil && photos[$0].scenes?.count == 1 }
        for (n, i) in rest.enumerated() where !taken.contains(i) {
            let print = photos[i].scenes![0].print
            guard !print.isEmpty else { continue }
            var same = [i]
            for j in rest[(n + 1)...] where !taken.contains(j) && FaceMatcher.distance(print, photos[j].scenes![0].print) < 0.008 { same.append(j); taken.insert(j) }
            if same.count > 1 { groups.append(same.map { photos[$0].assetID }) }
        }
        return groups
    }

    private static func isCopy(_ a: Scored, _ b: Scored) -> Bool {
        guard (a.duration == nil) == (b.duration == nil), abs((a.duration ?? 0) - (b.duration ?? 0)) < 0.5 else { return false }
        return a.faces.indices.allSatisfy { i in
            let x = a.faces[i], y = b.faces[i]
            return abs(x.box.midX - y.box.midX) < 0.015 && abs(x.box.midY - y.box.midY) < 0.015 && abs(x.box.width - y.box.width) < 0.015
                && FaceMatcher.distance(x.print, y.print) < 0.06
        }
    }
}

extension Lesson {
    // If you change your mind about a photo, the latest answer counts.
    static func taught(_ lessons: [Lesson]) -> Set<String> { lessons.reduce(into: []) { $0.subtract($1.ruledOut); $0.formUnion($1.confirmed) } }
    static func ruledOut(_ lessons: [Lesson]) -> Set<String> { lessons.reduce(into: []) { $0.subtract($1.confirmed); $0.formUnion($1.ruledOut) } }
}

extension Scored {
    /// Their face, clearly enough to tick by itself. A tiny face says less, so it has to be closer.
    var isFaceMatch: Bool {
        guard let best else { return false }
        return distance <= (faces[best].isSmall ? 0.5 : FaceMatcher.likelyCutoff)
    }
}

extension Scored.Face {
    /// Under about 60 dots wide, faces blur together.
    var isSmall: Bool { box.width < 0.045 }
}
