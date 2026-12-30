import SwiftUI

/// Finds where a photo is in a grid, so it can open from there and go back there.
@MainActor
final class GridFinder {
    fileprivate(set) weak var slider: SlideToSelect.Slider?
    func frame(of id: String) -> CGRect? { slider?.frame(of: id) }
}

/// Slide sideways across a grid to tick photos, then up or down to take in more rows, as in Apple's
/// Photos app. Starting on a ticked photo unticks instead. It sits behind the grid and works out
/// which photo is under your finger, so it also covers photos that have scrolled out of view.
struct SlideToSelect: UIViewRepresentable {
    let sections: [[String]]
    /// Nil when the grid has no headers.
    let header: CGFloat?
    let perRow: Int
    let gap: CGFloat
    let ticks: Ticks
    let isOn: Bool
    let finder: GridFinder

    func makeUIView(context: Context) -> Backing {
        let view = Backing()
        view.slider = context.coordinator
        context.coordinator.view = view
        finder.slider = context.coordinator
        return view
    }

    func updateUIView(_ view: Backing, context: Context) {
        context.coordinator.settings = self
        context.coordinator.order = sections.flatMap { $0 }
    }

    func makeCoordinator() -> Slider { Slider(self) }

    final class Backing: UIView {
        weak var slider: Slider?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            slider?.attach()
        }
    }

    @MainActor
    final class Slider: NSObject, UIGestureRecognizerDelegate {
        var settings: SlideToSelect
        var order: [String] = []
        weak var view: UIView?
        private weak var scroll: UIScrollView?
        private lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            return pan
        }()
        private var first: Int?, last: Int?
        private var turnsOn = true
        /// How each photo was before you slid over it, in case you slide back.
        private var before: [Int: Bool] = [:]
        private var ticker: CADisplayLink?
        private let buzz = UISelectionFeedbackGenerator()

        init(_ settings: SlideToSelect) { self.settings = settings }

        func attach() {
            guard view?.window != nil else {
                scroll?.removeGestureRecognizer(pan)
                scroll = nil
                stop()
                return
            }
            var parent = view?.superview
            while let here = parent, !(here is UIScrollView) { parent = here.superview }
            guard let found = parent as? UIScrollView, found !== scroll else { return }
            scroll = found
            found.addGestureRecognizer(pan)
        }

        // MARK: Which photo

        /// The nearest photo to a point in the grid, counting from the first.
        private func index(at point: CGPoint) -> Int? {
            guard let view, !order.isEmpty else { return nil }
            let gap = settings.gap, columns = settings.perRow
            let size = (view.bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let column = min(columns - 1, max(0, Int(point.x / (size + gap))))
            var top: CGFloat = 0, passed = 0
            for section in settings.sections where !section.isEmpty {
                if let header = settings.header { top += header + gap }
                let rows = (section.count + columns - 1) / columns, height = CGFloat(rows) * (size + gap)
                if point.y < top + height {
                    let row = max(0, Int((point.y - top) / (size + gap)))
                    return passed + min(section.count - 1, row * columns + column)
                }
                top += height
                passed += section.count
            }
            return order.count - 1
        }

        /// Where a photo is on the screen, scrolling to it first if it's out of sight.
        func frame(of id: String) -> CGRect? {
            guard let view, view.window != nil, let scroll else { return nil }
            let gap = settings.gap, columns = settings.perRow
            let size = (view.bounds.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            var top: CGFloat = 0
            for section in settings.sections where !section.isEmpty {
                if let header = settings.header { top += header + gap }
                if let place = section.firstIndex(of: id) {
                    let spot = CGRect(x: CGFloat(place % columns) * (size + gap), y: top + CGFloat(place / columns) * (size + gap), width: size, height: size)
                    let inside = view.convert(spot, to: scroll), insets = scroll.adjustedContentInset
                    let highest = scroll.contentOffset.y + insets.top, lowest = scroll.contentOffset.y + scroll.bounds.height - insets.bottom
                    if inside.minY < highest || inside.maxY > lowest {
                        let end = max(-insets.top, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
                        let middle = inside.midY - (scroll.bounds.height + insets.top - insets.bottom) / 2
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: min(end, max(-insets.top, middle))), animated: false)
                    }
                    return view.convert(spot, to: nil)
                }
                top += CGFloat((section.count + columns - 1) / columns) * (size + gap)
            }
            return nil
        }

        // MARK: Sliding

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard settings.isOn, let view, let window = view.window else { return false }
            let speed = pan.velocity(in: view), move = pan.translation(in: view), now = pan.location(in: view)
            let start = CGPoint(x: now.x - move.x, y: now.y - move.y)
            // The left edge is for going back.
            return abs(speed.x) > abs(speed.y) && view.bounds.contains(start) && pan.location(in: window).x - move.x > 24
        }

        /// Going back by swiping, and scrolling, both wait to see if this is a slide.
        func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            settings.isOn && other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer)
        }

        @objc private func moved() {
            switch pan.state {
            case .began:
                guard let view else { return }
                let now = pan.location(in: view), move = pan.translation(in: view)
                guard let start = index(at: CGPoint(x: now.x - move.x, y: now.y - move.y)) else { return }
                first = start; last = nil; before = [:]
                turnsOn = !settings.ticks.has(order[start])
                buzz.prepare()
                update()
                let ticker = CADisplayLink(target: self, selector: #selector(tick))
                ticker.add(to: .main, forMode: .common)
                self.ticker = ticker
            case .changed: update()
            default: stop()
            }
        }

        private func stop() {
            ticker?.invalidate()
            ticker = nil
            first = nil; last = nil; before = [:]
        }

        private func update() {
            guard let view, let first, first < order.count, let now = index(at: pan.location(in: view)), now != last else { return }
            let old = last.map { min(first, $0)...max(first, $0) }, new = min(first, now)...max(first, now)
            last = now
            var on: [String] = [], off: [String] = []
            for i in new where old?.contains(i) != true {
                if before[i] == nil { before[i] = settings.ticks.has(order[i]) }
                if turnsOn { on.append(order[i]) } else { off.append(order[i]) }
            }
            for i in old.map(Array.init) ?? [] where !new.contains(i) && i < order.count {
                if before[i] == true { on.append(order[i]) } else { off.append(order[i]) }
            }
            if !on.isEmpty { settings.ticks.set(on, true, true) }
            if !off.isEmpty { settings.ticks.set(off, false, true) }
            buzz.selectionChanged()
        }

        /// Scrolls by itself while your finger is near the top or bottom.
        @objc private func tick() {
            guard let scroll, let ticker else { return }
            let y = pan.location(in: scroll).y - scroll.contentOffset.y, insets = scroll.adjustedContentInset
            let top = insets.top + 40, bottom = scroll.bounds.height - insets.bottom - 40
            let pull = y < top ? (y - top) / 60 : y > bottom ? (y - bottom) / 60 : 0
            guard pull != 0 else { return }
            let highest = -insets.top, lowest = max(highest, scroll.contentSize.height + insets.bottom - scroll.bounds.height)
            let step = max(-1.5, min(1.5, pull)) * 900 * CGFloat(ticker.targetTimestamp - ticker.timestamp)
            scroll.contentOffset.y = min(lowest, max(highest, scroll.contentOffset.y + step))
            update()
        }
    }
}
