import SwiftUI

/// Photos grouped by how sure Lasso is that they're of them, so the likely mistakes come first.
struct SureSections: View {
    let groups: [AppModel.SureGroup]
    let ticks: Ticks
    var isVault = false
    let photos: ([String]) -> [GridPhoto]

    var body: some View {
        ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 10) {
                Text("\(group.sureness.title): \(group.ids.count.formatted())").font(Theme.display(.title3)).accessibilityAddTraits(.isHeader)
                TickHeader(hint: group.sureness.detail, ids: group.ids, ticks: ticks)
                PhotoGrid(photos: photos(group.ids), ticks: ticks, isVault: isVault)
            }
            .padding(.top, 6)
        }
    }
}

/// Shown before hiding or deleting photos that Lasso ticked by itself, so nothing goes without you knowing.
struct LookFirst: View {
    enum Action: String { case hide = "Hide", delete = "Delete" }
    let action: Action
    let groups: [AppModel.SureGroup]
    let byLasso: Int
    /// Gets exactly the ones on screen that are still ticked.
    let done: ([String]) -> Void
    @Environment(AppModel.self) private var model
    @Environment(Cleaner.self) private var cleaner
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ids = groups.flatMap(\.ids), byYou = ids.count - byLasso
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    Text(byYou == 0 ? "Lasso ticked \(ids.count == 1 ? "this one" : "all \(ids.count.formatted())")" : "Lasso ticked \(byLasso.formatted()), you ticked \(byYou.formatted())")
                        .font(Theme.display(.title2)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { dismiss() } label: { RoundIcon(name: "xmark") }.accessibilityLabel("Cancel")
                }
                .padding(.top, 24)
                Text("Some could be wrong. Ones without a clear face match come first, so untick any that shouldn't go.")
                    .font(.subheadline).foregroundStyle(Theme.quiet)
                SureSections(groups: groups, ticks: model.ticks) { ids in
                    // Copies show once here too, and tick together.
                    var seen: Set<String> = []
                    return ids.compactMap { id in
                        guard !seen.contains(id) else { return nil }
                        let copies = model.copies(of: id)
                        seen.formUnion(copies)
                        return GridPhoto(id: id, date: cleaner.byID[id]?.date, duration: cleaner.byID[id]?.duration, copies: copies.count)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .groundStyle()
        .tint(Theme.accent)
        .safeAreaInset(edge: .bottom) {
            GoButton(action: action, ids: ids) { done($0); dismiss() }
        }
    }

    private struct GoButton: View {
        let action: Action
        let ids: [String]
        let go: ([String]) -> Void
        @Environment(AppModel.self) private var model

        var body: some View {
            let chosen = ids.filter(model.selected.contains)
            Button { go(chosen) } label: {
                Label("\(action.rawValue) \(chosen.count.formatted())", systemImage: action == .hide ? "eye.slash.fill" : "trash.fill")
            }
            .buttonStyle(BigButton()).disabled(chosen.isEmpty).barStyle()
        }
    }
}

extension [VaultItem] {
    /// These ones, ready for a grid.
    func grid(_ ids: [String]) -> [GridPhoto] {
        let byID = Dictionary(map { ($0.assetID, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.map { GridPhoto(id: $0, date: byID[$0]?.taken, duration: byID[$0]?.duration) }
    }
}

/// Finds photos in a vault that shouldn't be there, and puts them back in the camera roll.
struct NotThemView: View {
    let items: [VaultItem]
    /// Kept by the vault, so a trip to Settings doesn't lose your ticks.
    let picks: Picks
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @State private var groups: [AppModel.SureGroup] = []
    @State private var isBusy = false
    @State private var message: String?
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let chosen = items.filter { picks.ids.contains($0.assetID) }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Tick any that shouldn't be here. They go back to your camera roll, and Lasso learns they're not them. Hold one to look closer.")
                    .font(.subheadline).foregroundStyle(Theme.quiet)
                if model.vaultIsLocked {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Turn off Apple's lock to unhide").font(Theme.display(.title3))
                        Text("Go to Settings › Apps › Photos › Albums and turn off Use Face ID. You can tick photos first: your ticks are kept while Lasso is open. Turn it back on when you're done.")
                            .font(.subheadline).foregroundStyle(Theme.quiet)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).cardStyle()
                }
                SureSections(groups: groups, ticks: picks.ticks, isVault: true) { items.grid($0) }
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .groundStyle()
        .tint(Theme.accent)
        .safeAreaInset(edge: .bottom) {
            if !chosen.isEmpty || message != nil {
                VStack(spacing: 10) {
                    if let message { Text(message).font(.subheadline.bold()).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
                    if !chosen.isEmpty {
                        Button { confirming = true } label: { Label("Not them, unhide \(chosen.count.formatted())", systemImage: "eye.fill") }
                            .buttonStyle(BigButton()).disabled(isBusy || model.vaultIsLocked)
                    }
                }
                .frame(maxWidth: .infinity)
                .barStyle()
            }
        }
        .navigationTitle("Which ones aren't them?")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { groups = model.bySureness(items.map(\.assetID)) }
        .interactiveDismissDisabled(isBusy)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { dismiss() }.disabled(isBusy) }
            ToolbarItem(placement: .topBarTrailing) { GridMenu() }
        }
        .alert("Unhide \(chosen.count.of("item"))?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Unhide") { Task { await unhide(chosen) } }
        } message: { Text("\(chosen.count == 1 ? "It goes" : "They go") back to your camera roll, and Lasso learns \(chosen.count == 1 ? "it's" : "they're") not them. Nothing is deleted.") }
        .onChange(of: picks.ids) { if !picks.ids.isEmpty { message = nil } }
    }

    private func unhide(_ chosen: [VaultItem]) async {
        isBusy = true
        let back = await model.unhideNotThem(chosen)
        isBusy = false
        picks.ids.subtract(back)
        groups = groups.compactMap { group in
            let left = group.ids.filter { !back.contains($0) }
            return left.isEmpty ? nil : .init(sureness: group.sureness, ids: left)
        }
        if !back.isEmpty { message = "\(back.count.of("item")) back in your camera roll" }
        // The usual alerts are behind this screen.
        if model.showUnlockHelp || model.errorMessage != nil {
            message = model.errorMessage ?? "iOS wouldn't let Lasso reach \(chosen.count - back.count) of them. Check Apple's lock is off, then try again."
            model.showUnlockHelp = false; model.errorMessage = nil
        }
        await library.load()
    }
}

/// Unhides everything Lasso isn't sure about in one go, so you don't have to look through it all.
struct ClearOnlyView: View {
    let items: [VaultItem]
    /// Unsure ones you want to keep hidden anyway. Kept by the vault, so a trip to Settings doesn't lose them.
    let kept: Picks
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var unsure: [AppModel.SureGroup] = []
    @State private var clear = 0
    @State private var isBusy = false
    @State private var result: String?
    @State private var problem: String?
    @State private var confirming = false

    var body: some View {
        let keep = kept.ids, ids = Set(unsure.flatMap(\.ids)), going = ids.subtracting(keep), staying = clear + ids.count - going.count
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let result {
                    Text(result).font(Theme.display(.title3))
                    Text("The ones from your scan are in Find too, unticked, in case you want to hide any again.").font(.subheadline).foregroundStyle(Theme.quiet)
                } else if clear == 0 {
                    Text("Lasso has no clear matches in this vault, so this would unhide everything. Use Select to pick photos yourself.").font(.subheadline).foregroundStyle(Theme.quiet)
                } else if ids.isEmpty {
                    Text("Everything here is already a clear match.").font(.subheadline).foregroundStyle(Theme.quiet)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("\(staying.formatted()) stay hidden", systemImage: "eye.slash.fill")
                        Label("\(going.count.formatted()) go back to your camera roll", systemImage: "eye.fill")
                    }
                    .font(.system(.headline, weight: .heavy)).frame(maxWidth: .infinity, alignment: .leading).cardStyle()
                    Text("Nothing happens until you confirm. Some of the ones going back could really be them, like photos from behind. You don't have to check, but you can untick any you want to keep hidden.")
                        .font(.subheadline).foregroundStyle(Theme.quiet)
                    if model.vaultIsLocked {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Turn off Apple's lock first").font(Theme.display(.title3))
                            Text("Go to Settings › Apps › Photos › Albums and turn off Use Face ID, then come back here. Turn it back on when you're done.")
                                .font(.subheadline).foregroundStyle(Theme.quiet)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).cardStyle()
                    }
                    // Everything here starts ticked, so what's remembered is the ones you untick.
                    SureSections(groups: unsure, ticks: Ticks(has: { !kept.ids.contains($0) }, set: { new, on, _ in
                        if on { kept.ids.subtract(new) } else { kept.ids.formUnion(new) }
                    }), isVault: true) { items.grid($0) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .groundStyle()
        .tint(Theme.accent)
        .safeAreaInset(edge: .bottom) {
            if result != nil || (clear > 0 && !going.isEmpty) {
                VStack(spacing: 10) {
                    if let problem { Text(problem).font(.subheadline.bold()).foregroundStyle(Theme.accent).multilineTextAlignment(.center) }
                    if result != nil {
                        Button("Done") { dismiss() }.buttonStyle(BigButton())
                    } else {
                        Button { confirming = true } label: {
                            Label(isBusy ? "Unhiding…" : "Unhide \(going.count.formatted())", systemImage: "eye.fill")
                        }
                        .buttonStyle(BigButton()).disabled(isBusy || model.vaultIsLocked)
                    }
                }
                .frame(maxWidth: .infinity).barStyle()
            }
        }
        .navigationTitle("Keep only clear matches")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(isBusy)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { Button("Close", systemImage: "xmark") { dismiss() }.disabled(isBusy) }
            ToolbarItem(placement: .topBarTrailing) { GridMenu() }
        }
        .alert("Unhide \(going.count.of("item"))?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Unhide") { Task { await unhide(items.filter { going.contains($0.assetID) }) } }
        } message: { Text("\(going.count == 1 ? "It goes" : "They go") back to your camera roll. The other \(staying.formatted()) stay hidden. Nothing is deleted.") }
        .onAppear(perform: sort)
    }

    private func sort() {
        let groups = model.bySureness(items.map(\.assetID))
        unsure = groups.filter { $0.sureness != .clear }
        clear = groups.first { $0.sureness == .clear }?.ids.count ?? 0
    }

    private func unhide(_ going: [VaultItem]) async {
        isBusy = true; problem = nil
        let back = await model.unhideUnsure(going)
        isBusy = false
        // The usual alerts are behind this screen.
        if model.showUnlockHelp || model.errorMessage != nil {
            problem = model.errorMessage ?? "iOS wouldn't let Lasso reach \((going.count - back.count).formatted()) of them. Check Apple's lock is off, then try again."
            model.showUnlockHelp = false; model.errorMessage = nil
        }
        unsure = unsure.compactMap { group in
            let left = group.ids.filter { !back.contains($0) }
            return left.isEmpty ? nil : .init(sureness: group.sureness, ids: left)
        }
        if !back.isEmpty, back.count == going.count { result = "\(back.count.of("item")) back in your camera roll" }
        await library.load()
    }
}
