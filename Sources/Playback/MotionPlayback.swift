import AVFoundation

@MainActor
public final class MotionPlayback: NSObject {
    public var onAvailabilityChange: ((Bool) -> Void)?
    public var onPlaybackStart: ((AVPlayerLayer) -> Void)?
    public private(set) var videoLayer: AVPlayerLayer?

    public var isEnabled = true {
        didSet {
            guard oldValue != isEnabled else { return }
            if isEnabled {
                pendingPreview = isWindowActive && isAvailable
                playIfNeeded()
            } else {
                stop()
            }
        }
    }

    public var isWindowActive = false {
        didSet {
            if isWindowActive {
                playIfNeeded()
            } else {
                stop()
            }
        }
    }

    private var pendingPreview = false
    private var photo: URL?
    private var clip: MotionPhoto?
    public var isAvailable: Bool { clip != nil }
    private var probe: Task<Void, Never>?
    private var press: Task<Void, Never>?

    private actor Scanner {
        func scan(_ url: URL) -> MotionPhoto? {
            Task.isCancelled ? nil : MotionPhoto.discover(url)
        }
    }
    private let scanner = Scanner()

    public func select(_ url: URL?) {
        guard photo != url else { return }
        stop()
        probe?.cancel()
        photo = url
        pendingPreview = false
        clip = nil
        onAvailabilityChange?(false)
        guard let url else { return }
        probe = Task { [weak self, scanner] in
            let result = await scanner.scan(url)
            guard !Task.isCancelled, let self else { return }
            self.clip = result
            self.onAvailabilityChange?(result != nil)
            self.pendingPreview = result != nil
            self.playIfNeeded()
        }
    }

    private func playIfNeeded() {
        guard pendingPreview, isWindowActive, isEnabled else { return }
        play()
    }

    public func beginPress() {
        guard isEnabled, isAvailable else { return }
        stop()
        press = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.play()
        }
    }

    private func play() {
        guard isEnabled, let clip else { return }
        pendingPreview = false
        let player = AVPlayer(url: clip.url)
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspectFill
        layer.masksToBounds = true
        for name in [AVPlayerItem.didPlayToEndTimeNotification, AVPlayerItem.failedToPlayToEndTimeNotification] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(self.finished(_:)), name: name, object: player.currentItem
            )
        }
        self.videoLayer = layer
        self.onPlaybackStart?(layer)
        player.play()
    }

    @objc private nonisolated func finished(_ note: Notification) {
        guard let item = note.object as? AVPlayerItem else { return }
        Task { @MainActor [weak self] in
            if self?.videoLayer?.player?.currentItem === item { self?.stop() }
        }
    }

    public func stop() {
        press?.cancel()
        press = nil
        guard let videoLayer else { return }
        NotificationCenter.default.removeObserver(self)
        videoLayer.player?.pause()
        videoLayer.player = nil
        videoLayer.removeFromSuperlayer()
        self.videoLayer = nil
    }
}
