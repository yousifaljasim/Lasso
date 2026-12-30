import CoreLocation
import Photos
import SwiftUI

/// Everything in the photo library, grouped by where and when it was taken.
@Observable @MainActor
final class Library {
    struct Item: Identifiable {
        let id: String
        let day: Date?
        let month: Date?
        /// The rough area it was taken in. Nil if the camera didn't save a location.
        let area: Area?
        let duration: Double?
    }

    /// A square about 5 km across.
    struct Area: Hashable {
        let north, east: Int
        var key: String { "\(north),\(east)" }
    }

    struct Group: Identifiable {
        let name: String
        let items: [Item]
        var id: String { name }
        /// Names are "City, Country", or only one of them when that's all Apple knows.
        var city: String { country == nil ? name : name.components(separatedBy: ", ").dropLast().joined(separator: ", ") }
        var country: String? {
            let parts = name.components(separatedBy: ", ")
            return parts.count > 1 ? parts.last : nil
        }
    }

    struct Country: Identifiable {
        let name: String
        let places: [Group] // most photos first
        var id: String { "country " + name }

        /// Everywhere in it if the country matches, or only the places that do. Accents don't matter.
        func matching(_ words: String) -> Country? {
            if name.localizedStandardContains(words) { return self }
            let found = places.filter { $0.city.localizedStandardContains(words) }
            return found.isEmpty ? nil : Country(name: name, places: found)
        }
    }

    private(set) var items: [Item] = [] // newest first
    private(set) var isLoading = false
    private(set) var noAccess = false
    private(set) var months: [(month: Date, items: [Item])] = []
    private(set) var places: [Group] = []
    /// The same places by country, the one with the most photos first.
    private(set) var countries: [Country] = []
    /// The same places, with the one you were at most recently first.
    private(set) var journey: [Group] = []
    private(set) var withoutPlace = 0

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        noAccess = status != .authorized && status != .limited
        guard !noAccess else { return }
        (items, centres) = await Task.detached { Self.read() }.value
        byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        months = Dictionary(grouping: items.filter { $0.month != nil }) { $0.month! }
            .map { ($0.key, $0.value) }.sorted { $0.0 > $1.0 }
        groupPlaces()
        if namesPlaces { namePlaces() }
    }

    nonisolated private static func read() -> ([Item], [Area: CLLocationCoordinate2D]) {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType IN %@", [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
        var items: [Item] = [], sums: [Area: (north: Double, east: Double, count: Double)] = [:]
        let calendar = Calendar.current
        var monthOf: [Date: Date] = [:]
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            var area: Area?
            if let at = asset.location?.coordinate, CLLocationCoordinate2DIsValid(at), at.latitude != 0 || at.longitude != 0 {
                let here = Area(north: Int((at.latitude * 20).rounded(.down)), east: Int((at.longitude * 20).rounded(.down)))
                area = here
                let sum = sums[here] ?? (0, 0, 0)
                sums[here] = (sum.north + at.latitude, sum.east + at.longitude, sum.count + 1)
            }
            let day = asset.creationDate.map(calendar.startOfDay)
            if let day, monthOf[day] == nil { monthOf[day] = calendar.dateInterval(of: .month, for: day)?.start }
            items.append(Item(id: asset.localIdentifier, day: day, month: day.flatMap { monthOf[$0] },
                              area: area, duration: asset.mediaType == .video ? asset.duration : nil))
        }
        return (items, sums.mapValues { .init(latitude: $0.north / $0.count, longitude: $0.east / $0.count) })
    }

    // MARK: - Naming places

    /// Looking up a name means asking Apple Maps, so it's off until you say so.
    private(set) var namesPlaces = UserDefaults.standard.bool(forKey: "namesPlaces")
    private(set) var isNaming = false
    private(set) var namingFailed = false
    private var names = UserDefaults.standard.dictionary(forKey: "placeNames") as? [String: String] ?? [:]
    private var centres: [Area: CLLocationCoordinate2D] = [:]
    private var byID: [String: Item] = [:]

    func turnOnPlaces() {
        namesPlaces = true
        UserDefaults.standard.set(true, forKey: "namesPlaces")
        namePlaces()
    }

    func namePlaces() {
        guard !isNaming else { return }
        let counts = Dictionary(items.compactMap(\.area).map { ($0, 1) }, uniquingKeysWith: +)
        let unnamed = counts.keys.filter { names[$0.key] == nil }.sorted { counts[$0]! > counts[$1]! } // busiest first
        guard !unnamed.isEmpty else { return }
        isNaming = true
        namingFailed = false
        Task {
            let geocoder = CLGeocoder()
            for area in unnamed {
                guard let centre = centres[area] else { continue }
                // Rounded to about 1 km, so an exact address never leaves the phone.
                let rough = CLLocation(latitude: (centre.latitude * 100).rounded() / 100, longitude: (centre.longitude * 100).rounded() / 100)
                do {
                    let found = try await geocoder.reverseGeocodeLocation(rough).first
                    let parts = [found?.locality ?? found?.subAdministrativeArea ?? found?.administrativeArea ?? found?.ocean ?? found?.name, found?.country]
                    names[area.key] = parts.compactMap { $0 }.joined(separator: ", ")
                } catch let error as CLError where error.code == .geocodeFoundNoResult {
                    names[area.key] = ""
                } catch {
                    namingFailed = true // offline, or Apple wants us to slow down
                    break
                }
                UserDefaults.standard.set(names, forKey: "placeNames")
                groupPlaces()
                try? await Task.sleep(for: .seconds(1.2)) // Apple allows roughly one a second
            }
            isNaming = false
        }
    }

    private func groupPlaces() {
        withoutPlace = items.count { $0.area == nil }
        places = Dictionary(grouping: items.filter { place(of: $0) != nil }) { place(of: $0)! }
            .map { Group(name: $0.key, items: $0.value) }.sorted { ($1.items.count, $0.name) < ($0.items.count, $1.name) }
        let other = "Somewhere else"
        countries = Dictionary(grouping: places) { $0.country ?? other }
            .map { (country: Country(name: $0.key, places: $0.value), photos: $0.value.reduce(0) { $0 + $1.items.count }) }
            .sorted { ($0.country.name == other ? 1 : 0, $1.photos, $0.country.name) < ($1.country.name == other ? 1 : 0, $0.photos, $1.country.name) }
            .map(\.country)
        journey = places.sorted { ($0.items.first?.day ?? .distantPast, $1.name) > ($1.items.first?.day ?? .distantPast, $0.name) }
    }

    /// The name of the place a photo was taken, if you've turned names on.
    func placeName(_ id: String) -> String? { byID[id].flatMap(place) }

    private func place(of item: Item) -> String? {
        guard let name = item.area.flatMap({ names[$0.key] }), !name.isEmpty else { return nil }
        return name
    }

    // MARK: - Scenery

    /// What each place looks like, by name. Kept, so photos are only looked at once.
    private(set) var scenery = (UserDefaults.standard.dictionary(forKey: "scenery") as? [String: String] ?? [:]).compactMapValues(Scenery.init)

    func findScenery(for place: Group) async {
        guard scenery[place.name] == nil, let found = await Scenery.guess(from: place.items.map(\.id)), scenery[place.name] == nil else { return }
        setScenery(found, for: place.name)
    }

    func setScenery(_ new: Scenery, for name: String) {
        scenery[name] = new
        UserDefaults.standard.set(scenery.mapValues(\.rawValue), forKey: "scenery")
    }

    // MARK: - Filtering

    struct Filter: Equatable {
        var place: String?
        var month: Date?
        var isOn: Bool { place != nil || month != nil }
    }

    func matches(_ id: String, _ filter: Filter) -> Bool {
        guard filter.isOn else { return true }
        guard let item = byID[id] else { return false }
        return (filter.place == nil || place(of: item) == filter.place) && (filter.month == nil || item.month == filter.month)
    }

    /// The places and months these photos cover, for the filter menu.
    func choices(for ids: [String]) -> (places: [String], months: [Date]) {
        let found = ids.compactMap { byID[$0] }
        return (Set(found.compactMap(place)).sorted(), Set(found.compactMap(\.month)).sorted(by: >))
    }
}

/// Ordinary albums in the Photos app. Adding to one doesn't move or copy the photo.
enum Albums {
    struct Album: Identifiable {
        let id: String
        let name: String
        let count: Int
        let cover: String?
    }

    enum Problem: LocalizedError {
        case gone
        var errorDescription: String? { "That album or those photos can't be found any more." }
    }

    static func all() -> [Album] {
        var out: [Album] = []
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { album, _, _ in
            guard album.canPerform(.addContent) else { return }
            let inside = PHAsset.fetchAssets(in: album, options: nil)
            out.append(Album(id: album.localIdentifier, name: album.localizedTitle ?? "Untitled", count: inside.count, cover: inside.lastObject?.localIdentifier))
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func ids(in album: String) -> Set<String> {
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album], options: nil).firstObject else { return [] }
        var out: Set<String> = []
        PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { asset, _, _ in out.insert(asset.localIdentifier) }
        return out
    }

    static func create(_ name: String, with ids: [String]) async throws -> Int {
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        guard assets.count > 0 else { throw Problem.gone }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name).addAssets(assets)
        }
        return assets.count
    }

    /// Returns how many weren't in it already.
    static func add(_ ids: [String], to album: Album) async throws -> Int {
        guard let collection = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [album.id], options: nil).firstObject else { throw Problem.gone }
        var already: Set<String> = []
        PHAsset.fetchAssets(in: collection, options: nil).enumerateObjects { asset, _, _ in already.insert(asset.localIdentifier) }
        let new = ids.filter { !already.contains($0) }
        guard !new.isEmpty else { return 0 }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: new, options: nil)
        guard assets.count > 0 else { throw Problem.gone }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: collection)?.addAssets(assets)
        }
        return assets.count
    }
}
