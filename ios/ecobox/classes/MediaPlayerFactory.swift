import Foundation

public enum MediaPlayerMode {
    case standard  // AVAudioPlayer-based
    case effects   // AVAudioEngine-based
}

public struct MediaPlayerFactory {
    public init() {}

    public func make(media: Media, mode: MediaPlayerMode) -> MediaPlayerProtocol {
        switch mode {
        case .standard:
            // Prefer AVPlayer for m4b containers to avoid ExtAudioFile limitations
            let ext = media.filePath.pathExtension.lowercased()
            if ext == "m4b" {
                return AVPlayerMediaPlayer(media: media, kind: .audiobookLocal)
            }
            return MediaPlayer(media: media)
        case .effects:
            return EngineMediaPlayer(media: media)
        }
    }

    /// Builds a player for an HTTP-served audiobook. Always AVPlayer-backed (AVAudioPlayer
    /// cannot stream HTTP), and explicitly tagged `.audiobookRemote` so the player seeks to
    /// the resume position on init and does not refresh-on-resume the way live radio does.
    public func makeRemote(media: Media) -> MediaPlayerProtocol {
        AVPlayerMediaPlayer(media: media, kind: .audiobookRemote)
    }
}
