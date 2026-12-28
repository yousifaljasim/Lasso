import SwiftUI

// The idea behind the whole look: one rope runs through the app and loops around what matters.

/// A smooth curve through points. `start` and `end` are how far it leans sideways at each end, so
/// that pieces of rope drawn separately line up exactly. A closed one ends where it began.
func ropePath(_ points: [CGPoint], start: CGFloat? = nil, end: CGFloat? = nil, closed: Bool = false) -> Path {
    var path = Path()
    guard let first = points.first, points.count > 2 else { return path }
    let last = points.count - 1
    func at(_ i: Int) -> CGPoint {
        if closed { return points[(i + last) % last] }
        return points[min(max(i, 0), last)]
    }
    // Joined ends run on a little, so two pieces meeting at an angle leave no notch.
    if let start {
        path.move(to: CGPoint(x: first.x - start * 3, y: first.y - 3))
        path.addLine(to: first)
    } else { path.move(to: first) }
    for i in 0..<last {
        let a = at(i - 1), b = points[i], c = points[i + 1], d = at(i + 2)
        // Weighted by distance, so a long stretch meeting a tight loop doesn't pinch.
        let ab = hypot(b.x - a.x, b.y - a.y), bc = max(hypot(c.x - b.x, c.y - b.y), 0.01), cd = hypot(d.x - c.x, d.y - c.y)
        let near = bc / 3 / (ab + bc), far = bc / 3 / (bc + cd)
        var one = CGPoint(x: b.x + (c.x - a.x) * near, y: b.y + (c.y - a.y) * near)
        var two = CGPoint(x: c.x - (d.x - b.x) * far, y: c.y - (d.y - b.y) * far)
        if i == 0, let start { one = CGPoint(x: b.x + start * bc * 0.4, y: b.y + bc * 0.4) }
        if i == last - 1, let end { two = CGPoint(x: c.x - end * bc * 0.4, y: c.y - bc * 0.4) }
        path.addCurve(to: c, control1: one, control2: two)
    }
    if let end { path.addLine(to: CGPoint(x: points[last].x + end * 3, y: points[last].y + 3)) }
    return path
}

/// How far the rope leans where one row meets the next.
private let ropeLean: CGFloat = 0.28

func ropeLoop(_ center: CGPoint, _ rx: CGFloat, _ ry: CGFloat, from: Double, to: Double, spread: CGFloat = 0.05) -> [CGPoint] {
    let steps = max(6, Int(abs(to - from) / 24))
    return (0...steps).map { i in
        let part = Double(i) / Double(steps), angle = (from + (to - from) * part) * .pi / 180
        let size = 1 - spread + 2 * spread * part + 0.012 * sin(angle * 3 + 1)
        return CGPoint(x: center.x + cos(angle) * rx * size, y: center.y + sin(angle) * ry * size)
    }
}

extension Shape {
    /// Draws the shape as rope, with a line of stitches along it.
    func rope(_ width: CGFloat = 13, color: Color = Theme.line, stitch: Color = Theme.ground, cap: CGLineCap = .butt) -> some View {
        ZStack {
            stroke(color, style: StrokeStyle(lineWidth: width, lineCap: cap, lineJoin: .round))
            stroke(stitch.opacity(0.45), style: StrokeStyle(lineWidth: max(1, width * 0.15), lineCap: .round, dash: [width * 0.5, width * 0.75]))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A soft, uneven pebble that pictures are cut to.
struct Pebble: Shape {
    var seed = 1
    func path(in rect: CGRect) -> Path {
        let sizes = (0..<8).map { 1 - 0.09 * CGFloat((seed &* 37 &+ $0 &* 53 &+ seed &* $0 &* 11) % 10) / 10 }
        func at(_ i: Int) -> CGPoint {
            let n = (i % 8 + 8) % 8, angle = Double(n) / 8 * 2 * .pi
            return CGPoint(x: rect.midX + cos(angle) * rect.width / 2 * sizes[n], y: rect.midY + sin(angle) * rect.height / 2 * sizes[n])
        }
        var path = Path()
        path.move(to: at(0))
        for i in 0..<8 {
            let a = at(i - 1), b = at(i), c = at(i + 1), d = at(i + 2)
            // 1/5.2 instead of 1/6 rounds the corners out.
            path.addCurve(to: c, control1: CGPoint(x: b.x + (c.x - a.x) / 5.2, y: b.y + (c.y - a.y) / 5.2),
                          control2: CGPoint(x: c.x - (d.x - b.x) / 5.2, y: c.y - (d.y - b.y) / 5.2))
        }
        path.closeSubpath()
        return path
    }
}

/// One closed loop. With progress, the rest of it is a faint guide.
struct Rope: View {
    var width: CGFloat = 9
    var progress: Double = 1
    var color = Theme.line
    var stitch = Theme.ground

    private struct Loop: Shape {
        func path(in rect: CGRect) -> Path {
            ropePath(ropeLoop(CGPoint(x: rect.midX, y: rect.midY), rect.width / 2, rect.height / 2, from: -90, to: 270, spread: 0), closed: true)
        }
    }

    var body: some View {
        ZStack {
            if progress < 1 { Loop().stroke(color.opacity(0.25), lineWidth: width) }
            Loop().trim(from: 0, to: progress).rope(width, color: color, stitch: stitch, cap: .round)
        }
        .animation(.easeOut, value: progress)
    }
}

// MARK: - The rope running down a page

/// Half the width of a loop, for a row this wide.
private func loopReach(_ width: CGFloat) -> CGFloat { min(width * 0.215, 96) }

/// Comes in at the top centre, loops something on one side, and leaves at the bottom centre, so
/// rows join up into a single rope however many there are.
private struct RowLoop: Shape {
    let isLeft: Bool
    func path(in rect: CGRect) -> Path {
        let mid = rect.midX, side: CGFloat = isLeft ? -1 : 1
        let rx = loopReach(rect.width), ry = rect.height * 0.43
        let center = CGPoint(x: mid + side * (rx + 12), y: rect.midY)
        // It swings in under the picture, goes round, and crosses over itself on the way out.
        let loop = isLeft ? ropeLoop(center, rx, ry, from: 24, to: 336, spread: 0.015) : ropeLoop(center, rx, ry, from: 156, to: -156, spread: 0.015)
        return ropePath([CGPoint(x: mid, y: -0.5)] + loop + [CGPoint(x: mid, y: rect.maxY + 0.5)], start: side * ropeLean, end: -side * ropeLean)
    }
}

/// A picture held in a loop of the rope, with its name on the other side.
struct RopeRow<Picture: View>: View {
    let isLeft: Bool
    let title: String
    let detail: String
    var number: Int?
    var height: CGFloat = 164
    var seed = 1
    @ViewBuilder let picture: Picture

    var body: some View {
        HStack(spacing: 0) {
            if isLeft { loop; label } else { label; loop }
        }
        .frame(height: height)
        .background { RowLoop(isLeft: isLeft).rope() }
        .contentShape(Rectangle())
        .accessibilityElement()
        .accessibilityLabel("\(title), \(detail.replacingOccurrences(of: "\n", with: ", "))")
        .accessibilityAddTraits(.isButton)
    }

    private var loop: some View {
        GeometryReader { half in
            let reach = loopReach(half.size.width * 2)
            picture
                .frame(width: reach * 2 - 20, height: height * 0.86 - 20).clipShape(Pebble(seed: seed))
                .position(x: isLeft ? half.size.width - reach - 12 : reach + 12, y: height / 2)
        }
        .frame(maxWidth: .infinity)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 1) {
            if let number { Text(number.formatted()).font(.system(size: 34, weight: .black)).tracking(-1).contentTransition(.numericText()) }
            Text(title).font(Theme.display(.title3)).lineLimit(3).minimumScaleFactor(0.7)
            Text(detail).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.quiet).lineLimit(2)
        }
        .multilineTextAlignment(.leading)
        .padding(.leading, isLeft ? 24 : 4).padding(.trailing, isLeft ? 0 : 20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The rope carrying on past a heading, or out to the edge at the end of a page.
struct RopeStretch: View {
    enum Way { case start, off }
    let way: Way
    let height: CGFloat

    private struct Stretch: Shape {
        let way: Way
        func path(in rect: CGRect) -> Path {
            let mid = rect.midX
            return switch way {
            case .start: ropePath([CGPoint(x: -60, y: rect.height * 0.35), CGPoint(x: rect.width * 0.16, y: rect.height * 0.2),
                                   CGPoint(x: mid - 44, y: rect.height * 0.4), CGPoint(x: mid, y: rect.maxY + 0.5)], end: ropeLean)
            case .off: ropePath([CGPoint(x: mid, y: -0.5), CGPoint(x: mid + 60, y: rect.height * 0.72),
                                 CGPoint(x: rect.maxX * 0.82, y: rect.height * 0.62), CGPoint(x: rect.maxX + 60, y: rect.height * 0.8)], start: ropeLean)
            }
        }
    }

    var body: some View { Stretch(way: way).rope().frame(height: height) }
}

/// Comes in from the right, coils round the space you have left, then heads down the page.
struct HeroCoil: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width, center = CGPoint(x: rect.midX, y: rect.height * 0.45)
        return ropePath([CGPoint(x: w + 60, y: rect.height * 0.02), CGPoint(x: w * 0.93, y: rect.height * 0.07)]
            + ropeLoop(center, w * 0.375, rect.height * 0.385, from: -48, to: -585, spread: 0.055)
            + [CGPoint(x: rect.midX, y: rect.maxY + 0.5)], end: ropeLean)
    }
}

/// The loop round their face. It starts loose and pulls in as the scan goes on.
struct FaceLoop: Shape {
    /// 0 is loose, 1 is tight.
    var pull: Double
    var animatableData: Double { get { pull } set { pull = newValue } }

    func path(in rect: CGRect) -> Path {
        let radius = 76 + 22 * (1 - pull), center = CGPoint(x: rect.midX, y: rect.midY)
        return ropePath([CGPoint(x: -60, y: 26), CGPoint(x: rect.width * 0.16, y: 6 + 4 * pull)]
            + ropeLoop(center, radius, radius, from: -100, to: 260, spread: 0))
    }
}

/// Goes along a row of three, looping each one.
struct ThreeLoops: Shape {
    static let height: CGFloat = 104
    func path(in rect: CGRect) -> Path {
        let third = rect.width / 3, ry = Self.height / 2 - 6, middle = Self.height / 2
        var points = [CGPoint(x: -60, y: middle + ry + 4)]
        for i in 0..<3 {
            points += ropeLoop(CGPoint(x: third * (CGFloat(i) + 0.5), y: middle), third / 2 - 9, ry, from: 98, to: -278, spread: 0.02)
        }
        return ropePath(points + [CGPoint(x: rect.width + 60, y: middle + ry + 2)])
    }
}

// MARK: - Tab bar

/// The rope runs along under the tabs and loops the one you're on.
struct RopeTabs: View {
    @Binding var tab: Tabs
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tab the rope is round. Every page has its own bar, so a new one starts where the last left off.
    @State private var roped = RopeTabs.last
    private static var last = Tabs.home

    private struct Line: Shape {
        var x: CGFloat
        var animatableData: CGFloat { get { x } set { x = newValue } }
        func path(in rect: CGRect) -> Path {
            let ry: CGFloat = 19, base = rect.midY + ry, rx = min(rect.width / 10 - 1, 37)
            return ropePath([CGPoint(x: -40, y: base + 2), CGPoint(x: (x - rx) * 0.5 - 14, y: base + 5)]
                + ropeLoop(CGPoint(x: x, y: rect.midY), rx, ry, from: 96, to: -276, spread: 0.02)
                + [CGPoint(x: (x + rx + rect.width) * 0.5 + 14, y: base + 5), CGPoint(x: rect.width + 40, y: base + 2)])
        }
    }

    var body: some View {
        let index = Tabs.allCases.firstIndex(of: roped) ?? 0
        HStack(spacing: 0) {
            ForEach(Tabs.allCases, id: \.self) { each in
                Button { tab = each } label: {
                    Text(each.name).font(.system(size: 15.5, weight: each == tab ? .black : .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 58).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(each == tab ? [.isSelected] : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .foregroundStyle(Theme.ink)
        .background {
            GeometryReader { bar in Line(x: bar.size.width / 5 * (CGFloat(index) + 0.5)).rope(5) }
        }
        .padding(.horizontal, 8)
        .background(Theme.ground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
        .onAppear {
            roped = reduceMotion ? tab : RopeTabs.last
            RopeTabs.last = tab
            // After the bar has been drawn once, so the rope is seen sliding across.
            Task { withAnimation(.spring(duration: 0.45, bounce: 0.25)) { roped = tab } }
        }
    }
}

extension EnvironmentValues {
    @Entry var tab: Binding<Tabs> = .constant(.home)
}

private struct WithRopeTabs: ViewModifier {
    @Environment(\.tab) private var tab
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { RopeTabs(tab: tab) }
    }
}

extension View {
    /// Puts the rope tab bar on a tab's first page. Pages opened from it use the whole screen.
    func ropeTabs() -> some View { modifier(WithRopeTabs()) }
}
