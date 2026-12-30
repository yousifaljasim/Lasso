import AVFoundation
import SwiftUI

/// Pages between photos, and follows your finger when you swipe down to close.
final class ViewerController: UIViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    private let state: ViewerState
    private let isVault: Bool
    /// Where the photo sits in the grid underneath, so it can grow out of it and shrink back.
    private let spot: (String) -> CGRect?
    private let closed: () -> Void
    private let backdrop = UIView()
    private let pager = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 24])
    private lazy var down = UIPanGestureRecognizer(target: self, action: #selector(dragged))
    private lazy var edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(dragged))
    private var hasOpened = false, isReady = false, isClosing = false, isLifted = false

    init(state: ViewerState, isVault: Bool, spot: @escaping (String) -> CGRect?, closed: @escaping () -> Void) {
        self.state = state; self.isVault = isVault; self.spot = spot; self.closed = closed
        super.init(nibName: nil, bundle: nil)
        state.controller = self
    }
    required init?(coder: NSCoder) { fatalError() }

    private var page: ViewerPage? { pager.viewControllers?.first as? ViewerPage }

    override func viewDidLoad() {
        super.viewDidLoad()
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.backgroundColor = .systemBackground
        backdrop.alpha = 0
        view.addSubview(backdrop)
        addChild(pager)
        pager.view.frame = view.bounds
        pager.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pager.view.isHidden = true
        view.addSubview(pager.view)
        pager.didMove(toParent: self)
        pager.dataSource = self; pager.delegate = self
        pager.setViewControllers([make(state.current)], direction: .forward, animated: false)

        // Two fingers are for zooming, not turning the page.
        for part in pager.view.subviews { (part as? UIScrollView)?.panGestureRecognizer.maximumNumberOfTouches = 1 }
        down.delegate = self; down.maximumNumberOfTouches = 1
        edge.delegate = self; edge.edges = .left
        let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice)), once = UITapGestureRecognizer(target: self, action: #selector(tapped))
        twice.numberOfTapsRequired = 2
        once.require(toFail: twice)
        for gesture in [down, edge, twice, once] { view.addGestureRecognizer(gesture) }
    }

    private func make(_ id: String) -> ViewerPage { ViewerPage(id: id, isVault: isVault, state: state) }

    // MARK: Opening and closing

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !hasOpened else { return }
        hasOpened = true
        let reveal = { [self] in
            pager.view.isHidden = false
            isReady = true
            withAnimation(.easeOut(duration: 0.2)) { state.isSettled = true }
            page?.arrive()
        }
        guard !UIAccessibility.isReduceMotionEnabled, let image = ViewerPage.small(state.current), let from = spot(state.current) else {
            pager.view.isHidden = false; pager.view.alpha = 0
            UIView.animate(withDuration: 0.2) { self.backdrop.alpha = 1; self.pager.view.alpha = 1 } completion: { _ in reveal() }
            return
        }
        let flying = fly(image, from: from, corner: 10)
        UIView.animate(withDuration: 0.36, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0, options: .curveEaseOut) {
            flying.frame = AVMakeRect(aspectRatio: image.size, insideRect: self.view.bounds)
            flying.layer.cornerRadius = 0
            self.backdrop.alpha = 1
        } completion: { _ in
            reveal()
            flying.removeFromSuperview()
        }
    }

    private func fly(_ image: UIImage?, from frame: CGRect, corner: CGFloat) -> UIImageView {
        let flying = UIImageView(image: image)
        flying.contentMode = .scaleAspectFill
        flying.clipsToBounds = true
        flying.layer.cornerRadius = corner
        flying.frame = frame
        view.addSubview(flying)
        return flying
    }

    func close() {
        guard !isClosing else { return }
        isClosing = true
        view.isUserInteractionEnabled = false
        withAnimation(.easeOut(duration: 0.15)) { state.isSettled = false }
        guard let page else { closed(); return }
        page.pause()
        // Behind other sheets or with less motion, a simple fade.
        guard !UIAccessibility.isReduceMotionEnabled, let image = page.picture.image else {
            UIView.animate(withDuration: 0.2) { self.view.alpha = 0 } completion: { _ in self.finish() }
            return
        }
        let start = page.content.convert(page.content.bounds, to: view), target = spot(state.current)
        let flying = fly(image, from: start, corner: 0)
        pager.view.isHidden = true
        UIView.animate(withDuration: 0.34, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: .curveEaseOut) {
            if let target { flying.frame = target; flying.layer.cornerRadius = 10 } else {
                flying.transform = CGAffineTransform(translationX: 0, y: 80).scaledBy(x: 0.7, y: 0.7)
                flying.alpha = 0
            }
            self.backdrop.alpha = 0
        } completion: { _ in self.finish() }
    }

    private func finish() {
        page?.leave()
        closed()
    }

    // MARK: Moving between photos

    /// Jumps straight there, for the strip along the bottom and after removing one.
    func show(_ id: String, forward: Bool = true, animated: Bool = false) {
        guard page?.id != id else { return }
        page?.leave()
        let new = make(id)
        state.current = id
        pager.setViewControllers([new], direction: forward ? .forward : .reverse, animated: animated)
        new.arrive()
    }

    private func neighbour(of page: UIViewController, by step: Int) -> UIViewController? {
        guard let id = (page as? ViewerPage)?.id, let place = state.ids.firstIndex(of: id), state.ids.indices.contains(place + step) else { return nil }
        return make(state.ids[place + step])
    }
    func pageViewController(_ pager: UIPageViewController, viewControllerBefore page: UIViewController) -> UIViewController? { neighbour(of: page, by: -1) }
    func pageViewController(_ pager: UIPageViewController, viewControllerAfter page: UIViewController) -> UIViewController? { neighbour(of: page, by: 1) }

    func pageViewController(_ pager: UIPageViewController, didFinishAnimating finished: Bool, previousViewControllers: [UIViewController], transitionCompleted: Bool) {
        guard transitionCompleted, let page else { return }
        for old in previousViewControllers.compactMap({ $0 as? ViewerPage }) where old !== page { old.leave(); old.unzoom() }
        state.current = page.id
        page.arrive()
    }

    // MARK: Taps

    @objc private func tapped() { setBars(!state.showsBars) }
    @objc private func tappedTwice(_ tap: UITapGestureRecognizer) { if let page { page.doubleTapped(at: tap.location(in: page.view)) } }
    /// A pinch takes over from a swipe down that had only just begun.
    func startedZooming() {
        if isLifted { down.isEnabled = false; down.isEnabled = true }
        hideBars()
    }
    func hideBars() { if state.showsBars { setBars(false) } }

    /// White around the photo with the buttons showing, black without, as in Apple's Photos.
    private func setBars(_ on: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) { state.showsBars = on }
        UIView.animate(withDuration: 0.2) { self.backdrop.backgroundColor = on ? .systemBackground : .black }
    }

    func play() { page?.play() }
    func pause() { page?.pause() }
    func scrub(to seconds: Double) { page?.scrub(to: seconds) }
    func endScrub() { page?.endScrub() }
    func setMuted(_ isMuted: Bool) { state.isMuted = isMuted; page?.mute(isMuted) }

    // MARK: Swiping down

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let page, !isClosing, isReady else { return false }
        if gesture === edge { return !page.isZoomed }
        guard gesture === down else { return true }
        let speed = down.velocity(in: view)
        return !page.isZoomed && abs(speed.y) > abs(speed.x)
    }

    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { gesture === down && other is UIPinchGestureRecognizer }

    /// Paging waits until it's clear you aren't swiping down or going back.
    func gestureRecognizer(_ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        (gesture === down || gesture === edge) && other is UIPanGestureRecognizer && other !== down && other !== edge
    }

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        guard let page else { return }
        let move = pan.translation(in: view), speed = pan.velocity(in: view), isEdge = pan === edge
        let far = max(0, isEdge ? move.x : move.y)
        switch pan.state {
        case .began:
            // Up shows the details instead.
            if !isEdge, speed.y < 0 { state.showsInfo = true; pan.isEnabled = false; pan.isEnabled = true; return }
            isLifted = true
            withAnimation(.easeOut(duration: 0.15)) { state.isSettled = false }
        case .changed where isLifted:
            // Shrinks a little and stays under your finger.
            let scale = 1 - min(0.4, far / view.bounds.height * 0.8), now = pan.location(in: view)
            let x = now.x - move.x - view.bounds.midX, y = now.y - move.y - view.bounds.midY
            page.view.transform = CGAffineTransform(translationX: x + move.x, y: y + move.y).scaledBy(x: scale, y: scale).translatedBy(x: -x, y: -y)
            backdrop.alpha = 1 - min(1, far / (view.bounds.height * 0.4))
        case .ended where isLifted, .cancelled where isLifted, .failed where isLifted:
            isLifted = false
            let flick = isEdge ? speed.x : speed.y
            if pan.state == .ended, flick > 500 || (far > 90 && flick > -100) { close(); return }
            withAnimation(.easeOut(duration: 0.2)) { state.isSettled = true }
            // You can swipe again before it's settled.
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                page.view.transform = .identity
                self.backdrop.alpha = 1
            }
        default: break
        }
    }

    override func accessibilityPerformEscape() -> Bool { close(); return true }
}

/// Puts the paging photos inside a SwiftUI screen.
struct ViewerPages: UIViewControllerRepresentable {
    let state: ViewerState
    let isVault: Bool
    let spot: (String) -> CGRect?
    let closed: () -> Void

    func makeUIViewController(context: Context) -> ViewerController { ViewerController(state: state, isVault: isVault, spot: spot, closed: closed) }
    func updateUIViewController(_ controller: ViewerController, context: Context) {}
}
