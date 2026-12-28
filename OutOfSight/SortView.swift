import SwiftUI

struct SortView: View {
    enum Mode: String, CaseIterable { case places = "Places", dates = "Dates" }
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode = Mode.places
    @State private var opened: Opened?

    var body: some View {
        NavigationStack {
            ScrollView {
                TitleHeader(title: "Sort", detail: mode == .places ? "Everywhere you've taken photos" : "Your photos, day by day")
                VStack(alignment: .leading, spacing: 16) {
                    Pills(options: Mode.allCases.map { ($0, $0.rawValue) }, selection: $mode)
                    if library.noAccess {
                        NoAccess()
                    } else if library.items.isEmpty {
                        if library.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) } else { ContentUnavailableView("No photos", systemImage: "photo") }
                    } else if mode == .places { places } else { CalendarPage { opened = Opened(title: $0, items: $1) } }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .headerPage()
            .groundStyle()
            .toolbar(.hidden, for: .navigationBar)
            .ropeTabs()
            .navigationTitle("Sort")
            .navigationDestination(item: $opened) { GroupView(title: $0.title, album: $0.title, items: $0.items) }
            .task { await library.load() }
            .onChange(of: scenePhase) { if scenePhase == .active { Task { await library.load() } } }
        }
    }

    @ViewBuilder private var places: some View {
        if !library.namesPlaces {
            VStack(spacing: 14) {
                Image(systemName: "mappin.and.ellipse").font(.system(size: 44, weight: .bold)).foregroundStyle(Theme.accent).padding(.top, 10)
                Text("See your photos by place").font(Theme.display(.title2))
                Text("To get the names, Lasso asks Apple Maps about rough locations, to within about 1 km. Your photos are never sent.")
                    .font(.subheadline).foregroundStyle(Theme.quiet)
                Button("Show places") { library.turnOnPlaces() }.buttonStyle(BigButton()).padding(.top, 4)
            }
            .multilineTextAlignment(.center).frame(maxWidth: .infinity).cardStyle()
        } else {
            if !library.places.isEmpty { RoadPage { opened = Opened(title: $0, items: $1) }.padding(.horizontal, -16) }
            if library.isNaming { HStack(spacing: 10) { ProgressView(); Text("Finding place names") }.font(.subheadline).foregroundStyle(Theme.quiet) }
            if library.namingFailed { Button("Some places have no name yet. Try again") { library.namePlaces() }.buttonStyle(BigButton(kind: .soft)) }
            if library.places.isEmpty, !library.isNaming, !library.namingFailed { Text("None of your photos have a location saved.").foregroundStyle(Theme.quiet) }
            if library.withoutPlace > 0 {
                Text("\(library.withoutPlace.formatted()) have no location saved, which is normal for screenshots and photos people sent you.")
                    .font(.footnote).foregroundStyle(Theme.quiet)
            }
        }
    }
}

/// The place, month or day that was tapped. Holding the photos themselves keeps the screen on them when
/// the list behind it changes order, which happens after a delete.
private struct Opened: Hashable {
    let id = UUID()
    let title: String
    let items: [Library.Item]
    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Everything from one place, month or day. Nothing is ticked to start with.
private struct GroupView: View {
    let title: String
    let album: String
    let items: [Library.Item]
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(Cleaner.self) private var cleaner
    @State private var ticked: Set<String> = []
    @State private var gone: Set<String> = []
    @State private var filter = Library.Filter()
    @State private var swiping: SwipeSet?
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    var body: some View {
        let left = items.filter { !gone.contains($0.id) }
        let shown = left.map(\.id).filter { library.matches($0, filter) }
        let chosen = shown.filter(ticked.contains)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if shown.isEmpty { ContentUnavailableView("Nothing here", systemImage: "photo") } else {
                    Button { swiping = SwipeSet(ids: shown) } label: { Label("Swipe through \(shown.count.formatted())", systemImage: "rectangle.stack.fill") }
                        .buttonStyle(BigButton(kind: .soft))
                    TickHeader(hint: "Tap to tick. Hold to look closer.", ids: shown, ticked: $ticked)
                }
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(shown, id: \.self) { TickCell(id: $0, ticked: $ticked) }
                }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { FilterMenu(filter: $filter, ids: left.map(\.id)) }
        .fullScreenCover(item: $swiping, onDismiss: dropDeleted) { SwipeView(ids: $0.ids) }
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty {
                ActionBar(ticked: chosen, album: album, delete: {
                    let deleted = await cleaner.delete(chosen)
                    model.forget(deleted: deleted)
                    await drop(deleted)
                }) { await drop(await model.moveToVault(chosen, into: $0)) }
                .barStyle()
            }
        }
    }

    private func drop(_ ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        gone.formUnion(ids); ticked.subtract(ids)
        await library.load()
    }

    private func dropDeleted() {
        guard !cleaner.items.isEmpty else { return }
        let left = Set(cleaner.items.map(\.id))
        Task { await drop(Set(items.map(\.id)).subtracting(left)) }
    }
}

/// Narrows photos down to one place or month.
struct FilterMenu: View {
    @Binding var filter: Library.Filter
    let ids: [String]
    @Environment(Library.self) private var library

    var body: some View {
        let choices = library.choices(for: ids)
        Menu {
            if choices.places.count > 1 {
                Picker("Place", selection: $filter.place) {
                    Text("Any place").tag(String?.none)
                    ForEach(choices.places, id: \.self) { Text($0).tag(Optional($0)) }
                }.pickerStyle(.menu)
            }
            if choices.months.count > 1 {
                Picker("Month", selection: $filter.month) {
                    Text("Any month").tag(Date?.none)
                    ForEach(choices.months, id: \.self) { Text($0.formatted(.dateTime.month(.wide).year())).tag(Optional($0)) }
                }.pickerStyle(.menu)
            }
            if filter.isOn { Button("Clear filter", systemImage: "xmark") { filter = .init() } }
        } label: {
            Label("Filter", systemImage: filter.isOn ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .disabled(choices.places.count < 2 && choices.months.count < 2 && !filter.isOn)
    }
}

extension View {
    /// The buttons that float over the bottom of a grid.
    func barStyle() -> some View {
        padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 32))
            .shadow(color: .black.opacity(0.14), radius: 16, y: 4)
            .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

/// What to do with the ticked photos: put them in an album, hide them, or delete them.
struct ActionBar: View {
    let ticked: [String]
    var album = ""
    var delete: (() async -> Void)?
    let hide: (Vault.ID) async -> Void
    @Environment(AppModel.self) private var model
    @State private var hiding: Ticked?
    @State private var choosing: Ticked?
    @State private var message: String?

    struct Ticked: Identifiable {
        let id = UUID()
        let ids: [String]
    }

    var body: some View {
        VStack(spacing: 10) {
            if let message { Label(message, systemImage: "checkmark.circle.fill").font(.subheadline.bold()).foregroundStyle(Theme.accent) }
            if let copying = model.copying { CopyProgress(copying: copying) }
            Text("\(ticked.count.formatted()) ticked").font(.system(.subheadline, weight: .heavy)).foregroundStyle(Theme.quiet)
            HStack(spacing: 8) {
                Button { choosing = Ticked(ids: ticked) } label: { Label("Album", systemImage: "plus") }
                    .buttonStyle(BigButton()).accessibilityLabel("Add \(ticked.count) to an album")
                Button { hiding = Ticked(ids: ticked) } label: { Label("Hide", systemImage: "eye.slash.fill") }
                    .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Hide \(ticked.count)")
                if let delete {
                    Button { Task { await delete() } } label: { Label("Delete", systemImage: "trash.fill") }
                        .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Delete \(ticked.count)")
                }
            }
            .disabled(ticked.isEmpty || model.copying != nil)
        }
        .onChange(of: ticked) { message = nil }
        .sheet(item: $choosing) { AlbumPicker(ids: $0.ids, name: album) { message = $0 } }
        .sheet(item: $hiding) { VaultPicker(title: "Hide \($0.ids.count.of("item")) in", note: VaultPicker.hideNote) { id in Task { await hide(id) } } }
    }
}

struct AlbumPicker: View {
    let ids: [String]
    @State var name: String
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var albums: [Albums.Album] = []
    @State private var isSaving = false
    @State private var problem: String?

    var body: some View {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = albums.first { $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(ids.count == 1 ? "Add 1 to an album" : "Add \(ids.count.formatted()) to an album").font(Theme.display(.title2))
                    Spacer()
                    Button { dismiss() } label: {
                        RoundIcon(name: "xmark")
                    }
                    .accessibilityLabel("Cancel")
                }
                .padding(.top, 24)
                VStack(spacing: 12) {
                    TextField("Name a new album", text: $name)
                        .font(.system(.title3, weight: .semibold))
                        .padding(.horizontal, 16).frame(minHeight: 52)
                        .background(Theme.ground, in: RoundedRectangle(cornerRadius: 16))
                    if let existing {
                        Button("Add to your \(existing.name) album") { add(to: existing) }.buttonStyle(BigButton())
                    } else {
                        Button("Create album") {
                            save { "Added \(try await Albums.create(title, with: ids).formatted()) to \(title)" }
                        }
                        .buttonStyle(BigButton()).disabled(title.isEmpty)
                    }
                }
                .cardStyle(padding: 12)
                if !albums.isEmpty {
                    Text("Your albums").font(Theme.display(.title3)).padding(.top, 6)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(albums) { album in
                            Button { add(to: album) } label: { tile(album) }.buttonStyle(.plain)
                        }
                    }
                }
                Text("Albums show up in the Photos app. Your photos also stay in your library.").font(.footnote).foregroundStyle(Theme.quiet)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .groundStyle()
        .tint(Theme.accent)
        .presentationDragIndicator(.visible)
        .disabled(isSaving)
        .task { albums = await Task.detached { Albums.all() }.value }
        .alert("Couldn't add them", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private func tile(_ album: Albums.Album) -> some View {
        if let cover = album.cover {
            CoverTile(assetID: cover, title: album.name, count: album.count, ratio: 1.25)
        } else {
            Theme.card.aspectRatio(1.25, contentMode: .fit)
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(album.name).font(Theme.display(.title3)).lineLimit(2).minimumScaleFactor(0.8)
                        Text("Empty").font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet)
                    }
                    .padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24))
        }
    }

    private func add(to album: Albums.Album) {
        save {
            let added = try await Albums.add(ids, to: album)
            return added == 0 ? "Already in \(album.name)" : "Added \(added.formatted()) to \(album.name)"
        }
    }

    private func save(_ work: @escaping () async throws -> String) {
        isSaving = true
        Task {
            do {
                done(try await work())
                dismiss()
            } catch { problem = error.localizedDescription }
            isSaving = false
        }
    }
}
