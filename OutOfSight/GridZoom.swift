import SwiftUI

/// Where every photo sits in a grid, worked out without drawing it.
struct GridLayout {
    let sections: [Int]
    /// Nil when the grid has no headers.
    let header: CGFloat?
    let gap: CGFloat
    let width: CGFloat
    let columns: Int

    var side: CGFloat { (width - gap * CGFloat(columns - 1)) / CGFloat(columns) }
    /// From one photo to the next.
    var step: CGFloat { side + gap }
    private func rows(_ count: Int) -> Int { (count + columns - 1) / columns }

    var height: CGFloat {
        let filled = sections.filter { $0 > 0 }
        return max(0, filled.reduce(0) { $0 + (header.map { $0 + gap } ?? 0) + CGFloat(rows($1)) * step } - gap)
    }

    /// The nearest photo to a point, counting from the first.
    func index(at point: CGPoint) -> Int? {
        let column = min(columns - 1, max(0, Int(point.x / step)))
        var top: CGFloat = 0, passed = 0
        for count in sections where count > 0 {
            if let header { top += header + gap }
            let height = CGFloat(rows(count)) * step
            if point.y < top + height {
                let row = max(0, Int((point.y - top) / step))
                return passed + min(count - 1, row * columns + column)
            }
            top += height
            passed += count
        }
        return passed > 0 ? passed - 1 : nil
    }

    func frame(of index: Int) -> CGRect? {
        var top: CGFloat = 0, place = index
        for count in sections where count > 0 {
            if let header { top += header + gap }
            if place < count { return CGRect(x: CGFloat(place % columns) * step, y: top + CGFloat(place / columns) * step, width: side, height: side) }
            top += CGFloat(rows(count)) * step
            place -= count
        }
        return nil
    }
}

extension GridLayout {
    /// The photos and month titles between two heights.
    func visible(from low: CGFloat, to high: CGFloat) -> GridWindow {
        var top: CGFloat = 0, passed = 0, found = GridWindow(photos: 0..<0, titles: [])
        for (place, count) in sections.enumerated() where count > 0 {
            if let header {
                if top < high, top + header > low { found.titles.append(place) }
                top += header + gap
            }
            let rows = (count + columns - 1) / columns, height = CGFloat(rows) * step
            if top < high, top + height > low {
                let first = max(0, Int((low - top) / step)), last = min(rows - 1, max(0, Int((high - top) / step)))
                let start = passed + first * columns, end = passed + min(count, (last + 1) * columns)
                found.photos = found.photos.isEmpty ? start..<end : found.photos.lowerBound..<end
            }
            top += height
            passed += count
        }
        return found
    }

    func titleTop(_ section: Int) -> CGFloat {
        sections[..<section].reduce(0) { $0 + ($1 > 0 ? (header.map { $0 + gap } ?? 0) + CGFloat(($1 + columns - 1) / columns) * step : 0) }
    }
}

extension GridLayout {
    /// Where every month's title starts, and where its photos start and end.
    var months: [(title: CGFloat, top: CGFloat, bottom: CGFloat)] {
        var top: CGFloat = 0
        return sections.map { count in
            guard count > 0 else { return (top, top, top) }
            let title = top, first = top + (header.map { $0 + gap } ?? 0)
            top = first + CGFloat(rows(count)) * step
            return (title, first, top)
        }
    }

    func section(of index: Int) -> Int {
        var place = index
        for (section, count) in sections.enumerated() { if place < count { return section }; place -= count }
        return max(0, sections.count - 1)
    }
}

/// What happens on screen just after the number in a row changes. Every month fades its old rows into
/// its new ones and slides to its new place, so there's only ever one of each title.
struct GridBlend {
    /// A picture of one month's old rows.
    struct Old: Identifiable {
        let id = UUID()
        let section: Int
        let view: UIView
        let frame: CGRect
        /// How far across it goes to line up with the new rows.
        let across: CGFloat
        /// When zooming out, the picture shrinks away from the screen's edges, so those are soft.
        let softens: (sides: Bool, top: Bool, bottom: Bool)
    }
    /// The month you're holding. Months further from it cover the ones nearer, like closing curtains.
    let held: Int
    /// How far each month's title and photos start from where they'll end up.
    let titles: [CGFloat], photos: [CGFloat]
    let old: [Old]
}

/// The part of a grid that's worth drawing: what's on screen, and a bit either side.
struct GridWindow: Equatable {
    var photos: Range<Int>
    /// Which months have their title showing.
    var titles: [Int]
}

/// Puts each photo exactly where `GridLayout` says. Apple's own lazy grid guesses where rows are
/// after a size change, and shows the wrong photos for a moment.
struct GridPlacement: Layout {
    let sections: [Int]
    let header: CGFloat?
    let columns: Int

    enum Spot { case photo(Int), title(Int), ground(Int), old(CGRect) }
    struct Place: LayoutValueKey { static let defaultValue = Spot.photo(0) }

    private func layout(_ width: CGFloat) -> GridLayout { GridLayout(sections: sections, header: header, gap: PhotoGrid.gap, width: width, columns: columns) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        return CGSize(width: width, height: layout(width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = layout(bounds.width)
        for view in subviews {
            switch view[Place.self] {
            case .photo(let place):
                guard let frame = layout.frame(of: place) else { continue }
                view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
            case .title(let section):
                view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + layout.titleTop(section)), proposal: ProposedViewSize(width: bounds.width, height: header))
            case .ground(let section):
                let month = layout.months[section]
                view.place(at: CGPoint(x: bounds.minX, y: bounds.minY + month.top), proposal: ProposedViewSize(width: bounds.width, height: month.bottom - month.top))
            case .old(let frame):
                view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
            }
        }
    }
}

/// Pinching a grid, as in Apple's Photos app. The photos grow and shrink with your fingers, and the
/// one you pinched stays under them. Between sizes each month's old rows fade into its new ones, and
/// letting go glides to the nearest size. The zoom buttons in the menu use the same movement.
@Observable @MainActor
final class GridZoom: NSObject, UIGestureRecognizerDelegate {
    /// How many photos to a row right now, which changes partway through a pinch.
    private(set) var columns: Int
    /// How far the grid is stretched and moved from where it's laid out.
    fileprivate(set) var scale: CGFloat = 1
    fileprivate(set) var shift = CGSize.zero
    fileprivate(set) var isMoving = false
    private(set) var window = GridWindow(photos: 0..<120, titles: Array(0..<12))
    private(set) var blend: GridBlend?
    /// How much of the blend is left, from 1 to 0.
    private(set) var left: CGFloat = 0

    /// When the last pinch let go. Lifting your fingers can look like a tap.
    @ObservationIgnored private var released: CFTimeInterval = 0
    var ignoresTaps: Bool { isMoving || pinch.numberOfTouches > 1 || CACurrentMediaTime() - released < 0.35 }

    @ObservationIgnored var sections: [Int] = []
    @ObservationIgnored var header: CGFloat?
    @ObservationIgnored private weak var view: UIView?
    @ObservationIgnored private weak var scroll: UIScrollView?
    @ObservationIgnored private lazy var pinch: UIPinchGestureRecognizer = {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched))
        pinch.delegate = self
        return pinch
    }()

    /// The photo being held, and where in it, as a share of its size.
    @ObservationIgnored private var held = 0
    @ObservationIgnored private var grip = CGPoint.zero
    /// Where your fingers are on the screen, and how big a photo should look.
    @ObservationIgnored private var focus = CGPoint.zero
    @ObservationIgnored private var size: CGFloat = 100
    @ObservationIgnored private var startSize: CGFloat = 100
    /// What's above and below the grid in the same list.
    @ObservationIgnored private var above: CGFloat = 0
    @ObservationIgnored private var below: CGFloat = 0
    @ObservationIgnored private var blender: CADisplayLink?
    @ObservationIgnored private var blendBegan: CFTimeInterval = 0
    @ObservationIgnored private var wanted: CGFloat?
    @ObservationIgnored private var watches: [NSKeyValueObservation] = []
    @ObservationIgnored private var ticker: CADisplayLink?
    @ObservationIgnored private var glide = (to: 3, from: CGFloat(0), speed: CGFloat(0), began: CFTimeInterval(0))
    /// The size the last pinch ended on, so other grids in the same list just switch to it.
    private static var pinchedTo: Int?

    override init() {
        let saved = UserDefaults.standard.integer(forKey: GridStyle.perRow)
        columns = GridStyle.choices.contains(saved) ? saved : 3
        super.init()
    }

    func attach(_ view: UIView, to scroll: UIScrollView?) {
        self.view = view
        guard scroll !== self.scroll else { return }
        self.scroll?.removeGestureRecognizer(pinch)
        if scroll == nil { stop(); stopBlending() }
        self.scroll = scroll
        guard let scroll else { watches = []; return }
        scroll.addGestureRecognizer(pinch)
        watches = [
            scroll.observe(\.contentOffset) { [weak self] _, _ in MainActor.assumeIsolated { self?.keepScroll(); self?.look() } },
            scroll.observe(\.contentSize) { [weak self] _, _ in MainActor.assumeIsolated { self?.look() } },
        ]
    }

    private func layout(_ columns: Int) -> GridLayout {
        GridLayout(sections: sections, header: header, gap: PhotoGrid.gap, width: view?.bounds.width ?? 0, columns: columns)
    }

    /// Works out which photos to draw. Only changes when it's about to run out of them.
    func look() {
        guard let view, view.bounds.width > 0, let scroll, !sections.isEmpty else { return }
        let now = layout(columns), top = view.convert(CGPoint.zero, to: scroll).y - scroll.contentOffset.y + shift.height
        let low = -top / scale, high = (scroll.bounds.height - top) / scale
        let needed = now.visible(from: low - 200, to: high + 200)
        let has = needed.photos.isEmpty || (window.photos.lowerBound <= needed.photos.lowerBound && window.photos.upperBound >= needed.photos.upperBound)
        let isFar = window.photos.count > needed.photos.count * 4 + 60
        if !has || isFar || !Set(needed.titles).isSubset(of: window.titles) { window = now.visible(from: low - 700, to: high + 700) }
    }

    // MARK: Pinching

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let view, !sections.isEmpty else { return false }
        return view.bounds.insetBy(dx: -40, dy: 0).contains(gesture.location(in: view))
    }

    /// Fingers rarely land together, so the list may already be scrolling when the second one does.
    /// They can also land on a play button, which mustn't get in the way.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        other === scroll?.panGestureRecognizer || !(other is UIPanGestureRecognizer || other is UIPinchGestureRecognizer)
    }

    @objc private func pinched() {
        guard let scroll else { return }
        let now = pinch.location(in: scroll)
        let spot = CGPoint(x: now.x - scroll.contentOffset.x, y: now.y - scroll.contentOffset.y)
        switch pinch.state {
        case .began:
            hold(spot)
            pinch.scale = 1
        case .changed where isMoving:
            // The middle jumps when one finger lifts, so only both count.
            if pinch.numberOfTouches > 1 { focus = spot }
            size = eased(startSize * pinch.scale)
            resize()
        case .ended, .cancelled, .failed:
            released = CACurrentMediaTime()
            guard isMoving, ticker == nil else { return }
            let speed = pinch.state == .ended && pinch.velocity.isFinite ? max(-6, min(6, pinch.velocity / max(0.2, pinch.scale))) : 0
            let aim = log(size) + speed * 0.12
            let target = GridStyle.choices.min { abs(log(layout($0).side) - aim) < abs(log(layout($1).side) - aim) }!
            Self.pinchedTo = target
            settle(on: target, speed: speed)
        default: break
        }
    }

    /// Shows enough photos to fill the width, stretched up to the size they should look.
    private func resize() {
        let best = GridStyle.choices.first { layout($0).side * 0.98 <= size } ?? GridStyle.choices.last!
        if best != columns { change(to: best) } else { place() }
    }

    /// Gives a little past the biggest and smallest sizes.
    private func eased(_ raw: CGFloat) -> CGFloat {
        let most = layout(GridStyle.choices.first!).side, least = layout(GridStyle.choices.last!).side
        if raw > most { return most * pow(raw / most, 0.3) }
        if raw < least { return least * pow(max(0.01, raw / least), 0.12) }
        return raw
    }

    /// Takes hold of the photo at a spot on the screen.
    private func hold(_ spot: CGPoint) {
        guard let view, let scroll else { return }
        stopGliding()
        let now = layout(columns), corner = view.convert(CGPoint.zero, to: scroll)
        above = corner.y
        if !isMoving { below = max(0, scroll.contentSize.height - corner.y - view.bounds.height) }
        let x = (spot.x + scroll.contentOffset.x - corner.x - shift.width) / scale, y = (spot.y + scroll.contentOffset.y - corner.y - shift.height) / scale
        held = now.index(at: CGPoint(x: x, y: y)) ?? 0
        let frame = now.frame(of: held) ?? .zero
        grip = CGPoint(x: (x - frame.minX) / now.step, y: (y - frame.minY) / now.step)
        focus = spot
        size = now.side * scale; startSize = size
        isMoving = true
        // Stops the list scrolling as well.
        scroll.panGestureRecognizer.isEnabled = false
        wanted = nil
    }

    /// Puts the photo you're holding under your fingers, without leaving gaps around the grid.
    private func place() {
        guard let view, let scroll, isMoving else { return }
        let now = layout(columns), frame = now.frame(of: held) ?? .zero, s = size / now.side
        let spot = CGPoint(x: frame.minX + grip.x * now.step, y: frame.minY + grip.y * now.step)
        let insets = scroll.adjustedContentInset, bottom = scroll.bounds.height - insets.bottom - below
        let highest = above + insets.top
        // Where the top of the grid should look like it is.
        let top = min(highest, max(focus.y - spot.y * s, bottom - now.height * s))
        // Scrolls there for real when it's in sight, so what's above it moves too. Further down it scrolls
        // to where the photo really is, so the right ones are loaded.
        let real = top > 0 ? top : min(0, highest, max(focus.y - spot.y, bottom - now.height))
        let left = view.convert(CGPoint.zero, to: scroll).x - scroll.contentOffset.x, spare = now.width * (1 - s)
        let across = s >= 1 ? min(0, max(spare, focus.x - left - spot.x * s)) : spare / 2
        wanted = above - real
        keepScroll()
        scale = s
        shift = CGSize(width: across, height: top - real)
        look()
    }

    /// The list corrects its own scrolling when rows change, which would show the wrong photos.
    private func keepScroll() {
        guard isMoving, let scroll, let wanted, abs(scroll.contentOffset.y - wanted) > 0.5 else { return }
        scroll.contentOffset.y = wanted
    }

    // MARK: Changing size

    /// Switches how many are in a row, blending from the old rows to the new ones.
    private func change(to new: Int) {
        guard let view, let scroll, view.window != nil else { columns = new; return }
        // Everything here is measured on the screen, before and after.
        func corner() -> CGPoint { CGPoint(x: view.convert(CGPoint.zero, to: scroll).x + shift.width, y: above - scroll.contentOffset.y + shift.height) }
        let before = layout(columns), wasAt = corner(), wasScale = scale, was = before.months, last = blend, wasLeft = left
        func leftover(_ list: [CGFloat]?, _ section: Int) -> CGFloat { list.flatMap { $0.indices.contains(section) ? $0[section] * wasLeft : nil } ?? 0 }
        let oldTops = was.indices.map { wasAt.y + (was[$0].top + leftover(last?.titles, $0)) * wasScale }
        let oldRows = was.indices.map { place -> (top: CGFloat, bottom: CGFloat) in
            let moved = leftover(last?.photos, place)
            return (wasAt.y + (was[place].top + moved) * wasScale, wasAt.y + (was[place].bottom + moved) * wasScale)
        }
        let month = before.section(of: held), oldHeld = wasAt.y + ((before.frame(of: held)?.minY ?? 0) + leftover(last?.photos, month)) * wasScale
        let pictures = oldRows.indices.compactMap { place -> (section: Int, rect: CGRect, view: UIView)? in
            let top = max(0, oldRows[place].top), bottom = min(scroll.bounds.height, oldRows[place].bottom)
            guard bottom - top > 1 else { return nil }
            let rect = CGRect(x: 0, y: top, width: scroll.bounds.width, height: bottom - top)
            return scroll.resizableSnapshotView(from: rect.offsetBy(dx: 0, dy: scroll.contentOffset.y), afterScreenUpdates: false, withCapInsets: .zero).map { (place, rect, $0) }
        }

        withTransaction(\.disablesAnimations, true) { columns = new }
        place()

        let after = layout(new), nowAt = corner(), now = after.months, s = scale, most = scroll.bounds.height
        // Your fingers may have moved a lot since the old rows were drawn, so they grow or shrink to match.
        let grown = after.side * s / (before.side * wasScale)
        func across(_ x: CGFloat) -> CGFloat { focus.x + (x - focus.x) * grown }
        func down(_ y: CGFloat) -> CGFloat { focus.y + (y - focus.y) * grown }
        func gap(_ old: CGFloat, _ new: CGFloat) -> CGFloat { max(-most, min(most, down(old) - (nowAt.y + new * s))) / s }
        // Months above the one you're holding keep their last row in place, and months below their first.
        let titles = now.indices.map { gap(oldTops[$0], now[$0].top) }
        let photos = now.indices.map { place in
            place == month ? gap(oldHeld, after.frame(of: held)?.minY ?? 0) : place < month ? gap(oldRows[place].bottom, now[place].bottom) : gap(oldRows[place].top, now[place].top)
        }
        let step = after.step * s, uneven = (across(wasAt.x) - nowAt.x).remainder(dividingBy: step) / s
        blend = GridBlend(held: month, titles: titles, photos: photos, old: pictures.map { picture in
            let frame = CGRect(x: (across(picture.rect.minX) - nowAt.x) / s, y: (down(picture.rect.minY) - nowAt.y) / s - photos[picture.section], width: picture.rect.width * grown / s, height: picture.rect.height * grown / s)
            return GridBlend.Old(section: picture.section, view: picture.view, frame: frame, across: -uneven, softens: (new > before.columns, new > before.columns && picture.rect.minY < 1, new > before.columns && picture.rect.maxY > most - 1))
        })
        left = 1
        blendBegan = CACurrentMediaTime()
        if blender == nil {
            blender = CADisplayLink(target: self, selector: #selector(blended))
            blender?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            blender?.add(to: .main, forMode: .common)
        }
        // Once more when the new rows are really there.
        DispatchQueue.main.async { self.place() }
    }

    @objc private func blended(_ ticker: CADisplayLink) {
        let share = max(0, ticker.targetTimestamp - blendBegan) / 0.24
        if share >= 1 { stopBlending() } else { left = pow(1 - share, 2) }
    }

    private func stopBlending() {
        blender?.invalidate(); blender = nil
        if blend != nil { blend = nil; left = 0 }
    }

    private func settle(on target: Int, speed: CGFloat) {
        let from = log(size / layout(target).side)
        // Never swings past.
        let limit = -Self.pull * from
        glide = (target, from, from >= 0 ? min(0, max(limit, speed)) : max(0, min(limit, speed)), CACurrentMediaTime())
        let ticker = CADisplayLink(target: self, selector: #selector(glided))
        ticker.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        ticker.add(to: .main, forMode: .common)
        self.ticker = ticker
    }
    private static let pull: CGFloat = 17

    @objc private func glided(_ ticker: CADisplayLink) {
        let time = CGFloat(max(0, ticker.targetTimestamp - glide.began))
        let left = (glide.from + (glide.speed + Self.pull * glide.from) * time) * exp(-Self.pull * time)
        guard abs(left) > 0.001, time < 1 else { size = layout(glide.to).side; resize(); finish(); return }
        size = layout(glide.to).side * exp(left)
        resize()
    }

    private func finish() {
        stop()
        guard UserDefaults.standard.integer(forKey: GridStyle.perRow) != columns else { return }
        UserDefaults.standard.set(columns, forKey: GridStyle.perRow)
        // Other grids above this one change height too, so stay on the same photos.
        DispatchQueue.main.async { DispatchQueue.main.async { [self] in
            guard let view, let scroll, !isMoving else { return }
            let moved = view.convert(CGPoint.zero, to: scroll).y - above
            if abs(moved) > 1 { scroll.contentOffset.y += moved }
        } }
    }

    private func stopGliding() { ticker?.invalidate(); ticker = nil }

    private func stop() {
        stopGliding()
        guard isMoving else { return }
        wanted = nil
        scale = 1; shift = .zero; isMoving = false
        scroll?.panGestureRecognizer.isEnabled = true
    }

    /// The size was changed from the menu, or by pinching another grid in the same list.
    func follow(_ new: Int) {
        guard new != columns, GridStyle.choices.contains(new) else { return }
        let wasPinched = Self.pinchedTo == new
        Self.pinchedTo = nil
        guard !wasPinched, !isMoving, let view, view.window != nil, let scroll, !UIAccessibility.isReduceMotionEnabled else { stop(); columns = new; return }
        let top = view.convert(CGPoint.zero, to: scroll).y - scroll.contentOffset.y, middle = scroll.bounds.height / 2
        guard top < middle, top + view.bounds.height > scroll.adjustedContentInset.top else { columns = new; return }
        // From the top of the list it stays at the top.
        hold(CGPoint(x: scroll.bounds.midX, y: top >= 0 ? top : min(middle, top + view.bounds.height)))
        settle(on: new, speed: 0)
    }
}

/// Stretches a grid while it's being pinched. Kept apart so the photos themselves don't redraw.
struct GridStretch: ViewModifier {
    let zoom: GridZoom

    func body(content: Content) -> some View {
        content.scaleEffect(zoom.scale, anchor: .topLeading).offset(zoom.shift).zIndex(zoom.isMoving || zoom.blend != nil ? 1 : 0)
    }
}

/// Keeps a month's title the same size and in place while the photos under it stretch.
struct GridSteady: ViewModifier {
    let zoom: GridZoom

    func body(content: Content) -> some View {
        content.scaleEffect(1 / zoom.scale, anchor: .bottomLeading).offset(x: -zoom.shift.width / zoom.scale)
    }
}

/// Slides one piece of a month to its new place after the number in a row changes.
struct GridSlide: ViewModifier {
    enum Piece: Double { case ground = 0, photo = 0.1, old = 0.2, title = 0.3 }
    let zoom: GridZoom
    let section: Int
    let piece: Piece

    func body(content: Content) -> some View {
        let blend = zoom.blend, moves = piece == .title ? blend?.titles : blend?.photos
        let far = moves.flatMap { $0.indices.contains(section) ? $0[section] : nil } ?? 0
        content.offset(y: far == 0 ? 0 : far * zoom.left)
            .zIndex(blend.map { Double(abs(section - $0.held)) + piece.rawValue } ?? 0)
    }
}

/// A month's old rows, fading away over the new ones.
struct GridOldRows: View {
    let old: GridBlend.Old
    let zoom: GridZoom

    private static func soft(_ first: Bool, _ last: Bool, _ share: CGFloat) -> [Gradient.Stop] {
        [.init(color: first ? .clear : .black, location: 0), .init(color: .black, location: share), .init(color: .black, location: 1 - share), .init(color: last ? .clear : .black, location: 1)]
    }

    private struct Picture: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView { view }
        func updateUIView(_ view: UIView, context: Context) {}
    }

    var body: some View {
        Picture(view: old.view)
            .mask { if old.softens.sides { LinearGradient(stops: Self.soft(true, true, 0.3), startPoint: .leading, endPoint: .trailing) } else { Rectangle() } }
            .mask { LinearGradient(stops: Self.soft(old.softens.top, old.softens.bottom, 0.25), startPoint: .top, endPoint: .bottom) }
            .opacity(old.softens.sides ? pow(zoom.left, 1.6) : zoom.left).offset(x: old.across * (1 - zoom.left))
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
