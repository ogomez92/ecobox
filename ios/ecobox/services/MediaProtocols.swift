import Foundation

/// Distinguishes between local audiobook playback (file://), remote audiobook
/// streamed from an Ecobox server (http(s)://, seekable), and live radio streams
/// (http(s)://, non-seekable, refresh-on-resume).
public enum MediaKind: Sendable {
    case audiobookLocal
    case audiobookRemote
    case radio
}

public protocol Media {
    var filePath: URL { get }
    var volume: Float { get set }
    var speed: Float { get set }
    var currentPosition: TimeInterval { get set }
}

public protocol MediaPlayerProtocol: AnyObject {
    var isPlaying: Bool { get }
    var duration: TimeInterval { get }
    var currentTime: TimeInterval { get }

    init(media: Media)

    func play()
    func pause()
    func stop()
    func seek(to time: TimeInterval)

    func setVolume(_ volume: Float)
    func setSpeed(_ speed: Float)

    // Playback event hooks for UI/Now Playing integration
    var onPlay: (() -> Void)? { get set }
    var onPause: (() -> Void)? { get set }
    var onSeek: ((TimeInterval) -> Void)? { get set }
    var onFinished: (() -> Void)? { get set }
    var onInterruptionBegan: (() -> Void)? { get set }
    var onInterruptionEnded: (() -> Void)? { get set }

    // Capability flags
    var isAVPlayerBacked: Bool { get }
}

public extension MediaPlayerProtocol {
    var isAVPlayerBacked: Bool { false }
}

// Optional capability for players that support runtime audio effects configuration
public protocol EffectsConfigurable: AnyObject {
    func applyEffects(_ settings: EffectsSettings)
}
