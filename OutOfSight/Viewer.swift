import MapKit
import Photos
import SwiftUI

/// A photo that's been opened, and the ones to swipe through from it.
struct OpenPhoto: Identifiable {
    let id = UUID()
    let photo: String
    /// Starts a video with the sound on.
    var play = false
    let ids: [String]
}

/// What you can do to a photo from full screen.
enum ViewerActions {
    /// Just looking, or ticking.
    case none
    /// Both delete and hide are for the photo on screen. Delete returns the ones that really went.
    case library(album: String, delete: ([String]) async -> Set<String>, hide: ([String], Vault.ID) -> Void)
    case vault
}

/// Photos and videos full screen, used everywhere in the app and laid out like Apple's Photos.
/// Swipe down to close, up for details, sideways for the next. Tap to hide the buttons.
struct Viewer: View {
    let look: OpenPhoto
    let isVault: Bool
    let actions: ViewerActions
    let ticks: Ticks?
    let spot: (String) -> CGRect?
    @State private var state: ViewerState
    @Environment(AppModel.self) private var model
    @Environment(Cleaner.self) private var cleaner
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosing: Target?
    @State private var hiding: Target?
    @State private var isBusy = false
    @State private var message: String?
    @State private var problem: String?

    /// The photo a sheet was opened for.
    private struct Target: Identifiable { let id: String }

    init(look: OpenPhoto, isVault: Bool = false, actions: ViewerActions = .none, ticks: Ticks? = nil, spot: @escaping (String) -> CGRect? = { _ in nil }) {
        self.look = look; self.isVault = isVault; self.actions = actions; self.ticks = ticks; self.spot = spot
        let state = ViewerState(ids: look.ids, current: look.photo)
        state.isMuted = !look.play
        _state = State(initialValue: state)
    }

    var body: some View {
        let shows = state.showsBars && state.isSettled
        ViewerPages(state: state, isVault: isVault, spot: spot, closed: gone)
            .ignoresSafeArea()
            .overlay(alignment: .top) { top.opacity(shows ? 1 : 0).allowsHitTesting(shows).accessibilityHidden(!shows) }
            .overlay(alignment: .bottom) { bottom.opacity(shows ? 1 : 0).allowsHitTesting(shows).accessibilityHidden(!shows) }
            // Keeps vault photos out of the app switcher, and shuts with the vault.
            .overlay { if isVault, scenePhase != .active { Theme.deep.ignoresSafeArea() } }
            .onChange(of: scenePhase) { if isVault, scenePhase == .background { gone() } }
            .statusBarHidden(!state.showsBars)
            .presentationBackground(.clear)
            .tint(.primary)
            .onAppear { model.isViewing = true }
            .onDisappear { model.isViewing = false; ViewerPage.useSound(false) }
            .onChange(of: state.current) { message = nil }
            .sheet(isPresented: $state.showsInfo) { PhotoDetails(id: state.current, isVault: isVault) }
            .sheet(item: $choosing) { target in
                if case .library(let album, _, _) = actions { AlbumPicker(ids: [target.id], name: album) { message = $0 } }
            }
            .sheet(item: $hiding) { target in
                if isVault {
                    VaultPicker(title: "Move this to", note: nil, leaveOut: item(target.id).map { $0.vault ?? Vault.main.id }) { vault in
                        if let item = item(target.id) { model.move([item], to: vault); remove(target.id) }
                    }
                } else {
                    VaultPicker(title: "Hide this in", note: VaultPicker.hideNote) { vault in
                        if case .library(_, _, let hide) = actions { hide([target.id], vault); remove(target.id) }
                    }
                }
            }
            .alert("That didn't work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) { Button("OK") {} } message: { Text(problem ?? "") }
            .onChange(of: trouble) { if trouble != nil { problem = trouble; model.showUnlockHelp = false; model.errorMessage = nil; cleaner.problem = nil } }
    }

    private var trouble: String? {
        model.errorMessage ?? cleaner.problem ?? (model.showUnlockHelp
            ? "Apple is keeping this one locked. Turn off Use Face ID in Settings › Apps › Photos › Albums and try again, or use the Hidden album in the Photos app." : nil)
    }

    /// The photo has already flown back to the grid, so there's nothing left to animate.
    private func gone() {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { dismiss() }
    }

    private func item(_ id: String) -> VaultItem? { model.vault.first { $0.assetID == id } }

    private func date(_ id: String) -> Date? { isVault ? item(id)?.taken : cleaner.byID[id]?.date }

    // MARK: Around the photo

    private var top: some View {
        HStack {
            Button { state.controller?.close() } label: { Image(systemName: "chevron.left").font(.title3.weight(.semibold)).frame(width: 44, height: 44).contentShape(Circle()) }
                .glass(Circle()).accessibilityLabel("Close")
            Spacer(minLength: 8)
            VStack(spacing: 0) {
                let place = (state.ids.firstIndex(of: state.current) ?? 0) + 1, count = "\(place.formatted()) of \(state.ids.count.formatted())"
                if let date = date(state.current) {
                    Text(Self.day(date)).font(.subheadline.weight(.semibold))
                    Text("\(date.formatted(date: .omitted, time: .shortened))  ·  \(count)").font(.caption).foregroundStyle(.secondary)
                } else { Text(count).font(.subheadline.weight(.semibold)) }
            }
            .lineLimit(1).monospacedDigit().padding(.horizontal, 18).frame(minHeight: 44).glass(Capsule())
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Group {
                if let ticks, !isTicking {
                    let isTicked = ticks.has(state.current)
                    Button { ticks.set([state.current], !isTicked, true) } label: {
                        Image(systemName: isTicked ? "checkmark.circle.fill" : "circle").font(.title2)
                            .foregroundStyle(isTicked ? Theme.onBrand : Color.primary, isTicked ? Theme.brand : Color.primary).frame(width: 44, height: 44).contentShape(Circle())
                    }
                    .glass(Circle()).accessibilityLabel(isTicked ? "Selected" : "Select").sensoryFeedback(.selection, trigger: isTicked)
                } else { Color.clear }
            }
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16).padding(.top, 4)
    }

    /// Today, Yesterday, the weekday for this week, then the date.
    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day ?? 0
        if (0..<7).contains(days) { return date.formatted(.dateTime.weekday(.wide)) }
        return date.formatted(.dateTime.day().month(.wide).year())
    }

    /// Choosing photos in a list, where ticking is the main thing to do.
    private var isTicking: Bool { if case .none = actions { ticks != nil } else { false } }

    private var bottom: some View {
        VStack(spacing: 10) {
            if let message {
                Label(message, systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).padding(.horizontal, 16).frame(minHeight: 40).glass(Capsule())
            }
            if state.isVideo { VideoBar(state: state) }
            if state.ids.count > 1 {
                ViewerStrip(ids: state.ids, current: state.current, isVault: isVault) { id, forward in state.controller?.show(id, forward: forward) }
                    .frame(height: 48).accessibilityHidden(true)
            }
            buttons.disabled(isBusy)
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private var buttons: some View {
        switch actions {
        case .none:
            HStack(spacing: 10) {
                if let ticks {
                    let isTicked = ticks.has(state.current)
                    Button { ticks.set([state.current], !isTicked, true) } label: {
                        Label(isTicked ? "Ticked" : "Tick", systemImage: isTicked ? "checkmark.circle.fill" : "circle").font(.headline)
                            .foregroundStyle(isTicked ? Theme.onBrand : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .background { if isTicked { Capsule().fill(Theme.brand) } }
                            .contentShape(Capsule())
                    }
                    .glass(Capsule()).sensoryFeedback(.selection, trigger: isTicked)
                }
                Button { state.showsInfo = true } label: { Image(systemName: "info.circle").font(.title3).frame(width: 50, height: 50).contentShape(Circle()) }
                    .glass(Circle()).accessibilityLabel("Details")
            }
            .buttonStyle(.plain).padding(.horizontal, 16)
        case .library(_, let delete, _):
            row {
                button("Album", "rectangle.stack.badge.plus") { choosing = Target(id: state.current) }
                button("Hide", "eye.slash") { hiding = Target(id: state.current) }
                button("Details", "info.circle") { state.showsInfo = true }
                button("Delete", "trash") { act { await delete([$0]).contains($0) } }
            }
        case .vault:
            row {
                button("Unhide", "eye") { act { id in await model.restore(item(id).map { [$0] } ?? []).contains(id) } }
                if model.vaults.count > 1 { button("Move", "folder") { hiding = Target(id: state.current) } }
                button("Details", "info.circle") { state.showsInfo = true }
                button("Delete", "trash") { act { id in await model.delete(item(id).map { [$0] } ?? []); return !model.vaultIDs.contains(id) } }
            }
        }
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 0, content: content).buttonStyle(.plain).padding(.horizontal, 8).glass(Capsule()).padding(.horizontal, 16)
    }

    private func button(_ name: String, _ icon: String, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            VStack(spacing: 3) { Image(systemName: icon).font(.title3).frame(height: 24); Text(name).font(.caption2.weight(.medium)) }
                .frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
        }
    }

    /// Does it to the photo on screen, then moves on to the next one.
    private func act(_ work: @escaping (String) async -> Bool) {
        let id = state.current
        guard !isBusy else { return }
        isBusy = true
        Task {
            if await work(id) { remove(id) }
            isBusy = false
        }
    }

    private func remove(_ id: String) { if !state.remove(id) { gone() } }
}

extension View {
    /// Opens photos full screen, over whatever's underneath.
    func viewer(_ look: Binding<OpenPhoto?>, isVault: Bool = false, actions: ViewerActions = .none, ticks: Ticks? = nil, spot: @escaping (String) -> CGRect? = { _ in nil }) -> some View {
        fullScreenCover(item: look) { Viewer(look: $0, isVault: isVault, actions: actions, ticks: ticks, spot: spot) }
    }

    /// Apple's see-through glass, or a blur before iOS 26.
    @ViewBuilder func glass(_ shape: some Shape) -> some View {
        if #available(iOS 26, *) { glassEffect(.regular.interactive(), in: shape) } else { background(.regularMaterial, in: shape) }
    }
}

extension Binding where Value == OpenPhoto? {
    /// The viewer does its own opening animation, so the usual slide up is turned off.
    @MainActor func open(_ look: OpenPhoto) {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { wrappedValue = look }
    }
}

/// Play, sound, and a line to drag along.
private struct VideoBar: View {
    let state: ViewerState
    @State private var isDragging = false

    var body: some View {
        HStack(spacing: 6) {
            Button { state.isPlaying ? state.controller?.pause() : state.controller?.play() } label: {
                Image(systemName: state.isPlaying ? "pause.fill" : "play.fill").font(.title3).contentTransition(.symbolEffect(.replace)).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(state.isPlaying ? "Pause" : "Play")
            Text(Self.clock(state.time)).frame(minWidth: 34, alignment: .trailing)
            GeometryReader { space in
                let done = state.length > 0 ? min(1, state.time / state.length) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.2))
                    Capsule().fill(.primary).frame(width: space.size.width * done)
                }
                .frame(height: isDragging ? 10 : 5).frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged {
                    isDragging = true
                    state.controller?.scrub(to: min(1, max(0, $0.location.x / space.size.width)) * state.length)
                }.onEnded { _ in isDragging = false; state.controller?.endScrub() })
                .animation(.snappy(duration: 0.2), value: isDragging)
            }
            .frame(height: 44)
            .accessibilityElement().accessibilityLabel("Position").accessibilityValue(Self.clock(state.time))
            .accessibilityAdjustableAction { way in
                state.controller?.scrub(to: min(state.length, max(0, state.time + (way == .increment ? 5 : -5))))
                state.controller?.endScrub()
            }
            Text("-" + Self.clock(max(0, state.length - state.time))).frame(minWidth: 40, alignment: .leading)
            Button { state.controller?.setMuted(!state.isMuted) } label: {
                Image(systemName: state.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(state.isMuted ? "Turn sound on" : "Turn sound off")
        }
        .buttonStyle(.plain).font(.caption.weight(.medium)).monospacedDigit()
        .padding(.horizontal, 6).glass(Capsule()).padding(.horizontal, 16)
    }

    private static func clock(_ seconds: Double) -> String {
        let all = Int(seconds.rounded(.down))
        return all >= 3600 ? String(format: "%d:%02d:%02d", all / 3600, all / 60 % 60, all % 60) : String(format: "%d:%02d", all / 60, all % 60)
    }
}

/// The row of tiny photos along the bottom. Drag it to move through them quickly.
private struct ViewerStrip: UIViewRepresentable {
    let ids: [String]
    let current: String
    let isVault: Bool
    let show: (_ id: String, _ forward: Bool) -> Void

    static let width: CGFloat = 32, gap: CGFloat = 3

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UICollectionView {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: Self.width, height: 44)
        layout.minimumLineSpacing = Self.gap
        let strip = Strip(frame: .zero, collectionViewLayout: layout)
        strip.backgroundColor = .clear
        strip.showsHorizontalScrollIndicator = false
        strip.decelerationRate = .fast
        strip.register(Cell.self, forCellWithReuseIdentifier: "photo")
        strip.dataSource = context.coordinator; strip.delegate = context.coordinator
        strip.sized = { [weak coordinator = context.coordinator, weak strip] in if let strip { coordinator?.centre(strip, animated: false) } }
        return strip
    }

    func updateUIView(_ strip: UICollectionView, context: Context) {
        let old = context.coordinator.parent
        context.coordinator.parent = self
        if old.ids != ids { context.coordinator.count(); strip.reloadData(); strip.layoutIfNeeded() }
        if old.current != current || old.ids != ids {
            context.coordinator.mark(strip)
            if !strip.isTracking, !strip.isDecelerating { context.coordinator.centre(strip, animated: true) }
        }
    }

    /// Room at both ends, so the first and last can sit in the middle.
    private final class Strip: UICollectionView {
        var sized: (() -> Void)?
        private var last: CGFloat = 0
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width != last else { return }
            last = bounds.width
            let side = (bounds.width - ViewerStrip.width) / 2
            contentInset = UIEdgeInsets(top: 0, left: side, bottom: 0, right: side)
            sized?()
        }
    }

    private final class Cell: UICollectionViewCell {
        let picture = UIImageView()
        var loading: Task<Void, Never>?
        override init(frame: CGRect) {
            super.init(frame: frame)
            picture.frame = contentView.bounds
            picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            picture.contentMode = .scaleAspectFill
            picture.clipsToBounds = true
            picture.layer.cornerRadius = 5
            picture.backgroundColor = .secondarySystemFill
            contentView.addSubview(picture)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func prepareForReuse() { super.prepareForReuse(); loading?.cancel(); picture.image = nil; mark(false) }

        func mark(_ isCurrent: Bool) {
            contentView.transform = isCurrent ? .identity : CGAffineTransform(scaleX: 0.86, y: 0.86)
            contentView.alpha = isCurrent ? 1 : 0.65
        }

        func load(_ id: String, isVault: Bool) {
            if let kept = Thumbs.cached(id, side: 200) ?? ViewerPage.small(id) { picture.image = kept; return }
            loading = Task { [weak self] in
                if isVault, let copy = await VaultCopies.image(id, side: 270) {
                    Thumbs.keep(copy, id, side: 200)
                    if !Task.isCancelled { self?.picture.image = copy }
                    return
                }
                for await image in Thumbs.load(id, side: 200) { if Task.isCancelled { return }; self?.picture.image = image }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
        fileprivate var parent: ViewerStrip
        private var place: [String: Int] = [:]
        private let buzz = UISelectionFeedbackGenerator()

        fileprivate init(_ parent: ViewerStrip) { self.parent = parent; super.init(); count() }

        func count() { place = Dictionary(parent.ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a }) }

        func collectionView(_ strip: UICollectionView, numberOfItemsInSection section: Int) -> Int { parent.ids.count }

        func collectionView(_ strip: UICollectionView, cellForItemAt index: IndexPath) -> UICollectionViewCell {
            let cell = strip.dequeueReusableCell(withReuseIdentifier: "photo", for: index) as! Cell
            cell.load(parent.ids[index.item], isVault: parent.isVault)
            cell.mark(parent.ids[index.item] == parent.current)
            return cell
        }

        func mark(_ strip: UICollectionView) {
            for index in strip.indexPathsForVisibleItems where index.item < parent.ids.count {
                let cell = strip.cellForItem(at: index) as? Cell, isCurrent = parent.ids[index.item] == parent.current
                UIView.animate(withDuration: 0.15) { cell?.mark(isCurrent) }
            }
        }

        private func x(_ place: Int, _ strip: UIScrollView) -> CGFloat { CGFloat(place) * (ViewerStrip.width + ViewerStrip.gap) - strip.contentInset.left }

        func centre(_ strip: UICollectionView, animated: Bool) {
            guard let now = place[parent.current], strip.bounds.width > 0 else { return }
            strip.setContentOffset(CGPoint(x: x(now, strip), y: 0), animated: animated)
        }

        func collectionView(_ strip: UICollectionView, didSelectItemAt index: IndexPath) { go(index.item) }

        private func go(_ new: Int) {
            guard parent.ids.indices.contains(new), let old = place[parent.current], new != old else { return }
            parent.show(parent.ids[new], new > old)
        }

        func scrollViewDidScroll(_ strip: UIScrollView) {
            guard strip.isTracking || strip.isDecelerating else { return }
            let new = Int(((strip.contentOffset.x + strip.contentInset.left) / (ViewerStrip.width + ViewerStrip.gap)).rounded())
            guard new != place[parent.current], parent.ids.indices.contains(new) else { return }
            buzz.selectionChanged()
            go(new)
        }

        /// Always stops with a photo in the middle.
        func scrollViewWillEndDragging(_ strip: UIScrollView, withVelocity speed: CGPoint, targetContentOffset target: UnsafeMutablePointer<CGPoint>) {
            let step = ViewerStrip.width + ViewerStrip.gap
            let stop = min(parent.ids.count - 1, max(0, Int(((target.pointee.x + strip.contentInset.left) / step).rounded())))
            target.pointee.x = x(stop, strip)
        }
    }
}

/// When and where it was taken, and how big it is.
private struct PhotoDetails: View {
    let id: String
    let isVault: Bool
    @Environment(AppModel.self) private var model
    @Environment(Cleaner.self) private var cleaner
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var asset: PHAsset?

    var body: some View {
        let item = isVault ? model.vault.first { $0.assetID == id } : nil
        let taken = item?.taken ?? asset?.creationDate ?? cleaner.byID[id]?.date, length = item?.duration ?? asset.flatMap { $0.mediaType == .video ? $0.duration : nil }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let taken {
                            Text(taken.formatted(.dateTime.weekday(.wide).day().month(.wide).year())).font(.title3.bold())
                            Text(taken.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
                        } else { Text("No date").font(.title3.bold()) }
                    }
                    Spacer()
                    Button { dismiss() } label: { RoundIcon(name: "xmark") }.accessibilityLabel("Close")
                }
                VStack(alignment: .leading, spacing: 12) {
                    line(length == nil ? "Photo" : "Video", length.map(VideoLength.text) ?? "", length == nil ? "photo" : "video")
                    if let asset, asset.pixelWidth > 0 { line("Dimensions", "\(asset.pixelWidth) × \(asset.pixelHeight)", "aspectratio") }
                    if let bytes = cleaner.byID[id]?.bytes { line("Size", bytes.asSize, "internaldrive") }
                    if let vault = item.flatMap({ item in model.vaults.first { $0.id == (item.vault ?? Vault.main.id) } }) { line("Hidden in", vault.name, "lock") }
                    if let place = library.placeName(id) { line("Place", place, "mappin.and.ellipse") }
                }
                .padding(16).background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
                if let spot = asset?.location?.coordinate {
                    Map(initialPosition: .region(MKCoordinateRegion(center: spot, latitudinalMeters: 3000, longitudinalMeters: 3000)), interactionModes: []) { Marker("", coordinate: spot) }
                        .frame(height: 180).clipShape(RoundedRectangle(cornerRadius: 20)).accessibilityHidden(true)
                }
            }
            .padding(20)
        }
        .groundStyle()
        .overlay { if isVault, scenePhase != .active { Theme.deep.ignoresSafeArea() } }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .task {
            let fetch = PHFetchOptions()
            fetch.includeHiddenAssets = true
            asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: fetch).firstObject
        }
    }

    private func line(_ name: String, _ value: String, _ icon: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 24)
            Text(name)
            Spacer()
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
