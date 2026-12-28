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
                get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })
            ) { Button("OK") {} } message: { Text(model.errorMessage ?? "") }
            .alert("Something went wrong", isPresented: Binding(
                get: { (cleaner.problem ?? files.problem) != nil }, set: { if !$0 { cleaner.problem = nil; files.problem = nil } })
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
        case .check: "Tick any that are them. The most likely ones come first."
        case .others: "Lasso thinks these are other people. Tick any with them in, and it can look for more like those."
        case .noFace: "Lasso couldn't see a face in these. Tick any with them in, and it can look for more like those. Ones with people in come first."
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
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    var body: some View {
        @Bindable var model = model
        let all = list.items(in: model)
        let items = all.filter { library.matches($0.assetID, filter) }
        let ticked = items.map(\.assetID).filter(model.selected.contains)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if list == .likely, !items.isEmpty {
                    TickHeader(hint: list.hint, ids: items.map(\.assetID), ticked: $model.selected)
                } else { Text(list.hint).font(.subheadline).foregroundStyle(Theme.quiet) }
                if model.learned != nil { LearnedCard() }

                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(items) { item in
                        MatchCell(assetID: item.assetID, duration: item.duration, still: model.still(for: item), isSelected: model.selected.contains(item.assetID))
                            .onTapGesture { model.toggle(item.assetID) }
                            .contextMenu {
                                Button(model.selected.contains(item.assetID) ? "Untick" : "Tick", systemImage: "checkmark.circle") { model.toggle(item.assetID) }
                            } preview: { BigPhoto(id: item.assetID).frame(width: 340, height: 440) }
                    }
                }
                if items.isEmpty {
                    ContentUnavailableView("Nothing here", systemImage: "face.dashed")
                }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(list.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { FilterMenu(filter: $filter, ids: all.map(\.assetID)) }
        .task { if library.items.isEmpty { await library.load() } }
        .safeAreaInset(edge: .bottom) {
            let unticked = list == .likely ? model.newlyUnticked.count : 0, new = model.newlyTicked.count
            if !ticked.isEmpty || unticked > 0 || new > 0 {
                VStack(spacing: 10) {
                    if new > 0 {
                        Button { withAnimation { model.learnFromTicked() } } label: {
                            Label(new == 1 ? "Find more like the one I ticked" : "Find more like the \(new.formatted()) I ticked", systemImage: "sparkle.magnifyingglass")
                        }
                        .buttonStyle(BigButton(kind: .soft))
                    }
                    if unticked > 0 {
                        Button { withAnimation { model.learnFromUnticked() } } label: {
                            Label(unticked == 1 ? "The one I unticked isn't them" : "The \(unticked.formatted()) I unticked aren't them", systemImage: "person.fill.xmark")
                        }
                        .buttonStyle(BigButton(kind: .soft))
                    }
                    if !ticked.isEmpty {
                        ActionBar(ticked: ticked, delete: {
                            model.forget(deleted: await cleaner.delete(ticked))
                            await library.load()
                        }) { vault in
                            await model.moveToVault(ticked, into: vault)
                            await library.load() // so Sort stops showing them
                        }
                    }
                }
                .barStyle()
            }
        }
    }
}

struct MatchCell: View {
    let assetID: String
    /// Seconds, for videos only.
    let duration: Double?
    let still: Data?
    let isSelected: Bool

    var body: some View {
        AssetThumbnail(assetID: assetID, still: still)
            .aspectRatio(1, contentMode: .fill)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                if isSelected {
                    // Roped in round the edge, clear of any faces.
                    RoundedRectangle(cornerRadius: 11.5).rope(5).padding(2.5)
                }
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? Theme.onBrand : .white, isSelected ? Theme.brand : .white)
                    .shadow(radius: 2).padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                if let length {
                    Label(length, systemImage: "play.fill")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .shadow(color: .black, radius: 2).padding(8)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(length.map { "Video, \($0)" } ?? "Photo")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var length: String? {
        duration.map { Duration.seconds($0.rounded()).formatted(.time(pattern: $0 >= 3600 ? .hourMinuteSecond : .minuteSecond)) }
    }
}

// MARK: - Thumbnails

struct AssetThumbnail: View {
    let assetID: String
    /// For videos, the frame that matched best, so you can see why it's here.
    var still: Data?
    var side: CGFloat = 300
    @State private var image: UIImage?
    @State private var loaded: Source?

    private struct Source: Hashable { let id: String, still: Data? }

    var body: some View {
        let source = Source(id: assetID, still: still)
        Color.gray.opacity(0.2)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .clipped()
            // This runs again each time it scrolls back into view, so it keeps what it already has.
            .task(id: source) {
                guard loaded != source else { return }
                let new = if let still { UIImage(data: still) } else { await Self.load(assetID, side: side) }
                if let new { image = new; loaded = source } else if !Task.isCancelled { image = nil }
            }
    }

    static func load(_ id: String, side: CGFloat) async -> UIImage? {
        let fetch = PHFetchOptions()
        fetch.includeHiddenAssets = true
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: fetch).firstObject else { return nil }
        return await PhotoLoader.load(asset, side: side, fill: true, useICloud: true)
    }
}
