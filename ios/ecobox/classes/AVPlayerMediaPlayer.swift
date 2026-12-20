import Foundation
import AVFoundation

public final class AVPlayerMediaPlayer: NSObject, MediaPlayerProtocol {
    private(set) public var media: Media
    private var player: AVPlayer
    private var item: AVPlayerItem
    nonisolated(unsafe) private var timeObserver: Any?
    nonisolated(unsafe) private var statusObservation: NSKeyValueObservation?
    private var sessionObserver: AudioSessionObserver?
    /// True while the user wants audio running (set by `play()`, cleared by an explicit
    /// pause, the end of the item, or losing the output device).
    private var wantsPlayback = false
    /// Whether the last state reported through `onPlay`/`onPause` was "playing". AVPlayer
    /// pauses and resumes by itself on interruptions and route changes, so this is what
    /// lets those be reported exactly once.
    private var reportedPlaying = false
    private var resumeAfterInterruption = false
    private let kind: MediaKind
    private var isLiveStream: Bool { kind == .radio }

    // Event callbacks
    public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    public var onSeek: ((TimeInterval) -> Void)?
    public var onFinished: (() -> Void)?
    public var onInterruptionBegan: (() -> Void)?
    public var onInterruptionEnded: (() -> Void)?

    public var isPlaying: Bool {
        return player.rate > 0.0 && player.timeControlStatus == .playing
    }

    public var duration: TimeInterval {
        let d = item.duration
        if d.isIndefinite { return 0 }
        return CMTimeGetSeconds(d)
    }

    public var currentTime: TimeInterval {
        CMTimeGetSeconds(player.currentTime())
    }

    /// Why the item can't be played (unsupported format, server error…), if it can't.
    var failure: Error? { item.error }

    /// MediaPlayerProtocol-required init. Picks a `kind` from the URL scheme:
    /// file URLs → `.audiobookLocal`, http(s) URLs → `.radio` (legacy live-stream
    /// behavior). For seekable remote audiobooks, use the explicit-kind init below.
    public required convenience init(media: Media) {
        let kind: MediaKind = media.filePath.isFileURL ? .audiobookLocal : .radio
        self.init(media: media, kind: kind)
    }

    /// Designated init. Pass `.audiobookRemote` for HTTP-served audiobooks that should
    /// be treated as seekable (resume on init, no refresh-on-resume).
    public init(media: Media, kind: MediaKind) {
        self.media = media
        self.kind = kind
        let (assetURL, assetOptions) = AVPlayerMediaPlayer.prepareAssetURLAndOptions(from: media.filePath)
        let asset = AVURLAsset(url: assetURL, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        #if !os(watchOS)
        // Conservative buffering for better reliability on streams. The watch keeps the
        // system's own choice: it downloads in bursts so its radio can sleep in between.
        item.preferredForwardBufferDuration = 1
        #endif
        item.audioTimePitchAlgorithm = .spectral
        self.item = item
        self.player = AVPlayer(playerItem: item)
        super.init()
        self.player.volume = clamp(media.volume, min: 0, max: 1)
        self.player.automaticallyWaitsToMinimizeStalling = true
        // Seek to initial position
        if media.currentPosition > 0, !isLiveStream {
            let t = CMTime(seconds: media.currentPosition, preferredTimescale: 600)
            self.player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
        }
        // Observe end of playback
        NotificationCenter.default.addObserver(self, selector: #selector(itemDidEnd(_:)), name: .AVPlayerItemDidPlayToEndTime, object: item)
        // KVO may fire off the main thread; hop and read the live status there.
        statusObservation = self.player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.syncReportedState() }
        }
        sessionObserver = AudioSessionObserver(
            onInterruptionBegan: { [weak self] in self?.interruptionBegan() },
            onInterruptionEnded: { [weak self] shouldResume in self?.interruptionEnded(shouldResume: shouldResume) },
            onOutputDeviceLost: { [weak self] in self?.outputDeviceLost() }
        )
    }

    deinit {
        statusObservation?.invalidate()
        if let obs = timeObserver { player.removeTimeObserver(obs) }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Controls
    public func play() {
        // For live streams, optionally reconnect to the live edge when resuming after a pause.
        // This behavior is controlled by user settings (default: refetch on resume).
        if isLiveStream {
            let pauseResumeWithoutRefetch = UserDefaults.standard.bool(forKey: "radioPauseResumeWithoutRefetch")
            if pauseResumeWithoutRefetch == false {
                refreshLiveItem()
            }
        }
        // Ensure rate reflects desired speed (radio forced to 1x at caller)
        let rate = clamp(media.speed, min: 0.5, max: 2.0)
        wantsPlayback = true
        resumeAfterInterruption = false
        reportedPlaying = true
        player.play()
        player.rate = rate
        onPlay?()
    }

    public func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        reportedPlaying = false
        player.pause()
        media.currentPosition = currentTime
        onPause?()
    }

    public func stop() {
        wantsPlayback = false
        resumeAfterInterruption = false
        reportedPlaying = false
        player.pause()
        media.currentPosition = currentTime
        onPause?()
    }

    public func seek(to time: TimeInterval) {
        let t = CMTime(seconds: max(0, time), preferredTimescale: 600)
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.media.currentPosition = time
                self.onSeek?(time)
            }
        }
    }

    public func setVolume(_ volume: Float) {
        let v = clamp(volume, min: 0, max: 1)
        media.volume = v
        player.volume = v
    }

    public func setSpeed(_ speed: Float) {
        let r = clamp(speed, min: 0.5, max: 2.0)
        media.speed = r
        if isPlaying {
            player.rate = r
        }
    }

    public var isAVPlayerBacked: Bool { true }

    @objc private func itemDidEnd(_ note: Notification) {
        media.currentPosition = currentTime
        wantsPlayback = false
        reportedPlaying = false
        onFinished?()
    }

    // MARK: - Audio session events

    /// Reports pauses/resumes the player did on its own (interruption, output device
    /// removed, stream failure) so the UI and lock screen never show a stale state.
    private func syncReportedState() {
        switch player.timeControlStatus {
        case .paused:
            guard reportedPlaying else { return }
            reportedPlaying = false
            // Reaching the end also drops to `.paused`; `onFinished` owns that case, and
            // an `onPause` here would re-save the end position over its reset to 0.
            let total = duration
            if total > 0, currentTime >= total - 0.5 { return }
            media.currentPosition = currentTime
            onPause?()
        case .playing:
            guard !reportedPlaying else { return }
            reportedPlaying = true
            onPlay?()
        default:
            break // buffering: neither playing nor paused by anyone
        }
    }

    private func interruptionBegan() {
        resumeAfterInterruption = wantsPlayback
        syncReportedState()
        onInterruptionBegan?()
    }

    private func interruptionEnded(shouldResume: Bool) {
        let resume = resumeAfterInterruption && shouldResume
        resumeAfterInterruption = false
        // AVPlayer normally resumes by itself; only step in when it is still paused.
        if resume, player.timeControlStatus == .paused {
            try? AVAudioSession.sharedInstance().setActive(true)
            play()
        }
        onInterruptionEnded?()
    }

    private func outputDeviceLost() {
        // AVPlayer pauses itself here; make it explicit and drop any pending resume.
        resumeAfterInterruption = false
        guard wantsPlayback else { return }
        wantsPlayback = false
        player.pause()
        syncReportedState()
    }

    private func clamp<T: Comparable>(_ value: T, min: T, max: T) -> T {
        if value < min { return min }
        if value > max { return max }
        return value
    }

    private func refreshLiveItem() {
        // Replace the player item so playback rejoins at the live edge.
        // This avoids resuming from a large buffered delay after pause.
        let (assetURL, assetOptions) = AVPlayerMediaPlayer.prepareAssetURLAndOptions(from: media.filePath)
        let asset = AVURLAsset(url: assetURL, options: assetOptions)
        let newItem = AVPlayerItem(asset: asset)
        newItem.preferredForwardBufferDuration = 1
        newItem.audioTimePitchAlgorithm = .spectral
        NotificationCenter.default.removeObserver(self, name: .AVPlayerItemDidPlayToEndTime, object: self.item)
        self.item = newItem
        self.player.replaceCurrentItem(with: newItem)
        NotificationCenter.default.addObserver(self, selector: #selector(itemDidEnd(_:)), name: .AVPlayerItemDidPlayToEndTime, object: newItem)
    }
}

// This type is used only from the main/UI context; mark unchecked for Sendable
extension AVPlayerMediaPlayer: @unchecked Sendable {}

private extension AVPlayerMediaPlayer {
    /// Builds an AVURLAsset URL and options, injecting a Basic Authorization header when
    /// username/password are present in the URL's userinfo. The returned URL has userinfo removed
    /// to avoid leaking credentials, since the header will carry them.
    static func prepareAssetURLAndOptions(from url: URL) -> (URL, [String: Any]?) {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return (url, nil)
        }
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return (url, nil)
        }
        let hasUser = (comps.user?.isEmpty == false)
        // Password may be empty but still meaningful for Basic auth
        let user = comps.user ?? ""
        let pass = comps.password ?? ""
        if hasUser {
            let credential = "\(user):\(pass)"
            if let data = credential.data(using: .utf8) {
                let token = data.base64EncodedString()
                let headers = ["Authorization": "Basic \(token)"]
                // Remove userinfo from URL used to create the asset
                comps.user = nil
                comps.password = nil
                let cleanURL = comps.url ?? url
                // Use string literal key to avoid SDK symbol availability issues
                return (cleanURL, ["AVURLAssetHTTPHeaderFieldsKey": headers])
            }
        }
        return (url, nil)
    }
}
