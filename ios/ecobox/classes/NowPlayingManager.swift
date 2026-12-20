import Foundation
import MediaPlayer

@MainActor
final class NowPlayingManager {
    static let shared = NowPlayingManager()

    private var onPlay: (() -> Void)?
    private var onPause: (() -> Void)?
    private var onSeekBy: ((TimeInterval) -> Void)?
    private var onSeekTo: ((TimeInterval) -> Void)?
    private var onNextFile: (() -> Void)?
    private var onPreviousFile: (() -> Void)?
    private var lastRate: Float = 0

    // Book (TTS) mode — position is a chunk index, not seconds.
    private var onNextChunk: (() -> Void)?
    private var onPrevChunk: (() -> Void)?
    private var onNextHeading: (() -> Void)?
    private var onPrevHeading: (() -> Void)?
    private var onSeekToChunk: ((Int) -> Void)?
    private var bookTitle: String = ""

    // Special sentinel value for "file/chapter" seek mode (matches FilePlaybackView)
    private static let seekByFileValue: TimeInterval = -1

    private init() {}

    /// Reads the remote seek interval from UserDefaults
    private var remoteSeekInterval: TimeInterval {
        UserDefaults.standard.double(forKey: "remoteSeekInterval").magnitude > 0
            ? UserDefaults.standard.double(forKey: "remoteSeekInterval")
            : 30 // default
    }

    func configure(
        fileURL: URL,
        title: String? = nil,
        duration: TimeInterval,
        onPlay: @escaping () -> Void,
        onPause: @escaping () -> Void,
        onSeekBy: @escaping (TimeInterval) -> Void,
        onSeekTo: @escaping (TimeInterval) -> Void,
        onNextFile: (() -> Void)? = nil,
        onPreviousFile: (() -> Void)? = nil
    ) {
        self.onPlay = onPlay
        self.onPause = onPause
        self.onSeekBy = onSeekBy
        self.onSeekTo = onSeekTo
        self.onNextFile = onNextFile
        self.onPreviousFile = onPreviousFile

        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = title ?? fileURL.lastPathComponent
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        let cmd = MPRemoteCommandCenter.shared()
        cmd.playCommand.isEnabled = true
        cmd.pauseCommand.isEnabled = true
        cmd.togglePlayPauseCommand.isEnabled = true
        cmd.changePlaybackPositionCommand.isEnabled = true
        cmd.skipForwardCommand.isEnabled = true
        cmd.skipBackwardCommand.isEnabled = true
        cmd.nextTrackCommand.isEnabled = true
        cmd.previousTrackCommand.isEnabled = true

        // Configure skip intervals based on setting (unless in file/chapter mode)
        let interval = remoteSeekInterval
        if interval > 0 {
            cmd.skipForwardCommand.preferredIntervals = [NSNumber(value: interval)]
            cmd.skipBackwardCommand.preferredIntervals = [NSNumber(value: interval)]
        } else {
            // File/chapter mode: use 30s as visual indicator but actual behavior is handled by callbacks
            cmd.skipForwardCommand.preferredIntervals = [30]
            cmd.skipBackwardCommand.preferredIntervals = [30]
        }

        cmd.playCommand.addTarget { [weak self] _ in self?.onPlay?(); return .success }
        cmd.pauseCommand.addTarget { [weak self] _ in self?.onPause?(); return .success }
        cmd.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.lastRate > 0 {
                self.onPause?()
            } else {
                self.onPlay?()
            }
            return .success
        }
        cmd.changePlaybackPositionCommand.addTarget { [weak self] evt in
            guard let e = evt as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let current = e.positionTime
            self?.onSeekTo?(current)
            return .success
        }
        cmd.skipForwardCommand.addTarget { [weak self] evt in
            guard let self else { return .commandFailed }
            let seekInterval = self.remoteSeekInterval
            if seekInterval < 0 {
                // File/chapter mode
                self.onNextFile?()
            } else {
                let e = evt as? MPSkipIntervalCommandEvent
                self.onSeekBy?(TimeInterval(e?.interval ?? seekInterval))
            }
            return .success
        }
        cmd.skipBackwardCommand.addTarget { [weak self] evt in
            guard let self else { return .commandFailed }
            let seekInterval = self.remoteSeekInterval
            if seekInterval < 0 {
                // File/chapter mode
                self.onPreviousFile?()
            } else {
                let e = evt as? MPSkipIntervalCommandEvent
                self.onSeekBy?(-TimeInterval(e?.interval ?? seekInterval))
            }
            return .success
        }
        cmd.nextTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            let seekInterval = self.remoteSeekInterval
            if seekInterval < 0 {
                // File/chapter mode
                self.onNextFile?()
            } else {
                self.onSeekBy?(seekInterval)
            }
            return .success
        }
        cmd.previousTrackCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            let seekInterval = self.remoteSeekInterval
            if seekInterval < 0 {
                // File/chapter mode
                self.onPreviousFile?()
            } else {
                self.onSeekBy?(-seekInterval)
            }
            return .success
        }
    }

    func configureLiveStream(title: String, onPlay: @escaping () -> Void, onPause: @escaping () -> Void) {
        self.onPlay = onPlay
        self.onPause = onPause
        self.onSeekBy = nil
        self.onSeekTo = nil

        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = title
        info[MPMediaItemPropertyPlaybackDuration] = 0
        info[MPNowPlayingInfoPropertyIsLiveStream] = true
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        let cmd = MPRemoteCommandCenter.shared()
        cmd.playCommand.isEnabled = true
        cmd.pauseCommand.isEnabled = true
        cmd.togglePlayPauseCommand.isEnabled = true
        cmd.changePlaybackPositionCommand.isEnabled = false
        cmd.skipForwardCommand.isEnabled = false
        cmd.skipBackwardCommand.isEnabled = false
        cmd.nextTrackCommand.isEnabled = false
        cmd.previousTrackCommand.isEnabled = false

        cmd.playCommand.addTarget { [weak self] _ in self?.onPlay?(); return .success }
        cmd.pauseCommand.addTarget { [weak self] _ in self?.onPause?(); return .success }
        cmd.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.lastRate > 0 {
                self.onPause?()
            } else {
                self.onPlay?()
            }
            return .success
        }
    }

    /// Configure the lock screen for a TTS book. Position is expressed in **chunks**:
    /// the playback "duration" is the total chunk count and the elapsed time is the
    /// current chunk index, so the scrubber moves sentence-by-sentence. Next/previous
    /// track jump headings (chapters); skip forward/back step one sentence.
    func configureBook(
        title: String,
        currentHeading: String,
        totalChunks: Int,
        onPlay: @escaping () -> Void,
        onPause: @escaping () -> Void,
        onNextChunk: @escaping () -> Void,
        onPrevChunk: @escaping () -> Void,
        onNextHeading: @escaping () -> Void,
        onPrevHeading: @escaping () -> Void,
        onSeekToChunk: @escaping (Int) -> Void
    ) {
        self.bookTitle = title
        self.onPlay = onPlay
        self.onPause = onPause
        self.onNextChunk = onNextChunk
        self.onPrevChunk = onPrevChunk
        self.onNextHeading = onNextHeading
        self.onPrevHeading = onPrevHeading
        self.onSeekToChunk = onSeekToChunk

        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = currentHeading.isEmpty ? title : currentHeading
        info[MPMediaItemPropertyAlbumTitle] = title
        info[MPMediaItemPropertyPlaybackDuration] = TimeInterval(max(totalChunks, 0))
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info

        let cmd = MPRemoteCommandCenter.shared()
        cmd.playCommand.isEnabled = true
        cmd.pauseCommand.isEnabled = true
        cmd.togglePlayPauseCommand.isEnabled = true
        cmd.changePlaybackPositionCommand.isEnabled = true
        cmd.skipForwardCommand.isEnabled = true
        cmd.skipBackwardCommand.isEnabled = true
        cmd.skipForwardCommand.preferredIntervals = [1]
        cmd.skipBackwardCommand.preferredIntervals = [1]
        cmd.nextTrackCommand.isEnabled = true
        cmd.previousTrackCommand.isEnabled = true

        cmd.playCommand.addTarget { [weak self] _ in self?.onPlay?(); return .success }
        cmd.pauseCommand.addTarget { [weak self] _ in self?.onPause?(); return .success }
        cmd.togglePlayPauseCommand.addTarget { [weak self] _ in
            guard let self else { return .commandFailed }
            if self.lastRate > 0 { self.onPause?() } else { self.onPlay?() }
            return .success
        }
        cmd.changePlaybackPositionCommand.addTarget { [weak self] evt in
            guard let e = evt as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self?.onSeekToChunk?(Int(e.positionTime.rounded()))
            return .success
        }
        cmd.skipForwardCommand.addTarget { [weak self] _ in self?.onNextChunk?(); return .success }
        cmd.skipBackwardCommand.addTarget { [weak self] _ in self?.onPrevChunk?(); return .success }
        cmd.nextTrackCommand.addTarget { [weak self] _ in self?.onNextHeading?(); return .success }
        cmd.previousTrackCommand.addTarget { [weak self] _ in self?.onPrevHeading?(); return .success }
    }

    /// Update the book lock-screen position (chunk index) and chapter title.
    func updateBook(chunkIndex: Int, currentHeading: String, isPlaying: Bool) {
        lastRate = isPlaying ? 1 : 0
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = TimeInterval(max(chunkIndex, 0))
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPMediaItemPropertyTitle] = currentHeading.isEmpty ? bookTitle : currentHeading
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// `duration` is for streams, whose length is often unknown when `configure` runs.
    func update(elapsed: TimeInterval, rate: Float, duration: TimeInterval? = nil) {
        lastRate = rate
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        if let duration, duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func clear() {
        lastRate = 0
        onNextChunk = nil
        onPrevChunk = nil
        onNextHeading = nil
        onPrevHeading = nil
        onSeekToChunk = nil
        bookTitle = ""
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        let cmd = MPRemoteCommandCenter.shared()
        cmd.playCommand.removeTarget(nil)
        cmd.pauseCommand.removeTarget(nil)
        cmd.togglePlayPauseCommand.removeTarget(nil)
        cmd.changePlaybackPositionCommand.removeTarget(nil)
        cmd.skipForwardCommand.removeTarget(nil)
        cmd.skipBackwardCommand.removeTarget(nil)
        cmd.nextTrackCommand.removeTarget(nil)
        cmd.previousTrackCommand.removeTarget(nil)
    }
}
