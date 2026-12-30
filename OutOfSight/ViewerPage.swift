import AVFoundation
import Photos
import SwiftUI

/// What the full-screen viewer is showing. The photo itself is drawn by `ViewerController`,
/// and the buttons around it by `Viewer`.
@Observable @MainActor
final class ViewerState {
    var ids: [String]
    var current: String
    /// Tap the photo to hide everything around it.
    var showsBars = true
    /// Off while it opens, closes or follows your finger down.
    var isSettled = false
    var showsInfo = false

    // The video on screen, if there is one.
    var isVideo = false
    var isPlaying = false
    var isMuted = true
    var time = 0.0
    var length = 0.0

    @ObservationIgnored weak var controller: ViewerController?

    init(ids: [String], current: String) { self.ids = ids; self.current = current }

    /// Takes one out and moves on to the next. False when there's nothing left.
    func remove(_ id: String) -> Bool {
        guard let place = ids.firstIndex(of: id) else { return !ids.isEmpty }
        ids.remove(at: place)
        guard !ids.isEmpty else { return false }
        if current == id { controller?.show(ids[min(place, ids.count - 1)], forward: place < ids.count, animated: true) }
        return true
    }
}

/// One photo or video: pinch or double tap to zoom, then drag to look around.
final class ViewerPage: UIViewController, UIScrollViewDelegate {
    let id: String
    private let isVault: Bool
    private let state: ViewerState
    private let scroll = UIScrollView()
    let content = UIView()
    let picture = UIImageView()
    private let screen = PlayerView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let problem = UILabel()
    private var loading: Task<Void, Never>?
    private var request: PHImageRequestID?
    private var asset: PHAsset?

    private var player: AVPlayer?
    private var isCurrent = false, wantsToPlay = false, reachedEnd = false, wasPlaying = false
    private var clock: Any?
    private var watching: [NSObjectProtocol] = []
    private var preparing: Task<Void, Never>?

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    init(id: String, isVault: Bool, state: ViewerState) {
        self.id = id; self.isVault = isVault; self.state = state
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The small picture from the grid, if it's still around.
    static func small(_ id: String) -> UIImage? { [600, 320, 200].lazy.compactMap { Thumbs.cached(id, side: $0) }.first }

    private var isVideo: Bool { isVault ? VaultCopies.movie(id) != nil : asset?.mediaType == .video }
    var isZoomed: Bool { scroll.zoomScale > scroll.minimumZoomScale + 0.01 }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.decelerationRate = .fast
        scroll.maximumZoomScale = 5
        scroll.clipsToBounds = false
        view.addSubview(scroll)
        scroll.addSubview(content)
        for part in [picture, screen] { part.frame = content.bounds; part.autoresizingMask = [.flexibleWidth, .flexibleHeight]; content.addSubview(part) }
        picture.contentMode = .scaleAspectFit
        screen.isHidden = true
        content.isAccessibilityElement = true
        content.accessibilityTraits = .image

        spinner.hidesWhenStopped = true
        problem.text = "Couldn't load this one"; problem.textColor = .secondaryLabel; problem.font = .preferredFont(forTextStyle: .headline); problem.isHidden = true
        for part in [spinner, problem] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            NSLayoutConstraint.activate([part.centerXAnchor.constraint(equalTo: view.centerXAnchor), part.centerYAnchor.constraint(equalTo: view.centerYAnchor)])
        }
        let fetch = PHFetchOptions()
        fetch.includeHiddenAssets = true
        asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: fetch).firstObject
        content.accessibilityLabel = isVideo ? "Video" : "Photo"
        if let small = Self.small(id) { set(small) } else { spinner.startAnimating() }
        load()
    }

    deinit {
        loading?.cancel(); preparing?.cancel()
        if let request { PHImageManager.default().cancelImageRequest(request) }
        if let clock { player?.removeTimeObserver(clock) }
        watching.forEach(NotificationCenter.default.removeObserver)
    }

    private var laidOut = CGSize.zero
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Not while it's being dragged, when its frame isn't its real size.
        if view.bounds.size != laidOut { laidOut = view.bounds.size; fit() }
    }

    // MARK: The picture

    private func load() {
        if isVault {
            loading = Task { [weak self, id] in
                var image = await VaultCopies.image(id, side: 2000)
                if image == nil { image = await AssetThumbnail.load(id, side: 1400) }
                guard !Task.isCancelled else { return }
                self?.arrived(image, isFinal: true)
            }
            return
        }
        guard let asset else { arrived(nil, isFinal: true); return }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2600, height: 2600), contentMode: .aspectFit, options: options) { [weak self] image, info in
            let isRough = info?[PHImageResultIsDegradedKey] as? Bool ?? false
            self?.arrived(image, isFinal: !isRough)
        }
    }

    private func arrived(_ image: UIImage?, isFinal: Bool) {
        if let image, isFinal || picture.image == nil { set(image) }
        if isFinal { spinner.stopAnimating(); problem.isHidden = picture.image != nil }
    }

    private func set(_ image: UIImage) {
        let old = picture.image?.size
        picture.image = image
        spinner.stopAnimating()
        // The sharp one takes over without losing your place if you've already zoomed in.
        if let old, abs(old.width / old.height - image.size.width / image.size.height) < 0.02 { return }
        fit()
    }

    private func fit() {
        guard let size = picture.image?.size, size.width > 0, size.height > 0, view.bounds.width > 0 else { return }
        scroll.zoomScale = 1
        let fitted = AVMakeRect(aspectRatio: size, insideRect: view.bounds).size
        content.frame = CGRect(origin: .zero, size: fitted)
        scroll.contentSize = fitted
        centre()
    }

    private func centre() {
        let space = scroll.bounds.size, size = scroll.contentSize
        let side = max(0, (space.width - size.width) / 2), top = max(0, (space.height - size.height) / 2)
        scroll.contentInset = UIEdgeInsets(top: top, left: side, bottom: top, right: side)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture.image == nil ? nil : content }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }
    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { state.controller?.hideBars() }

    func unzoom() { scroll.setZoomScale(1, animated: false) }

    /// Fills the screen around the spot you tapped, or goes back.
    func doubleTapped(at point: CGPoint) {
        guard picture.image != nil else { return }
        if isZoomed { scroll.setZoomScale(1, animated: true); return }
        let fills = max(view.bounds.width / content.bounds.width, view.bounds.height / content.bounds.height)
        let scale = min(scroll.maximumZoomScale, max(2.2, fills)), spot = content.convert(point, from: view)
        let size = CGSize(width: view.bounds.width / scale, height: view.bounds.height / scale)
        state.controller?.hideBars()
        scroll.zoom(to: CGRect(x: spot.x - size.width / 2, y: spot.y - size.height / 2, width: size.width, height: size.height), animated: true)
    }

    // MARK: Video

    /// It's the one on screen now. Videos start by themselves, silent unless you've turned the sound on.
    func arrive() {
        isCurrent = true
        state.isVideo = isVideo
        state.isPlaying = false; state.time = 0; state.length = asset?.duration ?? 0
        if isVideo { wantsToPlay = true; prepare() }
    }

    func leave() {
        isCurrent = false; wantsToPlay = false
        preparing?.cancel(); preparing = nil
        player?.pause()
        if let clock { player?.removeTimeObserver(clock) }
        clock = nil
        watching.forEach(NotificationCenter.default.removeObserver); watching = []
        screen.video.player = nil
        screen.isHidden = true
        player = nil
    }

    private func prepare() {
        guard player == nil, preparing == nil else { return }
        let movie = isVault ? VaultCopies.movie(id) : nil, asset = asset
        preparing = Task { [weak self] in
            var item = movie.map { AVPlayerItem(url: $0) }
            if item == nil, let asset {
                let options = PHVideoRequestOptions()
                options.isNetworkAccessAllowed = true
                options.deliveryMode = .automatic
                item = await PhotoLoader.request(timeout: 60) { finish in
                    PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in finish(item) }
                }
            }
            guard !Task.isCancelled, let self, self.isCurrent else { return }
            self.preparing = nil
            guard let item else { self.state.isVideo = false; return }
            self.start(item)
        }
    }

    private func start(_ item: AVPlayerItem) {
        let player = AVPlayer(playerItem: item)
        self.player = player
        player.isMuted = state.isMuted
        screen.video.player = player
        screen.video.videoGravity = .resizeAspect
        screen.isHidden = false
        reachedEnd = false
        clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self, self.isCurrent else { return }
                if !self.isScrubbing { self.state.time = now.seconds }
                if let length = self.player?.currentItem?.duration.seconds, length.isFinite, length > 0, self.state.length != length { self.state.length = length }
            }
        }
        watching.append(NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reachedEnd = true; self?.state.isPlaying = false }
        })
        watching.append(NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
        })
        if wantsToPlay { play() }
    }

    func play() {
        wantsToPlay = true
        guard let player else { prepare(); return }
        Self.useSound(!state.isMuted)
        if reachedEnd { reachedEnd = false; player.seek(to: .zero) }
        player.play()
        state.isPlaying = true
    }

    func pause() { wantsToPlay = false; player?.pause(); if isCurrent { state.isPlaying = false } }

    func mute(_ isMuted: Bool) {
        if !isMuted { Self.useSound(true) }
        player?.isMuted = isMuted
    }

    /// With the sound off, whatever you're listening to carries on.
    static func useSound(_ on: Bool) { try? AVAudioSession.sharedInstance().setCategory(on ? .playback : .ambient) }

    private var isScrubbing = false, isSeeking = false, seekTo: Double?

    func scrub(to seconds: Double) {
        guard player != nil else { return }
        if !isScrubbing { isScrubbing = true; wasPlaying = state.isPlaying; player?.pause(); state.isPlaying = false }
        reachedEnd = false
        state.time = seconds
        seekTo = seconds
        seek()
    }

    /// One at a time, always to the latest spot, so it keeps up with your finger.
    private func seek() {
        guard !isSeeking, let target = seekTo, let player else { return }
        seekTo = nil; isSeeking = true
        let slack = CMTime(value: 1, timescale: 30)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: slack, toleranceAfter: slack) { [weak self] _ in
            Task { @MainActor in self?.isSeeking = false; self?.seek() }
        }
    }

    func endScrub() {
        guard isScrubbing else { return }
        isScrubbing = false
        if wasPlaying { play() }
    }
}
