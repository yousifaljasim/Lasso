import SwiftUI

/// The places you've been as one long road, most recent first, with a car that drives it as you scroll.
struct RoadPage: View {
    let open: (String, [Library.Item]) -> Void
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isShown = false
    @State private var isSaving = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let stops = library.journey
        LazyVStack(spacing: 0) {
            ForEach(Array(stops.enumerated()), id: \.element.id) { index, place in
                Stop(place: place, index: index, isMoving: isShown && !reduceMotion && !isSaving, open: open)
            }
            RoadEnd(index: stops.count)
        }
        .overlay(alignment: .topLeading) { Car().modifier(Driving(stops: stops.count)) }
        .padding(.top, SceneryView.rise)
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: DispatchQueue.main)) { _ in
            isSaving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

/// Where the road is. It's one long S-bend, so each stop's piece meets the next exactly.
private enum Road {
    static let stop: CGFloat = 360
    static let width: CGFloat = 38
    static let swing: CGFloat = 0.29
    static let car = CGSize(width: 23, height: 40)

    /// Across, for a distance down from the first stop.
    static func x(_ y: CGFloat, _ width: CGFloat) -> CGFloat { width * (0.5 - swing * sin(.pi * y / stop)) }
    static func slope(_ y: CGFloat, _ width: CGFloat) -> CGFloat { -width * swing * .pi / stop * cos(.pi * y / stop) }

    static func path(from: CGFloat, to: CGFloat, width: CGFloat) -> Path {
        Path { path in
            path.move(to: CGPoint(x: x(from, width), y: from))
            for y in stride(from: from + 6, through: to, by: 6) { path.addLine(to: CGPoint(x: x(y, width), y: y)) }
        }
    }

    /// One stop's piece, with lane markings that line up with the pieces either side.
    static func draw(_ canvas: inout GraphicsContext, index: Int, from: CGFloat, to: CGFloat, width: CGFloat) {
        let top = CGFloat(index) * stop
        canvas.translateBy(x: 0, y: -top)
        canvas.stroke(path(from: top + from, to: top + to, width: width), with: .color(Theme.line), lineWidth: Road.width)
        for y in stride(from: top + from, to: top + to, by: 30) {
            canvas.stroke(path(from: y + 6, to: y + 24, width: width), with: .color(Theme.ground), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        }
    }
}

private struct Stop: View {
    let place: Library.Group
    let index: Int
    let isMoving: Bool
    let open: (String, [Library.Item]) -> Void
    @Environment(Library.self) private var library

    var body: some View {
        let isRight = index.isMultiple(of: 2), scenery = library.scenery[place.name] ?? .fields
        let parts = place.name.components(separatedBy: ", ")
        GeometryReader { space in
            let width = space.size.width * 0.53
            Button { open(parts[0], place.items) } label: { sign(parts).frame(width: width) }
                .buttonStyle(.plain)
                .accessibilityElement()
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(([place.name, place.items.count.of("item")]).joined(separator: ", "))
                .contextMenu {
                    Picker("Scenery", selection: Binding(get: { scenery }, set: { library.setScenery($0, for: place.name) })) {
                        ForEach(Scenery.allCases) { Text($0.name).tag($0) }
                    }
                }
                .rotationEffect(.degrees(isRight ? 1.5 : -1.5))
                .position(x: space.size.width * (isRight ? 0.7 : 0.3), y: Road.stop / 2 + 8)
        }
        .frame(height: Road.stop)
        .background {
            ZStack {
                SceneryView(scenery: scenery, side: isRight ? 1 : -1, seed: index + 1, isMoving: isMoving)
                    .id(scenery).transition(.opacity)
                Canvas { canvas, size in
                    canvas.translateBy(x: 0, y: SceneryView.rise)
                    if index == 0 { // Nothing above, so the road comes into view over the hill.
                        for y in stride(from: CGFloat(0), through: -46, by: -1) {
                            canvas.stroke(Road.path(from: y - 6, to: y + 2, width: size.width), with: .color(Theme.line),
                                          style: StrokeStyle(lineWidth: Road.width * pow(1 + y / 48, 1.3), lineCap: .round))
                        }
                    }
                    Road.draw(&canvas, index: index, from: index == 0 ? 0 : -SceneryView.rise, to: Road.stop, width: size.width)
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.top, -SceneryView.rise)
            .animation(.easeInOut(duration: 0.8), value: scenery)
        }
        .task(id: place.name) { await library.findScenery(for: place) }
    }

    /// The photo on a roadside sign.
    private func sign(_ parts: [String]) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                AssetThumbnail(assetID: place.items[0].id, side: 600).frame(height: 126).clipShape(RoundedRectangle(cornerRadius: 13)).padding(.bottom, 6)
                Text(parts[0]).font(Theme.display(.title3)).lineLimit(1).minimumScaleFactor(0.55)
                Text([parts.count > 1 ? parts.last : nil, place.items.count.of("item")].compactMap { $0 }.joined(separator: ", "))
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.quiet).lineLimit(1).minimumScaleFactor(0.7)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .padding(9)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.16), radius: 8, y: 3)
            HStack(spacing: 80) { ForEach(0..<2, id: \.self) { _ in Theme.line.frame(width: 7, height: 20) } }
        }
        .foregroundStyle(Theme.ink)
        .contentShape(Rectangle())
    }
}

/// The road goes over one last hill and off the page.
private struct RoadEnd: View {
    let index: Int

    var body: some View {
        Canvas { canvas, size in
            let rise = SceneryView.rise, w = size.width, way: CGFloat = index.isMultiple(of: 2) ? -1 : 1
            canvas.translateBy(x: 0, y: rise)
            var hill = Path()
            hill.move(to: CGPoint(x: 0, y: size.height))
            for x in stride(from: CGFloat(0), through: w + 8, by: 8) { hill.addLine(to: CGPoint(x: x, y: -34 + sin(x / w * 2 * .pi) * 12)) }
            hill.addLine(to: CGPoint(x: w + 8, y: size.height))
            canvas.fill(hill, with: .color(Theme.ground))
            var bend = Path()
            bend.move(to: CGPoint(x: w / 2 - way * 3, y: -3))
            bend.addQuadCurve(to: CGPoint(x: w / 2 + way * (w / 2 + 40), y: 56), control: CGPoint(x: w / 2 + way * 52, y: 53))
            canvas.stroke(bend, with: .color(Theme.line), lineWidth: Road.width)
            canvas.stroke(bend, with: .color(Theme.ground), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [18, 12], dashPhase: -8))
            Road.draw(&canvas, index: index, from: -rise, to: 0, width: w)
        }
        .padding(.top, -SceneryView.rise)
        .frame(height: 90)
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Seen from above, facing down the page.
private struct Car: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 8).fill(Theme.sun)
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.onSun, lineWidth: 2) }
            .overlay(alignment: .bottom) { RoundedRectangle(cornerRadius: 3).fill(Theme.onSun).frame(width: 15, height: 7).padding(.bottom, 9) }
            .overlay(alignment: .top) { RoundedRectangle(cornerRadius: 2).fill(Theme.onSun).frame(width: 13, height: 4).padding(.top, 6) }
            .frame(width: Road.car.width, height: Road.car.height)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Moves the car along the road to match how far you've scrolled.
private struct Driving: ViewModifier {
    let stops: Int

    func body(content: Content) -> some View {
        let length = CGFloat(stops) * Road.stop
        content.visualEffect { car, space in
            let seen = space.bounds(of: .scrollView) ?? .zero
            // Drives a little faster than the page, so it gets from the first stop to the last.
            let part = min(1, max(0, seen.minY / max(1, length - seen.height)))
            let y = min(length - 20, max(34, seen.minY + seen.height * (0.42 + 0.3 * part)))
            return car
                .rotationEffect(.radians(-atan(Double(Road.slope(y, seen.width)))))
                .offset(x: Road.x(y, seen.width) - Road.car.width / 2, y: y - Road.car.height / 2)
        }
    }
}
