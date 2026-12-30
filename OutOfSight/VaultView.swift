import AVKit
import LocalAuthentication
import SwiftUI

/// Photos you've hidden, to look through whenever you want. Your Face ID opens it, and it
/// closes again each time you leave.
struct VaultView: View {
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase
    @State private var isOpen = false
    @State private var choosing = false
    @State private var picks = Picks()
    @State private var confirmClear = false
    /// The vault you're looking in. Nil while you're choosing one.
    @State private var inside: Vault.ID?
    @State private var moving: Moving?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmRemove = false
    @State private var problem: String?
    @State private var checking = false
    /// Ticked as not them. Kept when the vault shuts, because turning off Apple's lock means leaving the app.
    @State private var notThem = Picks()
    @State private var clearing = false
    @State private var keep = Picks()
    @State private var showing = Showing.all

    private struct Moving: Identifiable { let id = UUID(), items: [VaultItem] }
    private enum Naming { case new, rename(Vault.ID) }

    var body: some View {
        @Bindable var model = model
        let seen = model.vault.filter { model.canShow($0.assetID) }, waiting = model.vault.count - seen.count
        let here = inside.map { model.items(in: $0).filter { model.canShow($0.assetID) } } ?? []
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    header
                    VStack(spacing: 14) {
                        if let copying = model.copying { CopyProgress(copying: copying).cardStyle() }
                        if isOpen { list } else if !seen.isEmpty || model.vaults.count > 1 {
                            Button { Task { await open() } } label: { Label("Open the vault", systemImage: "faceid") }.buttonStyle(BigButton())
                        }
                        if waiting > 0, model.copying == nil { waitingCard(waiting) }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 24)
            }
            .headerPage(Theme.deep)
            .groundStyle()
            .toolbar(.hidden, for: .navigationBar)
            .ropeTabs()
            // Real pages, so you can swipe back from the left edge.
            .navigationDestination(item: $inside) { _ in vaultPage(here) }
        }
        // Keeps them out of the app switcher.
        .overlay { if isOpen, scenePhase != .active { Theme.deep.ignoresSafeArea() } }
        .onAppear { model.syncVault() }
        .onDisappear { close() }
        .onChange(of: scenePhase) {
            if scenePhase == .active { model.syncVault() } else if scenePhase == .background { close() }
        }
        // Shutting the vault keeps your ticks. Going back to the list of vaults doesn't.
        .onChange(of: inside) { showing = .all; if inside == nil, isOpen { picks.ids = []; choosing = false } }
        .alert("Apple is keeping these locked", isPresented: Binding(get: { model.showUnlockHelp && !model.isViewing }, set: { if !$0, !model.isViewing { model.showUnlockHelp = false } })) {
            Button("OK") {}
        } message: {
            Text("You can still look at them here. To unhide or delete them, use the Hidden album in the Photos app, or turn off Use Face ID in Settings › Apps › Photos › Albums and try again.")
        }
        .alert("Couldn't open the vault", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
        .sheet(item: $moving) { moving in
            VaultPicker(title: "Move \(moving.items.count.of("item")) to", note: nil, leaveOut: inside) { model.move(moving.items, to: $0); picks.ids = []; choosing = false }
        }
        .alert(isRenaming ? "Rename vault" : "New vault", isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save", action: saveName)
        } message: { Text(isRenaming ? "" : "Name it after a person, a trip, or anything you like.") }
        .confirmationDialog("Remove this vault?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove vault", role: .destructive) { if let inside { model.removeVault(inside) }; withAnimation { inside = nil } }
        } message: { Text("Its photos stay hidden and move to \(model.vaults[0].name).") }
        .confirmationDialog("Clear this vault's list?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear the list", role: .destructive) { if let inside { model.forget(model.items(in: inside)) } }
        } message: {
            Text("This deletes Lasso's own copies, so you can't look at them here any more. The originals stay in Apple's Hidden album.")
        }
    }

    /// Your ticks stay, because turning off Apple's lock means leaving the app.
    private func close() { isOpen = false; inside = nil; choosing = false; checking = false; clearing = false; moving = nil; naming = nil }

    private var isRenaming: Bool { if case .rename = naming { true } else { false } }

    private func saveName() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        switch naming {
        case .rename(let id): model.rename(id, to: name)
        default: _ = model.addVault(name)
        }
    }

    /// All your vaults, each with its newest photo on the front.
    private var list: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            ForEach(model.vaults) { vault in
                let items = model.items(in: vault.id)
                Button { choosing = items.contains { picks.ids.contains($0.assetID) }; inside = vault.id } label: {
                    VaultCover(name: vault.name, count: items.count, photo: items.first { model.canShow($0.assetID) }?.assetID)
                }
                .buttonStyle(.plain)
            }
            Button { name = ""; naming = .new } label: {
                VStack(spacing: 8) {
                    Image(systemName: "plus").font(.title.bold())
                    Text("New vault").font(.system(.headline, weight: .heavy))
                }
                .foregroundStyle(Theme.accent).frame(maxWidth: .infinity, maxHeight: .infinity)
                .aspectRatio(1, contentMode: .fit)
                .overlay { RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.quiet, style: StrokeStyle(lineWidth: 2, dash: [7, 6])) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func open() async {
        #if targetEnvironment(simulator)
        // Only for testing. Never part of the iPhone app.
        if UserDefaults.standard.bool(forKey: "skipLock") { withAnimation { isOpen = true }; return }
        #endif
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // With no passcode on the phone, there's nothing to check.
            if (error as? LAError)?.code == .passcodeNotSet { withAnimation { isOpen = true } } else { problem = error?.localizedDescription ?? "Try again." }
            return
        }
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your vault")) == true else { return }
        withAnimation { isOpen = true }
    }

    private var header: some View {
        let count = model.vault.count
        return VStack(spacing: 14) {
            HStack(spacing: 12) {
                Text("Vault").font(Theme.display(.largeTitle)).lineLimit(1).minimumScaleFactor(0.6)
                Spacer(minLength: 0)
            }
            if !isOpen {
                ZStack {
                    Rope(width: 11, color: Theme.ringOnDeep, stitch: Theme.deep).frame(width: 118, height: 118)
                    Image(systemName: "lock.fill").font(.system(size: 42)).foregroundStyle(Theme.ringOnDeep)
                }
            }
            Text(count == 0 ? "Nothing hidden" : "\(count.formatted()) hidden").font(Theme.display(.title2))
            if !isOpen {
                Text(model.vault.isEmpty ? "Photos you hide leave your camera roll. You can come back here to look at them whenever you want."
                     : "Out of your camera roll, but here whenever you want to look. The originals are in the Hidden album in Apple's Photos app.")
                    .font(.subheadline).opacity(0.85).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .headerStyle(Theme.deep, text: Theme.onDeep)
    }

    /// Just the photos. Everything else is under the three dots.
    private func vaultPage(_ all: [VaultItem]) -> some View {
        let count = inside.map { model.items(in: $0).count } ?? 0, items = all.filter { showing.has($0.duration) }
        return ScrollView {
            VStack(spacing: 14) {
                if let copying = model.copying { CopyProgress(copying: copying).cardStyle() }
                if items.isEmpty, count == 0 || !all.isEmpty { NothingHere(showing: $showing) }
                PhotoGrid(photos: items.grid(items.map(\.assetID)), ticks: picks.ticks, isSelecting: choosing, isVault: true, actions: .vault, ticksWhenOpen: true) {
                    // Ticked some while looking through them, so carry on choosing.
                    if isOpen, !picks.ids.isEmpty { choosing = true }
                }
                .padding(.horizontal, -13)
                if !items.isEmpty { Text(Self.count(items)).font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet).padding(.vertical, 10) }
                if count > all.count, model.copying == nil { waitingCard(count - all.count) }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.bottom, 8)
        }
        .groundStyle()
        .navigationTitle(model.vaults.first { $0.id == inside }?.name ?? "Vault")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { if choosing { VaultBar(items: items, picks: picks) { moving = Moving(items: $0) } } }
        .sheet(isPresented: $clearing) { NavigationStack { ClearOnlyView(items: all, kept: keep) }.vaultCover() }
        .sheet(isPresented: $checking) { NavigationStack { NotThemView(items: all, picks: notThem) }.vaultCover() }
        .toolbar {
            if choosing { ToolbarItem(placement: .topBarTrailing) { AllButton(ids: items.map(\.assetID), picks: picks) } }
            ToolbarItem(placement: .topBarTrailing) { GridMenu(showing: $showing) { if !choosing { vaultTools(all) } } }
            ToolbarItem(placement: .topBarTrailing) {
                Button(choosing ? "Done" : "Select") { withAnimation { choosing.toggle() }; picks.ids = [] }.disabled(items.isEmpty && !choosing)
            }
        }
    }

    @ViewBuilder private func vaultTools(_ all: [VaultItem]) -> some View {
        if !all.isEmpty {
            Section {
                Button("Keep clear ones…", systemImage: "wand.and.stars") { clearing = true }
                Button("Find mistakes…", systemImage: "person.fill.xmark") { checking = true }
            }
        }
        Menu("Edit vault", systemImage: "pencil") {
            Button("Rename", systemImage: "character.cursor.ibeam") {
                guard let inside else { return }
                name = model.vaults.first { $0.id == inside }?.name ?? ""
                naming = .rename(inside)
            }
            if inside != Vault.main.id { Button("Remove vault", systemImage: "folder.badge.minus") { confirmRemove = true } }
            Button("Clear this list", systemImage: "minus.circle") { confirmClear = true }
        }
    }

    /// Such as "77 photos, 1 video".
    private static func count(_ items: [VaultItem]) -> String {
        let videos = items.count { $0.duration != nil }, photos = items.count - videos
        return [photos > 0 ? photos.of("photo") : nil, videos > 0 ? videos.of("video") : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// Hidden before Lasso kept copies, and Apple's lock is stopping it making them now.
    private func waitingCard(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.vaultIsLocked ? "\(count.of("photo")) to unlock once" : "\(count.of("photo")) can't be shown").font(Theme.display(.title3))
            Group {
                if model.vaultIsLocked {
                    Text("Lasso doesn't have its own copy of \(count == 1 ? "this one" : "these") yet, and Apple's lock is in the way. You only need to do this once:")
                    Text("1. Open the Settings app and go to Apps › Photos › Albums.\n2. Turn off Use Face ID, the first switch. Leave Hidden Album on.\n3. Come back here. Copying starts by itself.\n4. When it's done, turn Use Face ID back on.")
                    Text("Apple's lock is still on right now.").bold().foregroundStyle(Theme.ink)
                } else {
                    Text(model.copyProblem ?? "\(count == 1 ? "It" : "They") may have been deleted in the Photos app.")
                }
            }
            .font(.subheadline).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            Button("Try again") { model.syncVault() }.buttonStyle(BigButton(kind: .soft))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }
}

private extension View {
    /// Keeps a window over the vault out of the app switcher.
    func vaultCover() -> some View { modifier(VaultCovered()) }
}

private struct VaultCovered: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    func body(content: Content) -> some View {
        content.overlay { if scenePhase != .active { Theme.deep.ignoresSafeArea() } }
    }
}

/// How far along the private copies are.
struct CopyProgress: View {
    let copying: AppModel.Copying
    /// Just the numbers, for above the buttons.
    var isShort = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Saving to the vault, \(copying.done.formatted()) of \(copying.total.formatted())").font(.subheadline.bold())
            ProgressView(value: Double(copying.done), total: Double(max(1, copying.total))).tint(Theme.accent)
            if !isShort { Text("You can keep hiding more while this runs. Keep Lasso open, then iOS asks you to confirm once at the end.").font(.footnote).foregroundStyle(Theme.quiet) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct VaultCover: View {
    let name: String
    let count: Int
    let photo: String?
    @State private var image: UIImage?

    var body: some View {
        Theme.deep
            .aspectRatio(1, contentMode: .fit)
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(Theme.display(.title3)).lineLimit(2).minimumScaleFactor(0.8)
                    Text(count == 0 ? "Empty" : count.of("item")).font(.footnote.weight(.semibold)).opacity(0.9)
                }
                .foregroundStyle(.white).multilineTextAlignment(.leading).padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .contentShape(RoundedRectangle(cornerRadius: 24))
            .accessibilityElement().accessibilityLabel("\(name), \(count)").accessibilityAddTraits(.isButton)
            .task(id: photo) {
                guard let photo else { image = nil; return }
                if let copy = await VaultCopies.image(photo, side: 700) { image = copy } else { image = await AssetThumbnail.load(photo, side: 700) }
            }
    }
}

/// Which vault photos should go in. You can make a new one here too.
struct VaultPicker: View {
    static let hideNote = "They'll leave your camera roll and go into the Hidden album in Apple's Photos app. Lasso keeps its own copy, so you can look at them in the vault whenever you want. Nothing is deleted, so this won't free up space."

    let title: String
    let note: String?
    var leaveOut: Vault.ID?
    let pick: (Vault.ID) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines), others = model.vaults.filter { $0.id != leaveOut }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title).font(Theme.display(.title2))
                    Spacer()
                    Button { dismiss() } label: { RoundIcon(name: "xmark") }.accessibilityLabel("Cancel")
                }
                .padding(.top, 24)
                ForEach(others) { vault in
                    Button { choose(vault.id) } label: {
                        HStack {
                            Label(vault.name, systemImage: "lock.fill")
                            Spacer()
                            Text(model.items(in: vault.id).count.formatted()).opacity(0.7)
                        }
                    }
                    .buttonStyle(BigButton())
                }
                VStack(spacing: 12) {
                    TextField(others.isEmpty ? "Name a new vault" : "Or name a new vault", text: $name)
                        .font(.system(.title3, weight: .semibold))
                        .padding(.horizontal, 16).frame(minHeight: 52)
                        .background(Theme.ground, in: RoundedRectangle(cornerRadius: 16))
                    Button("Create vault") { choose(model.addVault(new)) }.buttonStyle(BigButton(kind: .soft)).disabled(new.isEmpty)
                }
                .cardStyle(padding: 12)
                if let note { Text(note).font(.footnote).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true) }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .groundStyle()
        .tint(Theme.accent)
        .presentationDragIndicator(.visible)
        .presentationDetents([.medium, .large])
    }

    private func choose(_ id: Vault.ID) { dismiss(); pick(id) }
}

/// Stays at the bottom, however far down you've scrolled. On its own, so ticking a photo doesn't redraw the whole vault.
private struct VaultBar: View {
    let items: [VaultItem]
    let picks: Picks
    let move: ([VaultItem]) -> Void
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library

    var body: some View {
        let chosen = items.filter { picks.ids.contains($0.assetID) }
        VStack(spacing: 10) {
            Text(chosen.isEmpty ? "Tap photos to tick them, or slide across several" : "\(chosen.count.formatted()) ticked").font(.system(.subheadline, weight: .heavy)).foregroundStyle(Theme.quiet)
            if !chosen.isEmpty {
                HStack(spacing: 8) {
                    Button {
                        Task { picks.ids.subtract(await model.restore(chosen)); await library.load() }
                    } label: { Label("Unhide", systemImage: "eye.fill") }
                        .buttonStyle(BigButton()).accessibilityLabel("Unhide \(chosen.count)")
                    Button { move(chosen) } label: { Label("Move", systemImage: "arrow.right") }
                        .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Move \(chosen.count) to another vault")
                    Button { Task { await model.delete(chosen); picks.ids.formIntersection(model.vaultIDs) } } label: { Label("Delete", systemImage: "trash.fill") }
                        .buttonStyle(BigButton(kind: .soft)).accessibilityLabel("Delete \(chosen.count)")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .barStyle()
    }
}

/// A vault photo in the preview you get by holding one.
struct VaultPhoto: View {
    let id: String
    let isShowing: Bool
    /// Starts a video straight away.
    var playsAtOnce = false
    @State private var image: UIImage?
    @State private var failed = false
    @State private var player: AVPlayer?
    @GestureState private var zoom = MagnifyGesture.Value?.none

    var body: some View {
        ZStack {
            Color.black
            if let player {
                // Clear of the close button and the date.
                VideoPlayer(player: player).padding(.top, 120).padding(.bottom, 180).onDisappear { player.pause() }
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(max(1, zoom?.magnification ?? 1), anchor: zoom?.startAnchor ?? .center)
                    .animation(.snappy, value: zoom == nil)
                if let movie = VaultCopies.movie(id) {
                    Button { player = AVPlayer(url: movie); player?.play() } label: {
                        Image(systemName: "play.fill").font(.largeTitle).foregroundStyle(.white).frame(width: 84, height: 84).background(.black.opacity(0.5), in: Circle())
                    }
                    .accessibilityLabel("Play video")
                }
            } else if failed {
                Label("Couldn't open this one", systemImage: "photo").foregroundStyle(.white)
            } else { ProgressView().tint(.white) }
        }
        .contentShape(Rectangle())
        .gesture(MagnifyGesture().updating($zoom) { value, state, _ in state = value })
        .task(id: id) {
            if playsAtOnce, let movie = VaultCopies.movie(id) { player = AVPlayer(url: movie); player?.play() }
            if let copy = await VaultCopies.image(id, side: 2000) { image = copy } else { image = await AssetThumbnail.load(id, side: 1400) }
            failed = image == nil
        }
        .onChange(of: isShowing) { if !isShowing { player?.pause() } }
        .accessibilityElement(children: .contain).accessibilityLabel(VaultCopies.movie(id) == nil ? "Photo" : "Video")
    }
}
