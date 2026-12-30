import SwiftUI
import Photos

enum Tabs: String, CaseIterable {
    case home, find, sort, files, vault
    var name: String { rawValue.capitalized }
}

@main
struct OutOfSightApp: App {
    @State private var model = AppModel()
    @State private var library = Library()
    @State private var cleaner = Cleaner()
    @State private var files = FileCleaner()
    @State private var tab = Tabs.home
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Theme.styleTitles()
        #if DEBUG
        // Lets a test open a tab directly, with the launch argument `-tab find`.
        if let start = UserDefaults.standard.string(forKey: "tab").flatMap(Tabs.init) { _tab = State(initialValue: start) }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            TabView(selection: $tab) {
                HomeView(tab: $tab).toolbar(.hidden, for: .tabBar).tag(Tabs.home)
                FindView().toolbar(.hidden, for: .tabBar).tag(Tabs.find)
                SortView().toolbar(.hidden, for: .tabBar).tag(Tabs.sort)
                FilesView().toolbar(.hidden, for: .tabBar).tag(Tabs.files)
                VaultView().toolbar(.hidden, for: .tabBar).tag(Tabs.vault)
            }
            .onChange(of: model.timesHidden) { Task { await library.load() } } // so Sort stops showing them
            .tint(Theme.accent)
            .environment(\.tab, $tab)
            .environment(model)
            .environment(library)
            .environment(cleaner)
            .environment(files)
            .onChange(of: scenePhase) {
                if scenePhase == .background { model.leftApp() }
                if scenePhase == .active {
                    model.returned()
                    Task { await cleaner.load() }
                    Task { await files.load() }
                }
            }
            .alert("Something went wrong", isPresented: Binding(
                get: { model.errorMessage != nil && !model.isViewing }, set: { if !$0, !model.isViewing { model.errorMessage = nil } })
            ) { Button("OK") {} } message: { Text(model.errorMessage ?? "") }
            .alert("Something went wrong", isPresented: Binding(
                get: { (cleaner.problem ?? files.problem) != nil && !model.isViewing }, set: { if !$0, !model.isViewing { cleaner.problem = nil; files.problem = nil } })
            ) { Button("OK") {} } message: { Text(cleaner.problem ?? files.problem ?? "") }
        }
    }
}

// MARK: - Review

@MainActor
enum ReviewList: CaseIterable, Identifiable {
    case likely, check, others, noFace
    nonisolated var id: Self { self }

    var title: String {
        switch self {
        case .likely: "Likely them"
        case .check: "Not sure"
        case .others: "Everyone else"
        case .noFace: "No face found"
        }
    }

    var hint: String {
        switch self {
        case .likely: "Untick any that aren't them, or that you want to leave alone."
        case .check: "Tick any that are them, including from behind. Slide across to tick several."
        case .others: "Lasso thinks these are other people. Tick any with them in, and it can look for more like those."
        case .noFace: "Lasso couldn't see a face in these. Tick any with them in, and it can look for more like those."
        }
    }

    func items(in model: AppModel) -> [Scored] {
        switch self {
        case .likely: model.likely
        case .check: model.toCheck
        case .others: model.others
        case .noFace: model.noFace
        }
    }
}

struct ReviewView: View {
    let list: ReviewList
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(Cleaner.self) private var cleaner
    @State private var filter = Library.Filter()
    @State private var showing = Showing.all

    var body: some View {
        let all = list.items(in: model)
        let items = all.filter { showing.has($0.duration) && library.matches($0.assetID, filter) }
        let byID = Dictionary(items.map { ($0.assetID, $0) }, uniquingKeysWith: { a, _ in a })
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Group {
                    if items.isEmpty { Text(list.hint).font(.subheadline).foregroundStyle(Theme.quiet) } else {
                        TickHeader(hint: list.hint, ids: items.map(\.assetID), ticks: model.ticks)
                    }
                    if model.learned != nil { LearnedCard() }
                }
                .padding(.horizontal, 10)
                PhotoGrid(photos: items.map { GridPhoto(id: $0.assetID, date: $0.date, duration: $0.duration, copies: model.copies(of: $0.assetID).count) },
                          ticks: model.ticks, still: { id in byID[id].flatMap(model.still) })
                if items.isEmpty {
                    if model.isSorting { ProgressView("Sorting your photos").frame(maxWidth: .infinity).padding(40) } else { NothingHere(showing: $showing, icon: "face.dashed") }
                }
            }
            .padding(.horizontal, 6).padding(.vertical)
        }
        .groundStyle()
        .navigationTitle(list.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            GridMenu(showing: $showing, isFiltered: filter.isOn) { FilterChoices(filter: $filter, ids: all.map(\.assetID)) }
        }
        .task { if library.items.isEmpty { await library.load() } }
        .safeAreaInset(edge: .bottom) { ReviewBar(list: list, items: items) }
    }
}

/// What to do with the ticked ones. On its own, so ticking a photo doesn't redraw the whole grid.
private struct ReviewBar: View {
    let list: ReviewList
    let items: [Scored]
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(Cleaner.self) private var cleaner

    var body: some View {
        let ticked = model.ticked(in: [items])
        let unticked = list == .likely ? model.newlyUnticked.count : 0, new = model.newlyTicked.count
        if !ticked.isEmpty || unticked > 0 || new > 0 {
            VStack(spacing: 10) {
                if model.isSorting {
                    HStack(spacing: 10) { ProgressView(); Text("Sorting your photos") }.font(.subheadline.bold()).foregroundStyle(Theme.quiet)
                } else {
                    if new > 0 {
                        Button { model.learnFromTicked() } label: {
                            Label(new == 1 ? "Find more like the one I ticked" : "Find more like the \(new.formatted()) I ticked", systemImage: "sparkle.magnifyingglass")
                        }
                        .buttonStyle(BigButton(kind: .soft))
                    }
                    if unticked > 0 {
                        Button { model.learnFromUnticked() } label: {
                            Label(unticked == 1 ? "The one I unticked isn't them" : "The \(unticked.formatted()) I unticked aren't them", systemImage: "person.fill.xmark")
                        }
                        .buttonStyle(BigButton(kind: .soft))
                    }
                }
                if !ticked.isEmpty {
                    ActionBar(ticked: ticked, asksFirst: true, copies: ticked.count - items.count { model.selected.contains($0.assetID) }, delete: {
                        model.forget(deleted: await cleaner.delete($0))
                        await library.load()
                    }) { model.hide($0, into: $1) }
                }
            }
            .barStyle()
        }
    }
}

/// The play symbol and length in the corner of a video.
struct VideoLength: View {
    let seconds: Double

    var body: some View {
        Label(Self.text(seconds), systemImage: "play.fill")
            .font(.caption.bold()).foregroundStyle(.white)
            .shadow(color: .black, radius: 2).padding(8)
    }

    static func text(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded()).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

// MARK: - Thumbnails

struct AssetThumbnail: View {
    let assetID: String
    /// For videos, the frame that matched best, so you can see why it's here.
    var still: Data?
    var side: CGFloat = 300
    /// Shows Lasso's own copy, since the original may be locked.
    var isVault = false
    @State private var image: UIImage?
    @State private var loaded: Source?

    private struct Source: Hashable { let id: String, still: Data?, side: CGFloat }

    var body: some View {
        let source = Source(id: assetID, still: still, side: side)
        Color.gray.opacity(0.2)
            .overlay { if let image = image ?? (still == nil ? Thumbs.cached(assetID, side: side) ?? Thumbs.rough(assetID) : nil) { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            // This runs again each time it scrolls back into view, so it keeps what it already has.
            .task(id: source) {
                guard loaded != source else { return }
                if loaded?.id != assetID { image = nil }
                if let still {
                    image = await UIImage(data: still)?.byPreparingForDisplay()
                } else if let kept = Thumbs.cached(assetID, side: side) {
                    image = kept
                } else if isVault, let copy = await VaultCopies.image(assetID, side: side * 1.35) {
                    Thumbs.keep(copy, assetID, side: side)
                    image = copy
                } else {
                    for await new in Thumbs.load(assetID, side: side) { image = new }
                }
                if !Task.isCancelled, image != nil { loaded = source }
            }
    }

    static func load(_ id: String, side: CGFloat) async -> UIImage? {
        var last: UIImage?
        for await image in Thumbs.load(id, side: side) { last = image }
        return last
    }
}
