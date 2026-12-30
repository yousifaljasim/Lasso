import SwiftUI

/// Everywhere you've taken photos, by country, with a search and a short stretch of road at the top.
struct PlacesPage: View {
    /// Scrolls the page to a country.
    let jump: (String) -> Void
    let open: (String, [Library.Item]) -> Void
    @Environment(Library.self) private var library
    @State private var search = ""
    @State private var expanded: Set<String> = []
    private let clock: CGFloat = 74
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    var body: some View {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines), all = library.countries
        let shown = words.isEmpty ? all : all.compactMap { $0.matching(words) }
        VStack(alignment: .leading, spacing: 18) {
            SearchField(text: $search, prompt: "Search places")
            if words.isEmpty {
                if let last = library.journey.first { RoadStrip(place: last) { open(last.city, last.items) } }
                if all.count > 1 { chips(all) }
            }
            // Each one starts well above its name, so jumping to it leaves the name clear of the clock.
            VStack(alignment: .leading, spacing: 22 - clock) {
                ForEach(shown) { country in section(country, isSearching: !words.isEmpty, few: all.count > 1 ? 6 : 15).padding(.top, clock) }
            }
            .padding(.top, -clock)
            if shown.isEmpty { ContentUnavailableView.search(text: words) }
        }
    }

    private func chips(_ countries: [Library.Country]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(countries, id: \.name) { country in // not the sections' ids, or jumping would scroll this row
                    Button { withAnimation { jump(country.id) } } label: {
                        Text(country.name).font(.system(.subheadline, weight: .heavy)).padding(.horizontal, 16).frame(minHeight: 44)
                            .background(Theme.card, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Goes to this country")
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -16)
    }

    private func section(_ country: Library.Country, isSearching: Bool, few: Int) -> some View {
        let isLong = !isSearching && country.places.count > few, isOpen = expanded.contains(country.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                if let landmark = Landmark(country: country) { LandmarkIcon(landmark: landmark, size: 38) }
                Text(country.name).font(Theme.display(.title3)).accessibilityAddTraits(.isHeader)
                Text(country.places.count.of("place")).font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet)
                Spacer(minLength: 0)
                if isLong {
                    Button(isOpen ? "Show fewer" : "Show all") {
                        withAnimation { if isOpen { expanded.remove(country.id) } else { expanded.insert(country.id) } }
                    }
                    .font(.subheadline.bold()).tint(Theme.accent).fixedSize()
                    .accessibilityLabel("\(isOpen ? "Show fewer" : "Show all") in \(country.name)")
                }
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(isLong && !isOpen ? Array(country.places.prefix(few)) : country.places) { place in
                    Button { open(place.city, place.items) } label: { PlaceTile(place: place) }.buttonStyle(.plain)
                }
            }
        }
    }
}

struct SearchField: View {
    @Binding var text: String
    let prompt: String
    @FocusState private var isTyping: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.headline).foregroundStyle(Theme.quiet)
            TextField(prompt, text: $text)
                .font(.system(.body, weight: .semibold)).autocorrectionDisabled().submitLabel(.search).focused($isTyping)
            if !text.isEmpty {
                Button { text = ""; isTyping = false } label: {
                    Image(systemName: "xmark.circle.fill").font(.title3).foregroundStyle(Theme.quiet).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 16).padding(.trailing, text.isEmpty ? 16 : 4).frame(minHeight: 50)
        .background(Theme.card, in: Capsule())
        .contentShape(Capsule())
        .onTapGesture { isTyping = true }
    }
}

private struct PlaceTile: View {
    let place: Library.Group

    var body: some View {
        Theme.quiet.opacity(0.2)
            .aspectRatio(1, contentMode: .fit)
            .overlay { AssetThumbnail(assetID: place.items[0].id, side: 400) }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: UnitPoint(x: 0.5, y: 0.35), endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(place.city).font(.system(.subheadline, weight: .heavy)).lineLimit(2).minimumScaleFactor(0.75)
                    Text(place.items.count.formatted()).font(.caption.weight(.semibold)).opacity(0.9)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .foregroundStyle(.white).multilineTextAlignment(.leading).padding(9)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
            .accessibilityElement()
            .accessibilityLabel("\(place.city), \(place.items.count.of("item"))")
            .accessibilityAddTraits(.isButton)
    }
}

/// A car driving through the last place you took a photo.
private struct RoadStrip: View {
    let place: Library.Group
    let open: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false
    @State private var isSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
    private let height: CGFloat = 140, road: CGFloat = 30

    var body: some View {
        let scenery = library.scenery[place.name] ?? .fields, isMoving = isShown && !reduceMotion && !isSaving
        Button(action: open) {
            Theme.card
                .frame(height: height)
                .overlay(alignment: .top) {
                    SceneryView(scenery: scenery, side: 1, seed: 1, isMoving: isMoving, landmark: Landmark(city: place.city)).frame(height: 450).offset(y: -8)
                        .id(scenery).transition(.opacity)
                }
                .overlay(alignment: .bottom) { drive(isMoving) }
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Last stop").font(.caption.weight(.semibold)).foregroundStyle(Theme.quiet)
                        Text(place.city).font(.system(.headline, weight: .heavy)).lineLimit(1)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
                    .padding(10)
                }
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.ink)
        .animation(.easeInOut(duration: 0.8), value: scenery)
        .contextMenu {
            Picker("Scenery", selection: Binding(get: { scenery }, set: { library.setScenery($0, for: place.name) })) {
                ForEach(Scenery.allCases) { Text($0.name).tag($0) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Last stop, \(place.city), \(place.items.count.of("item"))")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            isSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .task(id: place.name) { await library.findScenery(for: place) }
    }

    /// The car crosses in 9 seconds, then comes round again.
    private func drive(_ isMoving: Bool) -> some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isMoving)) { time in
            let part = isMoving ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 9) / 9 : 0.6
            GeometryReader { space in
                Theme.line
                Path { $0.move(to: CGPoint(x: 0, y: road / 2)); $0.addLine(to: CGPoint(x: space.size.width, y: road / 2)) }
                    .stroke(Theme.ground, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [18, 12]))
                Car().scaleEffect(0.85).rotationEffect(.degrees(-90)).position(x: -30 + (space.size.width + 60) * part, y: road / 2)
            }
        }
        .frame(height: road)
        .padding(.bottom, 9)
    }
}

/// Seen from above, facing down the page.
private struct Car: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8).fill(Theme.sun)
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.onSun, lineWidth: 2) }
            .overlay(alignment: .bottom) { RoundedRectangle(cornerRadius: 3).fill(Theme.onSun).frame(width: 15, height: 7).padding(.bottom, 9) }
            .overlay(alignment: .top) { RoundedRectangle(cornerRadius: 2).fill(Theme.onSun).frame(width: 13, height: 4).padding(.top, 6) }
            .frame(width: 23, height: 40)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
