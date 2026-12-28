import SwiftUI

/// Checks Lasso's results against an album, such as one filled from the People album in Apple's
/// Photos app, which apps can't read. You only look at the photos the two disagree on.
struct CompareView: View {
    @State private var albums: [Albums.Album]?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("First, in the Photos app").font(Theme.display(.title3))
                    Text("1. Open People & Pets and tap them.\n2. Select all their photos.\n3. Add them to a new album.\n4. Come back here and pick that album.")
                        .font(.subheadline).foregroundStyle(Theme.quiet)
                }
                .cardStyle()
                Text("Pick the album").font(Theme.display(.title2)).padding(.top, 6)
                if let albums {
                    if albums.isEmpty { Text("You don't have any albums yet.").foregroundStyle(Theme.quiet) }
                    ForEach(albums) { album in
                        NavigationLink { CompareResult(album: album) } label: {
                            HStack {
                                Text(album.name).font(.system(.headline, weight: .heavy))
                                Spacer()
                                Text(album.count.formatted()).foregroundStyle(Theme.quiet)
                                Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(Theme.quiet)
                            }
                            .cardStyle(padding: 16)
                        }
                        .buttonStyle(.plain)
                    }
                } else { ProgressView().frame(maxWidth: .infinity).padding() }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle("Compare with Photos")
        .navigationBarTitleDisplayMode(.inline)
        .task { albums = await Task.detached { Albums.all() }.value }
    }
}

/// How the two did. Only counts photos Lasso has scanned, so neither is marked down for the rest.
struct Comparison {
    let both: [String]
    let lassoOnly: [String]
    let appleOnly: [String]
    /// In the album, but not in the scan.
    let notScanned: Int

    init(lasso: [String], scanned: [String], album: Set<String>) {
        let mine = Set(lasso)
        both = lasso.filter(album.contains)
        lassoOnly = lasso.filter { !album.contains($0) }
        appleOnly = scanned.filter { album.contains($0) && !mine.contains($0) }
        notScanned = album.subtracting(scanned).count
    }

    struct Side { let right: Int, wrong: Int, share: Double }

    /// `wrong` is the ones you've ticked as not them. Ones both picked are taken as right.
    func score(wrong: Set<String>) -> (lasso: Side, apple: Side) {
        let mine = lassoOnly.count { !wrong.contains($0) }, theirs = appleOnly.count { !wrong.contains($0) }
        let real = Double(max(both.count + mine + theirs, 1))
        return (Side(right: both.count + mine, wrong: lassoOnly.count - mine, share: Double(both.count + mine) / real),
                Side(right: both.count + theirs, wrong: appleOnly.count - theirs, share: Double(both.count + theirs) / real))
    }
}

private struct CompareResult: View {
    let album: Albums.Album
    @Environment(AppModel.self) private var model
    @State private var result: Comparison?
    @State private var wrong: Set<String> = []
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]
    private var key: String { "compareWrong-" + album.id }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let result {
                    summary(result)
                    section("Only Lasso found", result.lassoOnly)
                    section("Only Apple found", result.appleOnly)
                } else { ProgressView().frame(maxWidth: .infinity).padding(40) }
            }
            .padding()
        }
        .groundStyle()
        .navigationTitle(album.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard result == nil else { return }
            wrong = Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
            let id = album.id
            let inside = await Task.detached { Albums.ids(in: id) }.value
            result = Comparison(lasso: model.likely.map(\.assetID), scanned: model.scored.map(\.assetID), album: inside)
        }
        .onChange(of: wrong) { UserDefaults.standard.set(Array(wrong), forKey: key) }
    }

    private func summary(_ result: Comparison) -> some View {
        let score = result.score(wrong: wrong)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) { side("Lasso", score.lasso); side("Apple", score.apple) }
            Text("Both found \(result.both.count.formatted()). Tick any below that aren't them, and the scores update.")
                .font(.subheadline)
            Text(notes(result)).font(.footnote).foregroundStyle(Theme.quiet)
        }
        .cardStyle()
    }

    private func notes(_ result: Comparison) -> String {
        var out = ["Photos they both missed aren't counted, so the real scores may be lower."]
        if result.notScanned > 0 { out.append("\(result.notScanned.formatted()) in the album weren't in Lasso's scan, so they're left out.") }
        if model.hasBeenTaught { out.append("Your corrections helped Lasso here, so this isn't its score on a fresh scan.") }
        return out.joined(separator: " ")
    }

    private func side(_ name: String, _ score: Comparison.Side) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(.subheadline, weight: .heavy)).foregroundStyle(Theme.quiet)
            Text(score.share.formatted(.percent.precision(.fractionLength(0)))).font(Theme.display(.largeTitle))
            Text("\(score.right.formatted()) right, \(score.wrong.formatted()) wrong").font(.footnote.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func section(_ title: String, _ ids: [String]) -> some View {
        Text("\(title): \(ids.count.formatted())").font(Theme.display(.title3)).padding(.top, 6)
        if !ids.isEmpty {
            TickHeader(hint: "Tick any that aren't them. Hold to look closer.", ids: ids, ticked: $wrong)
            LazyVGrid(columns: columns, spacing: 6) { ForEach(ids, id: \.self) { TickCell(id: $0, ticked: $wrong) } }
        }
    }
}
