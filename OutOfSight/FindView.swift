import PhotosUI
import SwiftUI

struct FindView: View {
    @Environment(AppModel.self) private var model
    @State private var picks: [PhotosPickerItem] = []
    @State private var check: QuickCheck?
    @State private var showOptions = false
    @State private var confirmDelete = false
    @State private var comparing = false
    /// A change to their photos, waiting for a yes because it clears the results.
    @State private var change: (() -> Void)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    hero
                    VStack(spacing: 14) {
                        if !model.isScanning { optionsRow }
                        notes
                        if let copying = model.copying { CopyProgress(copying: copying).cardStyle() }
                        if model.isSorting, !model.isScanning { HStack(spacing: 10) { ProgressView(); Text("Sorting your photos").font(.subheadline.bold()) }.cardStyle() }
                        if model.learned != nil { LearnedCard() }
                        if !model.checkFaces.isEmpty { quickCheck }
                        if !model.isScanning && model.total > 0 {
                            HideEverything()
                            results
                            if !model.scored.isEmpty || model.reviewed { ScoreCard() }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.bottom, 24)
            }
            .headerPage()
            .groundStyle()
            .toolbar(.hidden, for: .navigationBar)
            .ropeTabs()
            .navigationTitle("Find")
            .disabled(model.isOpening)
            .overlay { if model.isOpening { ProgressView().controlSize(.large) } }
            .navigationDestination(isPresented: $comparing) { CompareView() }
            .sheet(item: $check) { QuickCheckView(check: $0) }
            .sheet(isPresented: $showOptions) { ScanOptions() }
            .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete scan", role: .destructive) { model.deleteScan() }
            } message: {
                Text("This deletes the matches and everything Lasso learned about them. Your photos and the vault aren't touched.")
            }
            .confirmationDialog("Start over with different photos?", isPresented: Binding(
                get: { change != nil }, set: { if !$0 { change = nil } }), titleVisibility: .visible, presenting: change
            ) { change in
                Button("Clear results and start over", role: .destructive, action: change)
            } message: { _ in
                Text("Changing their photos clears this scan, including your ticks. Your photos, albums and vault aren't touched.")
            }
            .onChange(of: picks) { _, items in
                guard !items.isEmpty else { return }
                picks = []
                changePhotos { add(items) }
            }
        }
    }

    private func changePhotos(_ work: @escaping () -> Void) {
        if model.total > 0 { change = work } else { work() }
    }

    private func add(_ items: [PhotosPickerItem]) {
        model.referenceMessage = nil
        Task {
            for item in items {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    model.addReference(image, assetID: item.itemIdentifier)
                }
            }
        }
    }

    // MARK: - Hero

    private var hero: some View {
        VStack(spacing: 20) {
            HStack {
                Text("Find someone").font(Theme.display(.largeTitle))
                Spacer()
                if model.total > 0, !model.isScanning {
                    Menu {
                        Button("Compare with Photos", systemImage: "chart.bar.xaxis") { comparing = true }
                        Button("Delete this scan", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    } label: {
                        Image(systemName: "ellipsis").font(.title3.bold()).frame(width: 44, height: 44)
                            .background(Theme.card, in: Circle())
                    }
                    .accessibilityLabel("More")
                }
            }
            faces
            VStack(spacing: 6) {
                Text(headline).font(Theme.display(.title2)).contentTransition(.numericText())
                Text(detail).font(.subheadline).opacity(0.9)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .headerStyle()
    }

    private var progress: Double {
        model.isScanning || model.canCarryOn ? Double(model.scanned) / Double(max(model.total, 1)) : 1
    }

    private var headline: String {
        if model.references.isEmpty { return "Who are you looking for?" }
        if model.isScanning { return "\(model.scanned.formatted()) of \(model.total.formatted()) checked" }
        if model.canCarryOn { return "Paused at \(model.scanned.formatted()) of \(model.total.formatted())" }
        if model.total > 0 { return model.likely.isEmpty ? (model.vaultIDs.isEmpty && model.hidingIDs.isEmpty ? "No matches found" : "No likely matches left") : "Found \(model.likely.count.formatted()) likely \(model.likely.count == 1 ? "match" : "matches")" }
        return "Ready to scan"
    }

    private var detail: String {
        if model.references.isEmpty { return "Pick 3–5 clear photos of them. Lasso finds the rest." }
        if model.isScanning {
            if model.isWaiting, model.useICloud { return "Waiting for iCloud. Slow ones get skipped." }
            return model.canLeave ? "You can leave Lasso while it scans." : "Keep Lasso open. If you leave, the scan waits for you."
        }
        if model.canCarryOn { return "Your progress is saved." }
        if model.total > 0 { return "\(model.total.formatted()) checked. Go through the lists below." }
        return model.references.count < 3 ? "Add a few more photos for better results." : "Your photos are never uploaded."
    }

    private var faces: some View {
        ZStack {
            FaceLoop(pull: progress).rope().padding(.horizontal, -20).animation(.easeInOut(duration: 1), value: progress)
            if let first = model.references.first {
                face(first, size: 132)
            } else {
                Pebble(seed: 5).fill(Theme.sun).frame(width: 132, height: 132).overlay { Image(systemName: "person.fill").font(.system(size: 58)).foregroundStyle(Theme.onSun) }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 208)
        .overlay(alignment: .leading) { side(Array(model.references.dropFirst().prefix(2))) }
        .overlay(alignment: .trailing) {
            VStack(spacing: 10) {
                ForEach(Array(model.references.dropFirst(3))) { face($0, size: 54) }
                if !model.references.isEmpty, model.references.count < 5, !model.isScanning {
                    picker {
                        Image(systemName: "plus").font(.title3.bold()).frame(width: 54, height: 54)
                            .overlay { Circle().strokeBorder(Theme.ink.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [5, 4])) }
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("Add more photos")
                }
            }
            .frame(width: 72)
        }
    }

    private func side(_ references: [Reference]) -> some View {
        VStack(spacing: 10) { ForEach(references) { face($0, size: 54) } }.frame(width: 72)
    }

    private func face(_ reference: Reference, size: CGFloat) -> some View {
        let isOdd = model.oddReferences.contains(reference.id)
        return Menu {
            Button("Remove this photo", systemImage: "trash", role: .destructive) { changePhotos { model.removeReference(reference) } }
        } label: {
            Image(uiImage: reference.face).resizable().scaledToFill()
                .frame(width: size, height: size).clipShape(Pebble(seed: size > 100 ? 5 : 3))
                .opacity(isOdd ? 0.45 : 1)
                .overlay(alignment: .topTrailing) {
                    if isOdd { Image(systemName: "exclamationmark.circle.fill").font(.title3).foregroundStyle(.white, .red) }
                }
        }
        .disabled(model.isScanning)
        .accessibilityLabel(isOdd ? "Photo that looks like someone else" : "Photo of them")
    }

    private func picker(@ViewBuilder label: () -> some View) -> some View {
        PhotosPicker(selection: $picks, maxSelectionCount: max(1, 5 - model.references.count), matching: .images,
                     photoLibrary: .shared(), label: label)
    }

    @ViewBuilder private var actions: some View {
        if model.references.isEmpty {
            picker { Text("Choose photos") }.buttonStyle(BigButton(kind: .onHeader))
        } else if model.isScanning {
            Button("Stop and keep results") { model.stopScan() }.buttonStyle(BigButton(kind: .onHeader))
        } else if model.canCarryOn {
            HStack(spacing: 10) {
                Button("Carry on") { model.carryOn() }.buttonStyle(BigButton(kind: .onHeader))
                scanAgain
            }
        } else if model.total > 0 {
            scanAgain
        } else {
            Button("Start scanning") { model.startScan() }.buttonStyle(BigButton(kind: .onHeader))
        }
    }

    private var scanAgain: some View {
        Button { model.startScan() } label: {
            Label("Scan again", systemImage: "arrow.clockwise").font(.system(.body, weight: .heavy))
                .foregroundStyle(Theme.ink).frame(maxWidth: .infinity, minHeight: 52)
                .overlay { Capsule().strokeBorder(Theme.ink.opacity(0.7), lineWidth: 2) }.contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Below the hero

    private var optionsRow: some View {
        Button { showOptions = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "slider.horizontal.3").font(.title3.bold()).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("What to scan").font(.system(.headline, weight: .heavy))
                    Text(summary).font(.subheadline).foregroundStyle(Theme.quiet)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.quiet)
            }
            .multilineTextAlignment(.leading)
            .cardStyle()
        }
        .buttonStyle(.plain)
    }

    private var summary: String {
        let kind = model.includeVideos ? "photos and videos" : "photos"
        let amount = if model.onePeriod {
            "All \(kind), " + (min(model.periodStart, model.periodEnd)..<max(model.periodStart, model.periodEnd)).formatted(date: .abbreviated, time: .omitted)
        } else { "\(model.scanLimit.formatted()) \(kind)" }
        return amount + (model.useICloud ? ", with iCloud" : "")
    }

    @ViewBuilder private var notes: some View {
        let lines = [
            model.oddReferences.isEmpty ? nil : "The faded face looks like someone else, so it won't be used. Tap it to remove it.",
            !model.isScanning && model.needsNewScan > 0 ? "This scan is from an older version. Scan again and Lasso can also use clothes, hair and places. Your ticks are kept." : nil,
            !model.isScanning && model.skippedInCloud > 0 ? "\(model.skippedInCloud.of("item")) \(model.useICloud ? "couldn't be downloaded from iCloud. Scan again on Wi-Fi to retry." : "skipped, because the full version is only in iCloud.")" : nil,
            !model.isScanning && model.failed > 0 ? "\(model.failed.of("item")) couldn't be opened." : nil,
        ].compactMap { $0 }
        if let message = model.referenceMessage, !model.isScanning {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.accent)
                Text(message).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { withAnimation { model.referenceMessage = nil } } label: { RoundIcon(name: "xmark") }.padding(-8).accessibilityLabel("Dismiss")
            }
            .font(.subheadline)
            .cardStyle()
        }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(lines, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "info.circle.fill").foregroundStyle(Theme.accent)
                        Text(line)
                    }
                }
            }
            .font(.subheadline)
            .cardStyle()
        }
    }

    private var quickCheck: some View {
        Button { check = QuickCheck(faces: model.checkFaces) } label: {
            HStack(spacing: 14) {
                Image(systemName: "questionmark").font(.title2.weight(.heavy)).frame(width: 50, height: 50)
                    .background { Rope(width: 5, color: Theme.onSun, stitch: Theme.sun) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Is this them?").font(Theme.display(.title3))
                    Text("Answer \(model.checkFaces.count.of("quick question")) and Lasso will find more").font(.subheadline).opacity(0.85)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold())
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(Theme.onSun)
            .padding(18)
            .background(Theme.sun, in: RoundedRectangle(cornerRadius: 28))
        }
        .buttonStyle(.plain)
    }

    private var results: some View {
        VStack(spacing: 0) {
            RopeStretch(way: .start, height: 60)
            ForEach(Array([ReviewList.likely, .check, .others, .noFace].enumerated()), id: \.element) { index, list in
                ResultRow(list: list, isLeft: !index.isMultiple(of: 2), seed: index + 4)
            }
            RopeStretch(way: .off, height: 64)
        }
    }
}

/// Everything ticked in all four lists, dealt with in one go.
private struct HideEverything: View {
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(Cleaner.self) private var cleaner

    var body: some View {
        let lists = [model.likely, model.toCheck, model.others, model.noFace]
        let ticked = model.ticked(in: lists), count = lists.count { !model.ticked(in: [$0]).isEmpty }
        if !ticked.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Everything you've ticked").font(Theme.display(.title3))
                    Text(count == 1 ? "Tick more in any list and they'll be added here." : "From \(count) lists, photos and videos together.").font(.subheadline).foregroundStyle(Theme.quiet)
                }
                ActionBar(ticked: ticked, asksFirst: true, showsCopying: false, copies: ticked.count - lists.joined().count { model.selected.contains($0.assetID) }, delete: {
                    model.forget(deleted: await cleaner.delete($0))
                    await library.load()
                }) { model.hide($0, into: $1) }
            }
            .cardStyle()
        }
    }
}

/// One list of results, with a photo from it held in the rope.
private struct ResultRow: View {
    let list: ReviewList
    let isLeft: Bool
    let seed: Int
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = list.items(in: model)
        NavigationLink { ReviewView(list: list) } label: {
            RopeRow(isLeft: isLeft, title: list.title, detail: detail, number: items.count, seed: seed) {
                if let first = items.first { AssetThumbnail(assetID: first.assetID, still: model.still(for: first), side: 600) } else {
                    Theme.card.overlay { Image(systemName: "photo").font(.title.bold()).foregroundStyle(Theme.quiet) }
                }
            }
            .accessibilityLabel("\(list.title), \(items.count)")
        }
        .buttonStyle(.plain)
    }

    private var detail: String {
        switch list {
        case .likely: "Ticked for you"
        case .check: "Have a look"
        case .others: "Someone else"
        case .noFace: "From behind, or scenery"
        }
    }
}

private struct ScanOptions: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("What to scan").font(Theme.display(.title)).padding(.top, 28).padding(.bottom, 4)
                Pills(options: [(false, "Nearest photos"), (true, "One period")], selection: $model.onePeriod)
                VStack(spacing: 16) {
                    if model.onePeriod {
                        DatePicker("From", selection: $model.periodStart, in: ...Date.now, displayedComponents: .date)
                        DatePicker("To", selection: $model.periodEnd, in: ...Date.now, displayedComponents: .date)
                    } else {
                        Stepper(value: $model.scanLimit, in: 200...10000, step: 200) {
                            Text("\(model.scanLimit.formatted()) \(model.includeVideos ? "items" : "photos")").font(Theme.display(.title2)).contentTransition(.numericText())
                        }
                        Text("Starts around the dates of the photos you picked, then works outwards.")
                            .font(.footnote).foregroundStyle(Theme.quiet).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .cardStyle()
                VStack(alignment: .leading, spacing: 14) {
                    option("Videos", "Checks up to \(VideoFrames.most) moments in each, so someone on screen briefly can be missed.", $model.includeVideos)
                    Divider()
                    option("iCloud", "Downloads photos that aren't on your phone, so use Wi-Fi.", $model.useICloud)
                }
                .cardStyle()
                Label("Matching happens on this phone. Your photos are never uploaded, and your scan is saved only here.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(Theme.quiet).padding(.horizontal, 6)
                Button("Done") { dismiss() }.buttonStyle(BigButton()).padding(.top, 6)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .tint(Theme.accent)
        .groundStyle()
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func option(_ title: String, _ detail: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(.headline, weight: .heavy))
                Text(detail).font(.footnote).foregroundStyle(Theme.quiet)
            }
        }
    }
}

/// A row of choices, one of them picked.
struct Pills<Value: Hashable>: View {
    let options: [(value: Value, name: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 8) {
            ForEach(options, id: \.value) { option in
                let isOn = option.value == selection
                Button { withAnimation(.snappy) { selection = option.value } } label: {
                    Text(option.name).font(.system(.subheadline, weight: .heavy))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(isOn ? Theme.onBrand : Theme.ink)
                        .background(isOn ? Theme.brand : Theme.card, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

private struct ScoreCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let score = model.score
        VStack(alignment: .leading, spacing: 12) {
            Text(model.reviewed ? "How Lasso did" : "Finished checking?").font(Theme.display(.title3))
            if model.reviewed {
                HStack(spacing: 10) {
                    stat(score.found, "found"); stat(score.missed, "missed"); stat(score.wrong, "wrong")
                }
                Text("\(score.total.of("item")) had them in. Missed are ones you had to tick yourself. Wrong are ones you unticked.")
                    .font(.footnote).foregroundStyle(Theme.quiet)
            } else {
                Text("Once you've ticked the ones Lasso missed and unticked the wrong ones, tap below. It will learn from the ones you left too.")
                    .font(.subheadline).foregroundStyle(Theme.quiet)
                Button("I've checked every list") { withAnimation { model.finishReview() } }.buttonStyle(BigButton(kind: .soft))
            }
        }
        .cardStyle()
    }

    private func stat(_ number: Int, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(number.formatted()).font(Theme.display(.title)).foregroundStyle(Theme.accent)
            Text(name).font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
