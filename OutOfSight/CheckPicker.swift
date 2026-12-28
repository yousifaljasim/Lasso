import Foundation

/// A scanned photo or video, and any faces found in it.
struct Scored: Identifiable, Codable {
    struct Face {
        let print: FacePrint
        /// Where the face is, from 0 to 1 with the origin at the bottom left.
        let box: CGRect
        /// For videos: seconds from the start, and a small copy of that frame.
        var time: Double?
        var still: Data?
    }

    struct Body: Codable {
        let outfit: BodyMatcher.Outfit
        let box: CGRect
        /// Whose face it is, as a place in `faces`. Nil if their face can't be seen.
        let face: Int?
        var hair: [Float]?
        var time: Double?
        /// Only when no face from the same frame already has one.
        var still: Data?
    }

    var id: String { assetID }
    let assetID: String
    let date: Date?
    /// Every face in the photo, kept so we can re-check it without loading it again.
    let faces: [Face]
    /// How far the best-matching face is from the person. Only used for sorting.
    var distance: Float = .infinity
    /// Which face that was.
    var best: Int?
    /// Seconds, for videos only.
    var duration: Double?

    /// Everyone in it, whether or not their face can be seen. Nil for scans saved
    /// before the app looked at clothes.
    var bodies: [Body]?

    /// What the whole picture looks like. Videos have one for each moment with someone in it.
    struct Scene {
        let print: [Float]
        var time: Double?
    }
    struct Place: Codable {
        let latitude, longitude: Double
    }
    /// Nil for scans saved before the app compared whole photos.
    var scenes: [Scene]?
    /// Where it was taken, if the camera saved that.
    var place: Place?

    func still(at time: Double) -> Data? {
        faces.first { $0.time == time && $0.still != nil }?.still ?? bodies?.first { $0.time == time && $0.still != nil }?.still
    }

    /// Faces that belong to someone other than this one. In a photo that's all the
    /// others. In a video the same person turns up in frame after frame, so a face
    /// from another frame only counts if it looks different.
    func otherPeople(than i: Int) -> [Int] {
        faces.indices.filter { j in
            j != i && (faces[j].time == faces[i].time
                       || FaceMatcher.distance(faces[i].print, faces[j].print) > FaceMatcher.likelyCutoff)
        }
    }
}

/// One question in the quick check: "Is this them?"
struct CheckFace: Identifiable {
    let id = UUID()
    let assetID: String
    let face: Scored.Face
    /// If nobody else is in it, a "No" settles the whole photo.
    let isOnlyFace: Bool
}

/// Chooses which faces are worth asking about.
enum CheckPicker {
    static let count = 12
    /// Too few to be worth interrupting anyone for.
    static let minimum = 3
    /// The rest are faces the app thinks are strangers, because that's where the
    /// photos it badly misjudged end up.
    private static let unsureCount = 8
    private static let unsureLimit: Float = 0.85
    /// Closer than this is the same look again, such as a burst from one evening.
    private static let sameLook: Float = 0.25

    static func pick(from photos: [Scored], person: FaceMatcher.Person,
                     isLikely: (Scored) -> Bool, isSettled: (Scored) -> Bool) -> [CheckFace] {
        // Strangers photographed around the same time as a likely match are the
        // best bet for being the same person looking different.
        var busyDays: Set<Int> = []
        for photo in photos where isLikely(photo) {
            if let day = day(photo) { busyDays.formUnion([day - 1, day, day + 1]) }
        }

        let known = person.examples + person.notThem
        var unsure: [(face: CheckFace, distance: Float)] = []
        var strangers: [(face: CheckFace, distance: Float, sameEvent: Bool)] = []
        for photo in photos where !isLikely(photo) && !isSettled(photo) {
            guard let i = photo.best, case let best = (photo.faces[i], photo.distance),
                  !known.contains(where: { FaceMatcher.distance($0, best.0.print) < sameLook }) else { continue }
            let face = CheckFace(assetID: photo.assetID, face: best.0, isOnlyFace: photo.otherPeople(than: i).isEmpty)
            if best.1 <= unsureLimit {
                unsure.append((face, best.1))
            } else {
                strangers.append((face, best.1, day(photo).map(busyDays.contains) ?? false))
            }
        }
        unsure.sort { $0.distance < $1.distance }
        strangers.sort { $0.sameEvent != $1.sameEvent ? $0.sameEvent : $0.distance < $1.distance }

        var chosen: [CheckFace] = []
        func add(_ faces: [CheckFace], upTo limit: Int) {
            for face in faces where chosen.count < limit {
                if !chosen.contains(where: { FaceMatcher.distance($0.face.print, face.face.print) < sameLook }) {
                    chosen.append(face)
                }
            }
        }
        add(unsure.map(\.face), upTo: unsureCount)
        add(strangers.map(\.face), upTo: count)
        add(unsure.map(\.face), upTo: count) // top up if there weren't enough strangers
        return chosen
    }

    private static func day(_ photo: Scored) -> Int? {
        photo.date.map { Int(($0.timeIntervalSince1970 / 43_200).rounded(.down)) } // half days
    }
}
