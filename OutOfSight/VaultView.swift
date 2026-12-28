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
    @State private var ticked: Set<String> = []
    @State private var viewing: Viewing?
    @State private var confirmClear = false
    /// The vault you're looking in. Nil while you're choosing one.
    @State private var inside: Vault.ID?
    @State private var moving: Moving?
    @State private var naming: Naming?
    @State private var name = ""
    @State private var confirmRemove = false
    @State private var problem: String?
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    private struct Viewing: Identifiable { let id: String }
    private struct Moving: Identifiable { let id = UUID(), items: [VaultItem] }
    private enum Naming { case new, rename(Vault.ID) }

    var body: some View {
        @Bindable var model = model
        let seen = model.vault.filter { model.canShow($0.assetID) }, waiting = model.vault.count - seen.count
        let here = inside.map { model.items(in: $0).filter { model.canShow($0.assetID) } } ?? []
        ScrollView {
            VStack(spacing: 14) {
                header
                VStack(spacing: 14) {
                    if let copying = model.copying { CopyProgress(copying: copying).cardStyle() }
                    if isOpen { if inside == nil { list } else { gallery(here) } } else if !seen.isEmpty || model.vaults.count > 1 {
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
        // Keeps them out of the app switcher.
        .overlay { if isOpen, scenePhase != .active { Theme.deep.ignoresSafeArea() } }
        .ropeTabs()
        .onAppear { model.syncVault() }
        .onDisappear { if viewing == nil { close() } }
        .onChange(of: scenePhase) {
            if scenePhase == .active { model.syncVault() } else if scenePhase == .background { close() }
        }
        .fullScreenCover(item: $viewing) { VaultViewer(items: here, current: $0.id) }
        .alert("Apple is keeping these locked", isPresented: $model.showUnlockHelp) {
            Button("OK") {}
        } message: {
            Text("You can still look at them here. To unhide or delete them, use the Hidden album in the Photos app, or turn off Use Face ID in Settings › Apps › Photos › Albums and try again.")
        }
        .alert("Couldn't open the vault", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
        .sheet(item: $moving) { moving in
            VaultPicker(title: "Move \(moving.items.count.of("item")) to", note: nil, leaveOut: inside) { model.move(moving.items, to: $0); ticked = []; choosing = false }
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

    private func close() { isOpen = false; inside = nil; choosing = false; ticked = []; viewing = nil; moving = nil; naming = nil }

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
                Button { withAnimation { inside = vault.id } } label: {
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
        let vault = model.vaults.first { $0.id == inside }
        let count = inside.map { model.items(in: $0).count } ?? model.vault.count
        return VStack(spacing: 14) {
            HStack(spacing: 12) {
                if inside != nil {
                    Button { withAnimation { inside = nil; choosing = false; ticked = [] } } label: {
                        Image(systemName: "chevron.left").font(.title2.bold()).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("All vaults")
                }
                Text(vault?.name ?? "Vault").font(Theme.display(.largeTitle)).lineLimit(1).minimumScaleFactor(0.6)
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

    @ViewBuilder private func gallery(_ items: [VaultItem]) -> some View {
        let chosen = items.filter { ticked.contains($0.assetID) }
        HStack {
            if choosing {
                Button(chosen.count == items.count ? "Untick all" : "Tick all") { ticked = chosen.count == items.count ? [] : Set(items.map(\.assetID)) }
                    .font(.subheadline.bold()).tint(Theme.accent)
            } else { Text("Tap one to see it full screen").font(.subheadline).foregroundStyle(Theme.quiet) }
            Spacer()
            Button(choosing ? "Done" : "Choose") { withAnimation { choosing.toggle() }; ticked = [] }
                .font(.subheadline.bold()).tint(Theme.accent)
            if !choosing {
                Menu {
                    Button("Rename", systemImage: "pencil") {
                        guard let inside else { return }
                        name = model.vaults.first { $0.id == inside }?.name ?? ""
                        naming = .rename(inside)
                    }
                    if inside != Vault.main.id { Button("Remove vault", systemImage: "folder.badge.minus") { confirmRemove = true } }
                    Button("Clear this list", systemImage: "minus.circle") { confirmClear = true }
                } label: { RoundIcon(name: "ellipsis") }
                    .accessibilityLabel("Vault options")
            }
        }
        if choosing {
            Button { moving = Moving(items: chosen) } label: { Label("Move \(chosen.count.formatted()) to another vault", systemImage: "arrow.right") }
                .buttonStyle(BigButton()).disabled(chosen.isEmpty)
            HStack(spacing: 10) {
                Button { Task { await model.restore(chosen); ticked = []; await library.load() } } label: { Label("Unhide \(chosen.count.formatted())", systemImage: "eye.fill") }
                Button { Task { await model.delete(chosen); ticked = [] } } label: { Label("Delete \(chosen.count.formatted())", systemImage: "trash.fill") }
            }
            .buttonStyle(BigButton(kind: .soft))
            .disabled(chosen.isEmpty)
        }
        LazyVGrid(columns: columns, spacing: 6) {
            ForEach(items) { item in
                VaultTile(id: item.assetID, isChoosing: choosing, isTicked: ticked.contains(item.assetID)) {
                    if !choosing { viewing = Viewing(id: item.assetID) } else if ticked.remove(item.assetID) == nil { ticked.insert(item.assetID) }
                }
            }
        }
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

/// How far along the private copies are.
struct CopyProgress: View {
    let copying: AppModel.Copying

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Saving copies for the vault, \(copying.done.formatted()) of \(copying.total.formatted())").font(.subheadline.bold())
            ProgressView(value: Double(copying.done), total: Double(max(1, copying.total))).tint(Theme.accent)
            Text("Keep Lasso open until this finishes. Photos kept in iCloud take longer.").font(.footnote).foregroundStyle(Theme.quiet)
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

private struct VaultTile: View {
    let id: String
    let isChoosing: Bool, isTicked: Bool
    let tap: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: tap) {
            Color.gray.opacity(0.2)
                .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
                .aspectRatio(1, contentMode: .fill)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay { if isTicked { RoundedRectangle(cornerRadius: 11.5).rope(5).padding(2.5) } }
                .overlay(alignment: .topTrailing) {
                    if isChoosing {
                        Image(systemName: isTicked ? "checkmark.circle.fill" : "circle").font(.title2)
                            .foregroundStyle(isTicked ? Theme.onBrand : .white, isTicked ? Theme.brand : .white)
                            .shadow(radius: 2).padding(6)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo")
        .accessibilityAddTraits(isTicked ? .isSelected : [])
        .task(id: id) {
            if let copy = await VaultCopies.image(id, side: 400) { image = copy } else { image = await AssetThumbnail.load(id, side: 400) }
        }
    }
}

/// One photo at a time, full screen. Swipe for the next, pinch to look closer.
private struct VaultViewer: View {
    let items: [VaultItem]
    @State var current: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let place = items.firstIndex { $0.assetID == current }
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(items, id: \.assetID) { VaultPhoto(id: $0.assetID).containerRelativeFrame(.horizontal) }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .background(.black)
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white).frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
            }
            .padding(.horizontal, 16).accessibilityLabel("Close")
        }
        .overlay(alignment: .bottom) {
            if let place {
                VStack(spacing: 2) {
                    if let taken = items[place].taken { Text(taken.formatted(date: .long, time: .shortened)).font(.subheadline.bold()) }
                    Text("\((place + 1).formatted()) of \(items.count.formatted())").font(.footnote)
                }
                .foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 8).background(.black.opacity(0.5), in: Capsule())
            }
        }
        .overlay { if scenePhase != .active { Theme.deep.ignoresSafeArea() } }
    }
}

private struct VaultPhoto: View {
    let id: String
    @State private var image: UIImage?
    @State private var failed = false
    @GestureState private var zoom = MagnifyGesture.Value?.none

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
                    .scaleEffect(max(1, zoom?.magnification ?? 1), anchor: zoom?.startAnchor ?? .center)
                    .animation(.snappy, value: zoom == nil)
            } else if failed {
                Label("Couldn't open this one", systemImage: "photo").foregroundStyle(.white)
            } else { ProgressView().tint(.white) }
        }
        .contentShape(Rectangle())
        .gesture(MagnifyGesture().updating($zoom) { value, state, _ in state = value })
        .task(id: id) {
            if let copy = await VaultCopies.image(id, side: 2000) { image = copy } else { image = await AssetThumbnail.load(id, side: 1400) }
            failed = image == nil
        }
        .accessibilityElement().accessibilityLabel("Photo")
    }
}
