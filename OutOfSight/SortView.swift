import SwiftUI

struct SortView: View {
    enum Mode: String, CaseIterable { case places = "Places", dates = "Dates" }
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode = Mode.places
    @State private var opened: Opened?

    var body: some View {
        NavigationStack {
            ScrollViewReader { page in
            ScrollView {
                TitleHeader(title: "Sort", detail: mode == .places ? "Everywhere you've taken photos" : "Your photos, day by day")
                VStack(alignment: .leading, spacing: 16) {
                    Pills(options: Mode.allCases.map { ($0, $0.rawValue) }, selection: $mode)
                    if library.noAccess {
                        NoAccess()
                    } else if library.items.isEmpty {
                        if library.isLoading { ProgressView().frame(maxWidth: .infinity).padding(40) } else { ContentUnavailableView("No photos", systemImage: "photo") }
                    } else if mode == .places { places(page) } else { CalendarPage { opened = Opened(title: $0, items: $1) } }
                }
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.immediately)
            .headerPage()
            }
            .groundStyle()
            .toolbar(.hidden, for: .navigationBar)
            .ropeTabs()
            .navigationTitle("Sort")
            .navigationDestination(item: $opened) { GroupView(title: $0.title, album: $0.title, items: $0.items) }
            .task { await library.load() }
            .onChange(of: scenePhase) { if scenePhase == .active { Task { await library.load() } } }
        }
    }

    @ViewBuilder private func places(_ page: ScrollViewProxy) -> some View {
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
            if !library.places.isEmpty { PlacesPage(jump: { page.scrollTo($0, anchor: .top) }) { opened = Opened(title: $0, items: $1) } }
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

/// Everything from one place, month or day, as a plain photo library. Tap to open one, or Select to tick several.
private struct GroupView: View {
    let title: String
    let album: String
    let items: [Library.Item]
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(Cleaner.self) private var cleaner
    @State private var isSelecting = false
    @State private var picks = Picks()
    @State private var gone: Set<String> = []
    @State private var filter = Library.Filter()
    @State private var showing = Showing.all
    @State private var swiping: SwipeSet?

    var body: some View {
        // Ones on their way to the vault go straight away, and come back if you tell iOS no.
        let left = items.filter { !gone.contains($0.id) && !model.hidingIDs.contains($0.id) && !model.vaultIDs.contains($0.id) }
        let shown = left.filter { showing.has($0.duration) }.map(\.id).filter { library.matches($0, filter) }
        ScrollView {
            if shown.isEmpty { NothingHere(showing: $showing) }
            PhotoGrid(photos: cleaner.grid(shown), ticks: picks.ticks, isSelecting: isSelecting, actions: .library(album: album, delete: delete, hide: { hide($0, in: $1) }))
            .padding(.horizontal, 3)
        }
        .groundStyle()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isSelecting {
                ToolbarItem(placement: .topBarTrailing) {
                    AllButton(ids: shown, picks: picks)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                GridMenu(showing: $showing, isFiltered: filter.isOn) {
                    FilterChoices(filter: $filter, ids: left.map(\.id))
                    if !isSelecting, !shown.isEmpty { Button("Swipe to keep or delete", systemImage: "rectangle.stack") { swiping = SwipeSet(ids: shown) } }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "Done" : "Select") { isSelecting.toggle(); picks.ids = [] }.disabled(shown.isEmpty && !isSelecting)
            }
        }
        .fullScreenCover(item: $swiping, onDismiss: dropDeleted) { SwipeView(ids: $0.ids) }
        .safeAreaInset(edge: .bottom) {
            if isSelecting { GroupBar(shown: shown, picks: picks, album: album, delete: { _ = await delete($0) }) { hide($0, in: $1) } }
        }
    }

    private func delete(_ ids: [String]) async -> Set<String> {
        let deleted = await cleaner.delete(ids)
        model.forget(deleted: deleted)
        await drop(deleted)
        return deleted
    }

    private func hide(_ ids: [String], in vault: Vault.ID) {
        picks.ids.subtract(ids)
        model.hide(ids, into: vault)
    }

    private func drop(_ ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        gone.formUnion(ids); picks.ids.subtract(ids)
        await library.load()
    }

    private func dropDeleted() {
        guard !cleaner.items.isEmpty else { return }
        let left = Set(cleaner.items.map(\.id))
        Task { await drop(Set(items.map(\.id)).subtracting(left)) }
    }
}

struct AllButton: View {
    let ids: [String]
    let picks: Picks

    var body: some View {
        let none = picks.ids.isDisjoint(with: ids)
        Button(none ? "All" : "None") { picks.ids = none ? Set(ids) : [] }.accessibilityLabel(none ? "Tick all" : "Untick all")
    }
}

/// On its own, so ticking a photo doesn't redraw the whole grid.
private struct GroupBar: View {
    let shown: [String]
    let picks: Picks
    let album: String
    let delete: ([String]) async -> Void
    let hide: ([String], Vault.ID) -> Void

    var body: some View {
        let chosen = shown.filter(picks.ids.contains)
        if !chosen.isEmpty { ActionBar(ticked: chosen, album: album, delete: delete, hide: hide).barStyle() }
    }
}

/// Narrows photos down to one place or month, from inside the menu.
struct FilterChoices: View {
    @Binding var filter: Library.Filter
    let ids: [String]
    @Environment(Library.self) private var library

    var body: some View {
        let choices = library.choices(for: ids)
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
        if filter.isOn { Button("Any place or month", systemImage: "xmark") { filter = .init() } }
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
    /// True where Lasso may have ticked some by itself.
    var asksFirst = false
    var showsCopying = true
    /// How many of these are extra copies, which the grid shows as one.
    var copies = 0
    // Both get exactly the photos you were shown the count for, even if the ticks change meanwhile.
    var delete: (([String]) async -> Void)?
    let hide: ([String], Vault.ID) -> Void
    @Environment(AppModel.self) private var model
    @State private var hiding: Ticked?
    @State private var choosing: Ticked?
    @State private var looking: Looking?
    @State private var next: (() -> Void)?
    @State private var message: String?

    private struct Looking: Identifiable {
        let id = UUID()
        let action: LookFirst.Action
        let ids: [String]
    }

    struct Ticked: Identifiable {
        let id = UUID()
        let ids: [String]
    }

    var body: some View {
        VStack(spacing: 10) {
            if let message { Label(message, systemImage: "checkmark.circle.fill").font(.subheadline.bold()).foregroundStyle(Theme.accent) }
            if showsCopying, let copying = model.copying { CopyProgress(copying: copying, isShort: true) }
            Text("\(ticked.count.formatted()) ticked" + (copies > 0 ? ", including \(copies.formatted()) \(copies == 1 ? "copy" : "copies")" : "")).font(.system(.subheadline, weight: .heavy)).foregroundStyle(Theme.quiet)
            HStack(spacing: 8) {
                Button { choosing = Ticked(ids: ticked) } label: { Label("Album", systemImage: "plus") }
                    .buttonStyle(BigButton()).accessibilityLabel("Add \(ticked.count) to an album")
                Button { start(.hide) } label: { Label("Hide", systemImage: "eye.slash.fill") }
                    .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Hide \(ticked.count)")
                if delete != nil {
                    Button { start(.delete) } label: { Label("Delete", systemImage: "trash.fill") }
                        .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Delete \(ticked.count)")
                }
            }
            .disabled(ticked.isEmpty)
        }
        .onChange(of: ticked) { message = nil }
        .sheet(item: $choosing) { AlbumPicker(ids: $0.ids, name: album) { message = $0 } }
        .sheet(item: $hiding) { ticked in VaultPicker(title: "Hide \(ticked.ids.count.of("item")) in", note: VaultPicker.hideNote) { hide(ticked.ids, $0) } }
        .sheet(item: $looking, onDismiss: { next?(); next = nil }) { looking in
            LookFirst(action: looking.action, groups: model.bySureness(looking.ids), byLasso: model.tickedByLasso(looking.ids)) { ids in
                next = { go(looking.action, ids) }
            }
        }
    }

    private func start(_ action: LookFirst.Action) {
        if asksFirst, model.tickedByLasso(ticked) > 0 { looking = Looking(action: action, ids: ticked) } else { go(action, ticked) }
    }

    private func go(_ action: LookFirst.Action, _ ids: [String]) {
        switch action {
        case .hide: hiding = Ticked(ids: ids)
        case .delete: Task { await delete?(ids) }
        }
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
