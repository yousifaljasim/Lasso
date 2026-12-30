import SwiftUI

/// Which photos are ticked, and how to change that. Only the photos on screen redraw when it changes.
struct Ticks {
    let has: (String) -> Bool
    /// The last one is true for photos you chose yourself, false for "Tick all".
    let set: ([String], Bool, Bool) -> Void
}

extension Ticks {
    /// For short lists, where redrawing everything is fine.
    init(_ ids: Binding<Set<String>>) {
        self.init(has: { ids.wrappedValue.contains($0) }, set: { new, on, _ in if on { ids.wrappedValue.formUnion(new) } else { ids.wrappedValue.subtract(new) } })
    }
}

/// Ticks that belong to one screen.
@Observable @MainActor
final class Picks {
    var ids: Set<String> = []
    init() {}
    func toggle(_ id: String) { if ids.remove(id) == nil { ids.insert(id) } }
    var ticks: Ticks {
        Ticks(has: { self.ids.contains($0) }, set: { new, on, _ in if on { self.ids.formUnion(new) } else { self.ids.subtract(new) } })
    }
}

extension AppModel {
    var ticks: Ticks { Ticks(has: { self.selected.contains($0) }, set: { self.tick($0, $1, byHand: $2) }) }
}

struct GridPhoto: Identifiable, Equatable {
    let id: String
    var date: Date?
    var duration: Double?
    /// How many copies of it there are, this one included.
    var copies = 1
}

/// How grids look, the same everywhere in the app.
enum GridStyle {
    static let perRow = "gridPerRow", oldestFirst = "gridOldestFirst"
    static let choices = [2, 3, 4, 5, 7]
}

/// Every grid of photos in the app: grouped by month, tap or slide to tick, pinch to change the size.
struct PhotoGrid: View {
    let photos: [GridPhoto]
    let ticks: Ticks
    /// Off for browsing, where tapping opens the photo instead.
    var isSelecting = true
    /// Off for lists where another order matters more, such as the biggest videos.
    var byDate = true
    var isVault = false
    var caption: ((String) -> String?)?
    var still: ((String) -> Data?)?
    /// What you can do to a photo once it's open. When choosing, that's only ticking it.
    var actions = ViewerActions.none
    /// Lets you tick from full screen while browsing too.
    var ticksWhenOpen = false
    /// After you close a photo.
    var closed: () -> Void = {}
    @AppStorage(GridStyle.perRow) private var saved = 3
    @AppStorage(GridStyle.oldestFirst) private var oldestFirst = false
    @State private var looking: OpenPhoto?
    @State private var finder = GridFinder()
    @State private var zoom = GridZoom()

    struct Month: Identifiable, Equatable {
        let id: Date
        let title: String
        var photos: [GridPhoto]
    }

    static let gap: CGFloat = 3, headerHeight: CGFloat = 46

    var body: some View {
        let months = months, perRow = zoom.columns
        GridCells(months: months, all: months.flatMap(\.photos), hasTitles: byDate, zoom: zoom) { month in
            MonthHeader(month: month, ticks: ticks, isSelecting: isSelecting, zoom: zoom)
        } cell: { photo in
            PhotoCell(photo: photo, ticks: ticks, isSelecting: isSelecting, isVault: isVault, perRow: perRow, zoom: zoom, caption: caption?(photo.id), still: still?(photo.id)) { play in
                show(photo.id, play, in: months)
            }
        }
        .modifier(GridStretch(zoom: zoom))
        .background {
            SlideToSelect(sections: months.map { $0.photos.map(\.id) }, header: byDate ? Self.headerHeight : nil, perRow: perRow, gap: Self.gap, ticks: ticks, isOn: isSelecting, finder: finder, zoom: zoom)
        }
        .onChange(of: saved) { zoom.follow(saved) }
        .viewer($looking, isVault: isVault, actions: isSelecting ? .none : actions, ticks: isSelecting || ticksWhenOpen ? ticks : nil) { finder.frame(of: $0) }
        .onChange(of: looking == nil) { if looking == nil { closed() } }
    }

    private func show(_ id: String, _ play: Bool, in months: [Month]) {
        $looking.open(OpenPhoto(photo: id, play: play, ids: months.flatMap { $0.photos.map(\.id) }))
    }

    private var months: [Month] {
        guard byDate else { return photos.isEmpty ? [] : [Month(id: .distantPast, title: "", photos: photos)] }
        return Self.byMonth(photos, oldestFirst: oldestFirst)
    }

    static func byMonth(_ photos: [GridPhoto], oldestFirst: Bool) -> [Month] {
        let dated = photos.filter { $0.date != nil }.sorted { oldestFirst ? $0.date! < $1.date! : $0.date! > $1.date! }
        var months: [Month] = [], span: DateInterval?
        for photo in dated {
            if let span, photo.date! >= span.start, photo.date! < span.end { months[months.count - 1].photos.append(photo); continue }
            span = Calendar.current.dateInterval(of: .month, for: photo.date!)
            months.append(Month(id: span!.start, title: photo.date!.formatted(.dateTime.month(.wide).year()), photos: [photo]))
        }
        let undated = photos.filter { $0.date == nil }
        if !undated.isEmpty { months.append(Month(id: .distantPast, title: "No date", photos: undated)) }
        return months
    }
}

/// Draws the photos on screen and just around it.
private struct GridCells<Title: View, Cell: View>: View {
    let months: [PhotoGrid.Month]
    let all: [GridPhoto]
    let hasTitles: Bool
    let zoom: GridZoom
    @ViewBuilder let title: (PhotoGrid.Month) -> Title
    @ViewBuilder let cell: (GridPhoto) -> Cell

    private struct Spot<Value>: Identifiable {
        let id: AnyHashable
        let place: Int
        let section: Int
        let value: Value
    }

    var body: some View {
        let window = zoom.window, blend = zoom.blend
        let ends = months.reduce(into: [Int]()) { $0.append(($0.last ?? 0) + $1.photos.count) }
        let photos = window.photos.clamped(to: 0..<all.count).map { Spot(id: all[$0].id, place: $0, section: section(of: $0, ends), value: all[$0]) }
        let titles = hasTitles ? window.titles.filter(months.indices.contains).map { Spot(id: months[$0].id, place: $0, section: $0, value: months[$0]) } : []
        let old = blend?.old.filter { months.indices.contains($0.section) } ?? []
        let grounds = blend == nil ? [] : Set(photos.map(\.section) + old.map(\.section)).sorted()
        GridPlacement(sections: months.map(\.photos.count), header: hasTitles ? PhotoGrid.headerHeight : nil, columns: zoom.columns) {
            ForEach(grounds, id: \.self) { section in
                Theme.ground.allowsHitTesting(false).modifier(GridSlide(zoom: zoom, section: section, piece: .ground))
                    .layoutValue(key: GridPlacement.Place.self, value: .ground(section))
            }
            ForEach(titles) { spot in
                title(spot.value).frame(height: PhotoGrid.headerHeight).modifier(GridSteady(zoom: zoom))
                    .background { if blend != nil { Theme.ground } }
                    .modifier(GridSlide(zoom: zoom, section: spot.section, piece: .title))
                    .layoutValue(key: GridPlacement.Place.self, value: .title(spot.place))
            }
            ForEach(photos) { spot in
                cell(spot.value).modifier(GridSlide(zoom: zoom, section: spot.section, piece: .photo))
                    .layoutValue(key: GridPlacement.Place.self, value: .photo(spot.place))
            }
            ForEach(old) { rows in
                GridOldRows(old: rows, zoom: zoom).modifier(GridSlide(zoom: zoom, section: rows.section, piece: .old))
                    .layoutValue(key: GridPlacement.Place.self, value: .old(rows.frame))
            }
        }
    }

    /// Which month a photo is in, given where each month ends.
    private func section(of place: Int, _ ends: [Int]) -> Int {
        var low = 0, high = ends.count - 1
        while low < high { let middle = (low + high) / 2; if ends[middle] > place { high = middle } else { low = middle + 1 } }
        return max(0, low)
    }
}

private struct MonthHeader: View {
    let month: PhotoGrid.Month
    let ticks: Ticks
    let isSelecting: Bool
    let zoom: GridZoom

    var body: some View {
        HStack(alignment: .lastTextBaseline) {
            Text(month.title).font(Theme.display(.title3)).lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
            Spacer()
            if isSelecting {
                let all = month.photos.allSatisfy { ticks.has($0.id) }
                Button(all ? "Untick" : "Tick all") { if !zoom.ignoresTaps { ticks.set(month.photos.map(\.id), !all, true) } }
                    .font(.subheadline.bold()).tint(Theme.accent).fixedSize()
                    .accessibilityLabel("\(all ? "Untick" : "Tick") all in \(month.title)")
            }
        }
        .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 8).padding(.horizontal, 4)
    }
}

/// One photo in a grid.
struct PhotoCell: View {
    let photo: GridPhoto
    let ticks: Ticks
    let isSelecting: Bool
    var isVault = false
    var perRow = 3
    var zoom: GridZoom?
    var caption: String?
    var still: Data?
    let open: (_ play: Bool) -> Void

    var body: some View {
        let isTicked = isSelecting && ticks.has(photo.id), isSmall = perRow > 4, radius: CGFloat = isSmall ? 4 : 10
        AssetThumbnail(assetID: photo.id, still: still, side: perRow < 3 ? 600 : isSmall ? 200 : 320, isVault: isVault)
            .aspectRatio(1, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay {
                if isTicked { RoundedRectangle(cornerRadius: max(0, radius - 2)).strokeBorder(Theme.line, lineWidth: isSmall ? 3 : 5) }
            }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                        .font(isSmall ? .body : .title2)
                        .foregroundStyle(isTicked ? Theme.onBrand : .white, isTicked ? Theme.brand : .white)
                        .shadow(radius: 2).padding(isSmall ? 3 : 6)
                }
            }
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    if let caption, !isSmall { tag(caption) }
                    if photo.copies > 1 { tag("×\(photo.copies)").accessibilityHidden(true) }
                }
                .padding(isSmall ? 3 : 6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if zoom?.ignoresTaps == true { return }
                if isSelecting { ticks.set([photo.id], !ticks.has(photo.id), true) } else { open(false) }
            }
            .overlay(alignment: .bottomLeading) {
                if let duration = photo.duration {
                    // Plays it without ticking it.
                    Button { if zoom?.ignoresTaps != true { open(true) } } label: {
                        Group {
                            if isSmall { Image(systemName: "play.fill") } else { Label(VideoLength.text(duration), systemImage: "play.fill") }
                        }
                        .font(.caption.bold()).foregroundStyle(.white).padding(.horizontal, 8).frame(minHeight: 26)
                        .background(.black.opacity(0.55), in: Capsule()).padding(isSmall ? 3 : 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .contextMenu {
                if isSelecting { Button(isTicked ? "Untick" : "Tick", systemImage: "checkmark.circle") { ticks.set([photo.id], !isTicked, true) } }
                Button(photo.duration == nil ? "Open full screen" : "Play full screen", systemImage: "arrow.up.left.and.arrow.down.right") { open(photo.duration != nil) }
            } preview: {
                Group { if isVault { VaultPhoto(id: photo.id, isShowing: true, playsAtOnce: true) } else { BigPhoto(id: photo.id, playsAtOnce: true) } }.frame(width: 340, height: 440)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel((photo.duration.map { "Video, \(VideoLength.text($0))" } ?? "Photo") + (photo.copies > 1 ? ", \(photo.copies) copies" : ""))
            .accessibilityAddTraits(isTicked ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { if isSelecting { ticks.set([photo.id], !ticks.has(photo.id), true) } else { open(false) } }
            .accessibilityAction(named: photo.duration == nil ? "Open full screen" : "Play") { open(photo.duration != nil) }
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption2.bold()).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.55), in: Capsule())
    }
}

/// Whether a list shows everything, or only its photos or videos.
enum Showing: String, CaseIterable {
    case all = "Photos and videos", photos = "Photos only", videos = "Videos only"

    func has(_ duration: Double?) -> Bool { self == .all || (duration != nil) == (self == .videos) }
}

/// The three dots over every list: zoom, order, what to show, and anything extra for that list.
struct GridMenu<Extra: View>: View {
    var byDate = true
    var showing: Binding<Showing>?
    /// Something's being left out, so the icon changes to say so.
    var isFiltered = false
    @ViewBuilder let extra: Extra
    @AppStorage(GridStyle.perRow) private var perRow = 3
    @AppStorage(GridStyle.oldestFirst) private var oldestFirst = false

    var body: some View {
        let leavesOut = isFiltered || (showing?.wrappedValue ?? .all) != .all
        Menu {
            ControlGroup {
                zoom("Zoom out", "minus.magnifyingglass", by: 1)
                zoom("Zoom in", "plus.magnifyingglass", by: -1)
            }
            if byDate {
                Picker("Order", selection: $oldestFirst) {
                    Text("Newest first").tag(false)
                    Text("Oldest first").tag(true)
                }
            }
            if let showing {
                Picker("Show", selection: showing.animation(.snappy)) {
                    ForEach(Showing.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            extra
        } label: { Label("Options", systemImage: leavesOut ? "line.3.horizontal.decrease.circle.fill" : "ellipsis") }
            .menuOrder(.fixed)
    }

    /// Stays open, so you can tap it a few times.
    private func zoom(_ name: String, _ icon: String, by step: Int) -> some View {
        let next = (GridStyle.choices.firstIndex(of: perRow) ?? 1) + step
        return Button(name, systemImage: icon) { perRow = GridStyle.choices[next] }
            .disabled(!GridStyle.choices.indices.contains(next))
            .menuActionDismissBehavior(.disabled)
    }
}

extension GridMenu where Extra == EmptyView {
    init(byDate: Bool = true, showing: Binding<Showing>? = nil) { self.init(byDate: byDate, showing: showing) { EmptyView() } }
}

/// For a list with nothing left in it to show.
struct NothingHere: View {
    @Binding var showing: Showing
    var icon = "photo"

    var body: some View {
        if showing == .all { ContentUnavailableView("Nothing here", systemImage: icon) } else {
            ContentUnavailableView {
                Label(showing == .videos ? "No videos here" : "No photos here", systemImage: showing == .videos ? "video" : "photo")
            } actions: { Button("Show everything") { withAnimation { showing = .all } }.font(.headline) }
        }
    }
}
