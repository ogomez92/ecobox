import Foundation
import AVFoundation

public final class MediaPlayer: NSObject, MediaPlayerProtocol, AVAudioPlayerDelegate {
    private(set) public var media: Media
    private var player: AVAudioPlayer?
    private var sessionObserver: AudioSessionObserver?
    /// True while the user wants audio running. `player.isPlaying` can't answer that
    /// during an interruption: the system has already paused the player by then.
    private var wantsPlayback = false
    private var resumeAfterInterruption = false

    // Event callbacks for UI/Now Playing integration
    public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    public var onSeek: ((TimeInterval) -> Void)?
    public var onFinished: (() -> Void)?
    public var onInterruptionBegan: (() -> Void)?
    public var onInterruptionEnded: (() -> Void)?

    public var isPlaying: Bool {
        player?.isPlaying ?? false
    }

    public var duration: TimeInterval {
        player?.duration ?? 0
    }

    public var currentTime: TimeInterval {
        if let player { return player.currentTime }
        return media.currentPosition
    }

    public required init(media: Media) {
        self.media = media
        super.init()
        preparePlayer()
        sessionObserver = AudioSessionObserver(
            onInterruptionBegan: { [weak self] in self?.interruptionBegan() },
            onInterruptionEnded: { [weak self] shouldResume in self?.interruptionEnded(shouldResume: shouldResume) },
            onOutputDeviceLost: { [weak self] in self?.outputDeviceLost() }
        )
    }

    private func preparePlayer() {
        let playbackURL = PlaybackURLCompat.playableURL(for: media.filePath)
        do {
            player = try AVAudioPlayer(contentsOf: playbackURL)
            player?.delegate = self
            player?.enableRate = true
            player?.volume = clamp(media.volume, min: 0.0, max: 1.0)
            player?.rate = clamp(media.speed, min: 0.5, max: 2.0)
            player?.currentTime = media.currentPosition
            player?.prepareToPlay()
        } catch {
            player = nil
            #if DEBUG
            print("MediaPlayer prepare error:", error)
            #endif
        }
    }

    // MARK: - Controls

    public func play() {
        if player == nil { preparePlayer() }
        let started = player?.play() ?? false
        resumeAfterInterruption = false
        wantsPlayback = started
        if started { onPlay?() }
    }

    public func pause() {
        wantsPlayback = false
        resumeAfterInterruption = false
        guard let player else { return }
        if player.isPlaying { player.pause() }
        media.currentPosition = player.currentTime
        onPause?()
    }

    public func stop() {
        wantsPlayback = false
        resumeAfterInterruption = false
        guard let player else { return }
        if player.isPlaying { player.pause() }
        media.currentPosition = player.currentTime
        onPause?()
    }

    public func seek(to time: TimeInterval) {
        guard let player else { return }
        let clamped = clamp(time, min: 0, max: player.duration)
        player.currentTime = clamped
        media.currentPosition = clamped
        onSeek?(clamped)
    }

    public func setVolume(_ volume: Float) {
        let v = clamp(volume, min: 0.0, max: 1.0)
        media.volume = v
        player?.volume = v
    }

    public func setSpeed(_ speed: Float) {
        let r = clamp(speed, min: 0.5, max: 2.0)
        media.speed = r
        player?.enableRate = true
        player?.rate = r
    }

    // MARK: - AVAudioPlayerDelegate

    public func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        media.currentPosition = player.currentTime
        wantsPlayback = false
        onFinished?()
    }

    public func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        #if DEBUG
        print("MediaPlayer decode error:", error ?? NSError(domain: "MediaPlayer", code: -1))
        #endif
    }

    // MARK: - Audio session events
    // (The AVAudioPlayerDelegate interruption callbacks are deprecated and never
    // covered route changes; the session notifications are the supported path.)

    private func interruptionBegan() {
        let wasPlaying = wantsPlayback
        if wasPlaying {
            // The system already paused the player; this syncs state and tells the UI.
            pause()
        }
        resumeAfterInterruption = wasPlaying
        onInterruptionBegan?()
    }

    private func interruptionEnded(shouldResume: Bool) {
        let resume = resumeAfterInterruption && shouldResume
        resumeAfterInterruption = false
        if resume {
            try? AVAudioSession.sharedInstance().setActive(true)
            play()
        }
        onInterruptionEnded?()
    }

    private func outputDeviceLost() {
        // Also drops a pending post-interruption resume: never restart onto the speaker.
        resumeAfterInterruption = false
        if wantsPlayback { pause() }
    }

    // MARK: - Utils

    private func clamp<T: Comparable>(_ value: T, min: T, max: T) -> T {
        if value < min { return min }
        if value > max { return max }
        return value
    }
}
