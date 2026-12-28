import SwiftUI

/// Everything on the phone at a glance, and what's worth clearing.
struct HomeView: View {
    @Binding var tab: Tabs
    @Environment(Cleaner.self) private var cleaner
    @Environment(FileCleaner.self) private var files
    @State private var space = Space.now()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    Hero(space: space)
                    if cleaner.noAccess { NoAccess().padding(.horizontal, 16).padding(.bottom, 10) } else { rows }
                    VStack(alignment: .leading, spacing: 14) {
                        if cleaner.unread > 0, !cleaner.isChecking {
                            Text("\(cleaner.unread.of("photo")) couldn't be checked, because the picture is only in iCloud.")
                                .font(.footnote).foregroundStyle(Theme.quiet)
                        }
                        Text("Your files").font(Theme.display(.title2)).padding(.top, 6)
                        filesCard
                        if cleaner.cleared + files.cleared > 0 { clearedCard }
                        if cleaner.keptCount > 0 {
                            Button("Show the \(cleaner.keptCount.formatted()) I chose to keep again") { cleaner.forgetKept() }
                                .font(.subheadline.bold()).tint(Theme.accent).frame(maxWidth: .infinity, minHeight: 44)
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
            .navigationTitle("Home")
            .onAppear { space = .now() }
            .onChange(of: cleaner.cleared + files.cleared) { space = .now() }
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(Cleaner.Category.allCases.enumerated()), id: \.element) { index, category in
                CategoryRow(category: category, isLeft: !index.isMultiple(of: 2), seed: index + 2)
            }
            RopeStretch(way: .off, height: 70)
        }
        .padding(.horizontal, 14)
    }

    private var filesCard: some View {
        Button { tab = .files } label: {
            HStack(spacing: 14) {
                Image(systemName: "folder.fill").font(.title2).foregroundStyle(Theme.accent).frame(width: 50, height: 50)
                    .background(Theme.accent.opacity(0.13), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(files.folders.isEmpty ? "Add a folder" : "\(files.files.count.of("file")), \(files.bytes.asSize)")
                        .font(.system(.headline, weight: .heavy))
                    Text(files.folders.isEmpty ? "Find big, old and duplicate files in places like Downloads" : files.folders.map(\.name).joined(separator: ", "))
                        .font(.subheadline).foregroundStyle(Theme.quiet).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.quiet)
            }
            .multilineTextAlignment(.leading)
            .cardStyle(padding: 14)
        }
        .buttonStyle(.plain)
    }

    private var clearedText: String {
        let bytes = cleaner.clearedBytes + files.clearedBytes
        return (bytes > 0 ? bytes.asSize : (cleaner.cleared + files.cleared).formatted()) + " cleared so far"
    }

    private var clearedCard: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark.circle.fill").font(.title.bold()).foregroundStyle(Theme.onSun)
            VStack(alignment: .leading, spacing: 2) {
                Text(clearedText).font(Theme.display(.title3))
                Text("Your iPhone gets the space back once Recently Deleted is emptied, which takes up to 30 days.").font(.footnote).opacity(0.85)
            }
        }
        .foregroundStyle(Theme.onSun)
        .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.sun, in: RoundedRectangle(cornerRadius: 28))
    }

    struct Space {
        var free = 0, total = 1
        var used: Double { 1 - Double(free) / Double(max(total, 1)) }
        static func now() -> Space {
            let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            return Space(free: Int(values?.volumeAvailableCapacityForImportantUsage ?? 0), total: values?.volumeTotalCapacity ?? 1)
        }
    }
}

/// Kept apart from the rest of the page, so the count going up during a check only redraws this.
private struct Hero: View {
    let space: HomeView.Space
    @Environment(Cleaner.self) private var cleaner
    @Environment(FileCleaner.self) private var files

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Lasso").font(Theme.display(.largeTitle))
                Text("\(cleaner.photoCount.of("photo")), \(cleaner.videoCount.of("video")), \(files.files.count.of("file"))")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.quiet).contentTransition(.numericText())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .headerStyle()
            VStack(spacing: -2) {
                Text(space.free.asSize).font(.system(size: 54, weight: .black)).tracking(-2).minimumScaleFactor(0.5).lineLimit(1)
                Text("free of \(space.total.asSize)").font(.system(size: 17, weight: .heavy))
                Text(status).font(.footnote.weight(.semibold)).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.8).padding(.top, 8)
            }
            .foregroundStyle(Theme.onSun)
            .padding(.horizontal, 30)
            .frame(maxWidth: 258).frame(height: 204)
            .dynamicTypeSize(...DynamicTypeSize.xLarge) // it has to fit inside the coil
            .background { Pebble(seed: 5).fill(Theme.sun) }
            .padding(.top, 33)
            .frame(maxWidth: .infinity).frame(height: 300, alignment: .top)
            .background { HeroCoil().rope() }
            .accessibilityElement(children: .combine)
        }
    }

    private var status: String {
        if cleaner.noAccess { return "Waiting for your photos" }
        if cleaner.isChecking, cleaner.toCheck > 0 { return "Checking \(cleaner.checked.formatted()) of \(cleaner.toCheck.formatted())\nKeep Lasso open" }
        if !cleaner.hasChecked { return "Looking through your library" }
        if cleaner.bytes == 0 { return "See what's worth clearing below" }
        return "Photos and videos add up to \(cleaner.bytes.asSize), less if some are in iCloud"
    }
}

/// Something worth clearing, held in the rope. An empty one has nothing in the loop but a tick.
private struct CategoryRow: View {
    let category: Cleaner.Category
    let isLeft: Bool
    let seed: Int
    @Environment(Cleaner.self) private var cleaner

    var body: some View {
        if let summary = cleaner.summaries[category] {
            NavigationLink {
                if category == .lookalikes { MatchesView() } else { CleanList(category: category) }
            } label: {
                RopeRow(isLeft: isLeft, title: category.rawValue, detail: [summary.count.of("item"), summary.bytes > 0 ? summary.bytes.asSize : nil].compactMap { $0 }.joined(separator: ", "), seed: seed) {
                    AssetThumbnail(assetID: summary.cover, side: 600)
                }
            }
            .buttonStyle(.plain)
        } else {
            RopeRow(isLeft: isLeft, title: category.rawValue, detail: cleaner.hasChecked ? "All clear" : "Checking", seed: seed) {
                Theme.card.overlay {
                    if cleaner.hasChecked { Image(systemName: "checkmark").font(.system(size: 34, weight: .black)).foregroundStyle(Theme.line) } else { ProgressView() }
                }
            }
            .accessibilityRemoveTraits(.isButton)
        }
    }
}
