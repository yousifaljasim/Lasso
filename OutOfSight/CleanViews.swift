import AVKit
import Photos
import SwiftUI

/// Photos worth clearing, in a grid. Nothing starts ticked.
struct CleanList: View {
    let category: Cleaner.Category
    @Environment(Cleaner.self) private var cleaner
    @State private var picks = Picks()
    @State private var swiping: SwipeSet?
    @State private var showing = Showing.all

    private var hint: String {
        switch category {
        case .screenshots: "Screenshots and screen recordings."
        case .videos: cleaner.bytes(of: cleaner.ids(.videos)) > 0 ? "Biggest first." : "Longest first."
        default: "Out of focus, very dark or blank. Some may be that way on purpose."
        }
    }

    var body: some View {
        let ids = cleaner.ids(category).filter { showing == .all || showing.has(cleaner.byID[$0]?.duration) }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if ids.isEmpty, showing != .all {
                    NothingHere(showing: $showing)
                } else if ids.isEmpty {
                    ContentUnavailableView("All clear", systemImage: "checkmark.circle")
                } else {
                    Button { swiping = SwipeSet(ids: ids) } label: { Label("Swipe through \(ids.count.formatted())", systemImage: "rectangle.stack.fill") }
                        .buttonStyle(BigButton())
                    TickHeader(hint: hint + " Hold one to look closer.", ids: ids, ticks: picks.ticks)
                    PhotoGrid(photos: cleaner.grid(ids), ticks: picks.ticks, byDate: category != .videos,
                              caption: { category == .bad ? cleaner.fault($0)?.rawValue : cleaner.byID[$0]?.bytes?.asSize })
                }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(category.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { GridMenu(byDate: category != .videos, showing: category == .screenshots ? $showing : nil) }
        .fullScreenCover(item: $swiping) { SwipeView(ids: $0.ids) }
        .safeAreaInset(edge: .bottom) { CleanBar(ids: ids, picks: picks) }
    }
}

/// On its own, so ticking a photo doesn't redraw the whole grid.
private struct CleanBar: View {
    let ids: [String]
    let picks: Picks
    @Environment(Cleaner.self) private var cleaner

    var body: some View {
        let chosen = ids.filter(picks.ids.contains)
        if !chosen.isEmpty { DeleteBar(ids: chosen, keep: { cleaner.keep(chosen) }) }
    }
}

extension Cleaner {
    func grid(_ ids: [String]) -> [GridPhoto] { ids.map { GridPhoto(id: $0, date: byID[$0]?.date, duration: byID[$0]?.duration) } }
}

struct SwipeSet: Identifiable {
    let id = UUID()
    let ids: [String]
}

struct TickHeader: View {
    let hint: String
    let ids: [String]
    let ticks: Ticks

    var body: some View {
        let none = !ids.contains(where: ticks.has)
        HStack(alignment: .firstTextBaseline) {
            Text(hint).font(.subheadline).foregroundStyle(Theme.quiet)
            Spacer()
            Button(none ? "Tick all" : "Untick all") { ticks.set(ids, none, false) }
                .font(.subheadline.bold()).tint(Theme.accent).fixedSize()
        }
    }
}

/// Deletes what's ticked, or keeps it off the list from now on.
struct DeleteBar: View {
    let ids: [String]
    var warning: String?
    var keep: (() -> Void)?
    @Environment(Cleaner.self) private var cleaner
    @Environment(AppModel.self) private var model
    @State private var confirm = false
    @State private var isBusy = false

    var body: some View {
        HStack(spacing: 10) {
            Button { if warning == nil { delete() } else { confirm = true } } label: {
                Label((["Delete \(ids.count.formatted())", cleaner.size(of: ids)] as [String?]).compactMap { $0 }.joined(separator: " · "), systemImage: "trash.fill")
            }
            .buttonStyle(BigButton())
            if let keep { Button("Keep", action: keep).buttonStyle(BigButton(kind: .soft)).frame(width: 104) }
        }
        .disabled(isBusy)
        .barStyle()
        .confirmationDialog("Delete every one?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete \(ids.count.formatted())", role: .destructive) { delete() }
        } message: { Text(warning ?? "") }
    }

    private func delete() {
        isBusy = true
        Task {
            model.forget(deleted: await cleaner.delete(ids))
            isBusy = false
        }
    }
}

// MARK: - Copies and lookalikes

struct MatchesView: View {
    @Environment(Cleaner.self) private var cleaner
    @State private var picks = Picks()
    @State private var looking: OpenPhoto?

    var body: some View {
        let matches = cleaner.matches
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if matches.isEmpty {
                    ContentUnavailableView("All clear", systemImage: "checkmark.circle")
                } else {
                    TickHeader(hint: "Best is the one worth keeping. Tick all leaves those out.", ids: matches.flatMap(\.extras), ticks: picks.ticks)
                }
                ForEach(matches) { card($0) }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(Cleaner.Category.lookalikes.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .viewer($looking, ticks: picks.ticks)
        .safeAreaInset(edge: .bottom) { MatchesBar(matches: matches, picks: picks) }
    }

    private func card(_ match: Cleaner.Match) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(match.isCopies ? "\(match.ids.count) copies" : "\(match.ids.count) lookalikes").font(Theme.display(.title3))
                    if let date = cleaner.byID[match.id]?.date { Text(date.formatted(date: .abbreviated, time: .omitted)).font(.footnote).foregroundStyle(Theme.quiet) }
                }
                Spacer()
                Button("Keep all") { withAnimation { cleaner.keep(match.ids); picks.ids.subtract(match.ids) } }
                    .font(.subheadline.bold()).tint(Theme.accent).frame(minHeight: 44)
            }
            .padding(.horizontal, 4)
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(match.ids, id: \.self) { id in
                        PhotoCell(photo: cleaner.grid([id])[0], ticks: picks.ticks, isSelecting: true, caption: id == match.id ? "Best" : cleaner.byID[id]?.bytes?.asSize) { $looking.open(OpenPhoto(photo: id, play: $0, ids: match.ids)) }
                            .frame(width: 132, height: 132)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .cardStyle(padding: 12)
    }
}

private struct MatchesBar: View {
    let matches: [Cleaner.Match]
    let picks: Picks

    var body: some View {
        let chosen = matches.flatMap(\.ids).filter(picks.ids.contains)
        let whole = matches.count { $0.ids.allSatisfy(picks.ids.contains) }
        if !chosen.isEmpty {
            DeleteBar(ids: chosen, warning: whole == 0 ? nil : whole == 1 ? "In one set you've ticked every photo, so none of them would be left." : "In \(whole) sets you've ticked every photo, so none of them would be left.")
        }
    }
}

// MARK: - Swiping

/// One photo at a time: left to delete, right to keep. Nothing is deleted until the end.
struct SwipeView: View {
    let ids: [String]
    @Environment(Cleaner.self) private var cleaner
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Bool] = [] // true to keep
    @State private var drag: CGFloat = 0
    @State private var isMoving = false
    @State private var isBusy = false
    @State private var confirmLeave = false

    private var bin: [String] { zip(ids, choices).filter { !$1 }.map(\.0) }
    private var kept: [String] { zip(ids, choices).filter { $1 }.map(\.0) }

    var body: some View {
        VStack(spacing: 18) {
            HStack {
                Button { if bin.isEmpty { leave() } else { confirmLeave = true } } label: { round("xmark") }.accessibilityLabel("Close")
                Spacer()
                Text(choices.count < ids.count ? "\((choices.count + 1).formatted()) of \(ids.count.formatted())" : "Done").font(Theme.display(.title3)).contentTransition(.numericText())
                Spacer()
                Button { withAnimation(.snappy) { _ = choices.popLast() } } label: { round("arrow.uturn.backward") }
                    .disabled(choices.isEmpty || isMoving || isBusy).opacity(choices.isEmpty ? 0.35 : 1).accessibilityLabel("Undo")
            }
            if choices.count < ids.count { card } else { summary }
        }
        .foregroundStyle(Theme.onDeep)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.deep.ignoresSafeArea())
        .confirmationDialog("Stop here?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Delete the \(bin.count.formatted()) so far", role: .destructive) { delete() }
            Button("Leave without deleting") { leave() }
        } message: { Text("The ones you kept won't be suggested again.") }
    }

    private var card: some View {
        let id = ids[choices.count]
        let next = choices.count + 1 < ids.count ? ids[choices.count + 1] : nil
        return VStack(spacing: 16) {
            ZStack {
                // The next one is already loading underneath.
                ForEach([next, id].compactMap { $0 }, id: \.self) { each in
                    BigPhoto(id: each)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .overlay(alignment: .top) { if each == id { stamp } }
                        .overlay { // Keeping one ropes it in.
                            if each == id, drag > 0 { Rope(width: 13, progress: min(1, drag / 130), color: Theme.sun, stitch: Theme.onSun).padding(18) }
                        }
                        .offset(x: each == id ? drag : 0)
                        .rotationEffect(.degrees(each == id ? drag / 28 : 0))
                        .opacity(each == id ? 1 : min(1, abs(drag) / 140))
                        .allowsHitTesting(each == id)
                }
            }
            .gesture(DragGesture(minimumDistance: 14)
                .onChanged { if !isMoving { drag = $0.translation.width } }
                .onEnded { if !isMoving { abs($0.predictedEndTranslation.width) > 170 && abs($0.translation.width) > 40 ? choose($0.translation.width > 0) : withAnimation(.snappy) { drag = 0 } } })
            Text(caption(id)).font(.subheadline).foregroundStyle(Theme.onDeep.opacity(0.85))
            HStack(spacing: 12) {
                Button { choose(false) } label: { Label("Delete", systemImage: "trash.fill") }.buttonStyle(BigButton(kind: .outline))
                Button { choose(true) } label: { Label("Keep", systemImage: "checkmark") }.buttonStyle(BigButton(kind: .onDeep))
            }
            .disabled(isMoving)
        }
    }

    private var stamp: some View {
        Text(drag > 0 ? "Keep" : "Delete").font(Theme.display(.title)).foregroundStyle(drag > 0 ? Theme.deep : .white)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(drag > 0 ? Theme.onDeep : .red, in: Capsule())
            .padding(.top, 24).opacity(min(1, abs(drag) / 90)).accessibilityHidden(true)
    }

    private var summary: some View {
        VStack(spacing: 14) {
            Spacer()
            ZStack {
                Rope(width: 13, color: Theme.ringOnDeep, stitch: Theme.deep).frame(width: 150, height: 150)
                Image(systemName: bin.isEmpty ? "checkmark" : "trash.fill").font(.system(size: 50, weight: .bold)).foregroundStyle(Theme.ringOnDeep)
            }
            Text(bin.isEmpty ? "Kept them all" : "\(bin.count.formatted()) to delete").font(Theme.display(.title))
            if !bin.isEmpty {
                Text((cleaner.size(of: bin).map { $0 + ". " } ?? "") + "They'll go to Recently Deleted, where you can get them back for up to 30 days.")
                    .font(.subheadline).multilineTextAlignment(.center).foregroundStyle(Theme.onDeep.opacity(0.85))
            }
            Spacer()
            if bin.isEmpty { Button("Done") { leave() }.buttonStyle(BigButton(kind: .onDeep)) } else {
                Button("Delete \(bin.count.formatted())") { delete() }.buttonStyle(BigButton(kind: .onDeep)).disabled(isBusy)
                Button("Leave without deleting") { leave() }.font(.system(.body, weight: .heavy)).frame(minHeight: 44)
            }
        }
    }

    private func round(_ icon: String) -> some View {
        Image(systemName: icon).font(.headline).frame(width: 44, height: 44).background(.white.opacity(0.14), in: Circle())
    }

    private func caption(_ id: String) -> String {
        guard let item = cleaner.byID[id] else { return " " }
        return [cleaner.fault(id)?.rawValue, item.date?.formatted(date: .abbreviated, time: .omitted), item.bytes?.asSize].compactMap { $0 }.joined(separator: " · ")
    }

    private func choose(_ keep: Bool) {
        guard !isMoving, choices.count < ids.count else { return }
        isMoving = true
        withAnimation(.easeOut(duration: 0.2)) { drag = keep ? 620 : -620 } completion: {
            choices.append(keep)
            drag = 0
            isMoving = false
        }
    }

    private func leave() {
        if !kept.isEmpty { cleaner.keep(kept) }
        dismiss()
    }

    private func delete() {
        isBusy = true
        Task {
            let gone = await cleaner.delete(bin)
            model.forget(deleted: gone)
            isBusy = false
            if !gone.isEmpty { leave() }
        }
    }
}

/// A whole photo, or a video you can play.
struct BigPhoto: View {
    let id: String
    /// Whether it's the one on screen. Videos pause when it isn't.
    var isShowing = true
    /// Starts a video straight away.
    var playsAtOnce = false
    @State private var image: UIImage?
    @State private var asset: PHAsset?
    @State private var failed = false
    @State private var player: AVPlayer?

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
            if let player {
                VideoPlayer(player: player).onDisappear { player.pause() }
            } else if let image {
                Image(uiImage: image).resizable().scaledToFit()
                if asset?.mediaType == .video {
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.largeTitle).foregroundStyle(.white).frame(width: 84, height: 84).background(.black.opacity(0.5), in: Circle())
                    }
                    .accessibilityLabel("Play video")
                }
            } else if failed {
                Label("Couldn't load this one", systemImage: "icloud.slash").foregroundStyle(.white)
            } else { ProgressView().tint(.white) }
        }
        .task(id: id) {
            asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
            guard let asset else { failed = true; return }
            if playsAtOnce, asset.mediaType == .video { play() }
            image = await PhotoLoader.load(asset, side: 1400, fill: false, useICloud: true)
            failed = image == nil
        }
        .onChange(of: isShowing) { if !isShowing { player?.pause() } }
        .accessibilityLabel(asset?.mediaType == .video ? "Video" : "Photo")
    }

    private func play() {
        guard let asset else { return }
        Task {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            let item: AVPlayerItem? = await PhotoLoader.request(timeout: 60) { finish in
                PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in finish(item) }
            }
            guard let item else { failed = true; image = nil; return }
            player = AVPlayer(playerItem: item)
            player?.play()
        }
    }
}
