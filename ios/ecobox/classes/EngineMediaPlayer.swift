import Foundation
@preconcurrency import AVFoundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AVFAudio)
@preconcurrency import AVFAudio
#endif

/// Media player backed by AVAudioEngine/AVAudioPlayerNode, suitable for audio effects.
public final class EngineMediaPlayer: NSObject, MediaPlayerProtocol, EffectsConfigurable {
    private(set) public var media: Media

    // Engine components
private let audioEngine = AudioEngine()
    nonisolated(unsafe) private var audioFile: AVAudioFile?

    // Playback state
    nonisolated(unsafe) private var sampleRate: Double = 44100
    nonisolated(unsafe) private var fileLengthFrames: AVAudioFramePosition = 0
    nonisolated(unsafe) private var seekBaseSeconds: TimeInterval = 0 { // last scheduled start time in seconds
        didSet { lastKnownSeconds = seekBaseSeconds }
    }
    /// Last position read while the node was rendering. The node clock is unreadable once
    /// the node is paused or the system stops the engine (interruption, route change), and
    /// by the time we are told about those it is too late to ask — so remember it.
    nonisolated(unsafe) private var lastKnownSeconds: TimeInterval = 0
    nonisolated(unsafe) private var isScheduled = false
    nonisolated(unsafe) private var lastFileFormat: AVAudioFormat?
    private var currentSpeed: Float = 1.0
    nonisolated(unsafe) private var logCount = 0
    nonisolated(unsafe) private var loggedContexts: Set<String> = []
    nonisolated(unsafe) private var lastScheduleKind = ""
    private let streamQueue = DispatchQueue(label: "EngineMediaPlayer.Stream", qos: .userInitiated)
    nonisolated(unsafe) private var streaming = false
    nonisolated(unsafe) private var bufferSizeFrames: AVAudioFrameCount = 32768 // ~0.68s at 48k mono
    nonisolated(unsafe) private var prebufferCount: Int = 8
    nonisolated(unsafe) private var scheduledBuffers: Int = 0
    nonisolated(unsafe) private var eofPending = false
    nonisolated(unsafe) private var reconfiguringEffects = false
    private var sessionObserver: AudioSessionObserver?
    /// True while the user wants audio running; `playerNode.isPlaying` can't answer that
    /// once the system has stopped the engine underneath it.
    nonisolated(unsafe) private var wantsPlayback = false
    private var resumeAfterInterruption = false
    private var configurationResumeTask: Task<Void, Never>?

    // Event callbacks
    nonisolated(unsafe) public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    nonisolated(unsafe) public var onSeek: ((TimeInterval) -> Void)?
    nonisolated(unsafe) public var onFinished: (() -> Void)?
    public var onInterruptionBegan: (() -> Void)?
    public var onInterruptionEnded: (() -> Void)?

    // MARK: - Public computed
    public var isPlaying: Bool {
        audioEngine.playerNode.isPlaying
    }

    nonisolated public var duration: TimeInterval {
        guard sampleRate > 0 else { return 0 }
        return Double(fileLengthFrames) / sampleRate
    }

    nonisolated public var currentTime: TimeInterval {
        guard let nodeTime = audioEngine.playerNode.lastRenderTime,
              let playerTime = audioEngine.playerNode.playerTime(forNodeTime: nodeTime) else {
            return lastKnownSeconds
        }
        let base = seekBaseSeconds
        let progressed = Double(playerTime.sampleTime) / playerTime.sampleRate
        // Clamp to natural duration
        let cur = min(max(0, base + progressed), duration)
        // Skip the cache if a seek moved the base while this was being computed.
        if base == seekBaseSeconds { lastKnownSeconds = cur }
        return cur
    }

    // MARK: - Init
    public required init(media: Media) {
        self.media = media
        super.init()
        prepareAudioSessionObservers()
        lastKnownSeconds = media.currentPosition
        loadFile(media.filePath)
        configureEngine()
        applyVolume(media.volume)
        applySpeed(media.speed)
        // Apply stored effects
        audioEngine.apply(settings: EffectsSettingsStore.load())
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(effectsDidChange(_:)),
            name: EffectsSettingsStore.didChangeNotification,
            object: nil
        )
        // Honor initial position passed by the view (from metadata preload)
        seekBaseSeconds = media.currentPosition
    }

    nonisolated deinit {
        NotificationCenter.default.removeObserver(self)
        audioEngine.stop()
    }

    // MARK: - Setup
    private func loadFile(_ url: URL) {
        do {
            let playbackURL = PlaybackURLCompat.playableURL(for: url)
            let file = try AVAudioFile(forReading: playbackURL)
            audioFile = file
            sampleRate = file.processingFormat.sampleRate
            fileLengthFrames = file.length
            lastFileFormat = file.processingFormat
            // Rely on system audio session configuration from app setup; avoid forcing sample rate here
            // Configure engine chain using the file's processing format (sample rate/channels)
            audioEngine.setProcessingFormat(file.processingFormat)
            logEngineState(context: "loadFile")
        } catch {
            audioFile = nil
            sampleRate = 44100
            fileLengthFrames = 0
            #if DEBUG
            print("EngineMediaPlayer load error:", error)
            #endif
        }
    }

    private func configureEngine() {
        audioEngine.configureGraphIfNeeded()
        // Instantiate compressor before starting engine to avoid mid-flight rewiring.
        let initialEffects = EffectsSettingsStore.load()
        if initialEffects.compressorEnabled {
            audioEngine.instantiateAndInsertCompressorIfAvailable { [weak self] in
                guard let self else { return }
                // Start engine after compressor (if any) is attached and graph is settled
                do { try self.audioEngine.startIfNeeded() } catch {
                    #if DEBUG
                    print("Engine start error:", error)
                    #endif
                }
            }
        } else {
            // No compressor: start engine immediately
            do { try audioEngine.startIfNeeded() } catch {
                #if DEBUG
                print("Engine start error:", error)
                #endif
            }
        }
    }

    private func applyVolume(_ volume: Float) {
        audioEngine.playerNode.volume = clamp(volume, min: 0, max: 1)
    }

    private func applySpeed(_ speed: Float) {
        // AVAudioUnitTimePitch rate: default 1.0, enforce shared 0.5x–2.0x range
        let r = clamp(speed, min: 0.5, max: 2.0)
        currentSpeed = r
        audioEngine.timePitch.rate = r
    }

    nonisolated private func startStreamingFromCurrentPosition() {
        let startSeconds = clamp(seekBaseSeconds, min: 0, max: duration)
        let startFrame = AVAudioFramePosition(startSeconds * sampleRate)
        streamQueue.async { [weak self] in
            guard let self else { return }
            guard let file = self.audioFile else { return }
            self.streaming = true
            self.isScheduled = true
            file.framePosition = startFrame
            self.scheduledBuffers = 0
            self.eofPending = false
            while self.streaming && self.scheduledBuffers < self.prebufferCount {
                if !self.scheduleNextBuffer() { break }
            }
            self.lastScheduleKind = "stream"
            self.logEngineState(context: "scheduled_stream")
        }
    }

    @discardableResult
    nonisolated private func scheduleNextBuffer() -> Bool {
        guard let file = audioFile else { return false }
        let format = file.processingFormat
        let capacity = bufferSizeFrames
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return false }
        do {
            try file.read(into: buf, frameCount: capacity)
        } catch {
            print("[EngineLog] read error: \(error)")
            // Read error often indicates EOF; mark pending so onFinished fires
            eofPending = true
            return false
        }
        let frames = buf.frameLength
        if frames == 0 {
            // Reached EOF; do not schedule an empty buffer. Mark pending EOF and let the
            // completion of the last scheduled real buffer trigger onFinished.
            eofPending = true
            return false
        }
        scheduledBuffers += 1
        audioEngine.playerNode.scheduleBuffer(buf, at: nil, options: []) { [weak self] in
            guard let self else { return }
            self.streamQueue.async {
                self.scheduledBuffers = max(0, self.scheduledBuffers - 1)
                // Opportunistically persist position during playback
                self.onSeek?(self.currentTime)
                if self.streaming {
                    while self.scheduledBuffers < self.prebufferCount {
                        if !self.scheduleNextBuffer() { break }
                    }
                    // If no more buffers could be scheduled and EOF is pending and queue drained, finish.
                    if self.eofPending && self.scheduledBuffers == 0 {
                        self.streaming = false
                        self.wantsPlayback = false
                        self.onFinished?()
                    }
                }
            }
        }
        return true
    }

    // MARK: - Controls
    public func play() {
        guard audioFile != nil else { return }
        configurationResumeTask?.cancel()
        resumeAfterInterruption = false
        wantsPlayback = true
        do { try audioEngine.startIfNeeded() } catch {
            print("[EngineLog] startIfNeeded error: \(error)")
            // If engine fails to start (e.g., -10868), rebuild graph and retry once
            if let fmt = self.lastFileFormat {
                audioEngine.stop()
                audioEngine.engine.reset()
                audioEngine.configureGraphIfNeeded()
                audioEngine.setProcessingFormat(fmt)
                do { try audioEngine.startIfNeeded() } catch {
                    print("[EngineLog] restart after reset failed: \(error)")
                }
            }
        }
        if !isScheduled {
            // Try to honor saved resume position from metadata before starting
            preloadSavedPositionSync()
            // Synchronously prebuffer before starting playback to avoid initial underrun
            let startSeconds = clamp(seekBaseSeconds, min: 0, max: duration)
            let startFrame = AVAudioFramePosition(startSeconds * sampleRate)
            // Background task removed to satisfy actor isolation; QoS on streamQueue still helps background scheduling.
            streamQueue.sync {
                guard let file = self.audioFile else { return }
                self.streaming = true
                self.isScheduled = true
                file.framePosition = startFrame
                self.scheduledBuffers = 0
                while self.streaming && self.scheduledBuffers < self.prebufferCount {
                    if !self.scheduleNextBuffer() { break }
                }
                self.lastScheduleKind = "stream"
            }
            // No background task to end (see note above).
            logEngineState(context: "scheduled_stream")
        } else {
            // Resume after a pause: allow completions to schedule further buffers
            streaming = true
            if scheduledBuffers == 0 {
                // If queue drained while paused, restart streaming from current position
                let resumeFrom = currentTime
                audioEngine.playerNode.stop()
                audioEngine.playerNode.reset()
                seekBaseSeconds = clamp(resumeFrom, min: 0, max: duration)
                startStreamingFromCurrentPosition()
            }
        }
        // Emit initial seek position so the UI persists it before onPlay, avoiding clobbering with 0
        onSeek?(seekBaseSeconds)
        audioEngine.playerNode.play()
        onPlay?()
        logEngineState(context: "play")
    }

    // Best-effort synchronous fetch of saved resume position so we start near the last known point.
    private func preloadSavedPositionSync(timeout: TimeInterval = 0.2) {
        if seekBaseSeconds > 0 { return }
        let group = DispatchGroup()
        var resumePos: TimeInterval?
        group.enter()
        Task {
            do {
                if let svc = try? SwiftDataMetadataService() {
                    if let meta = try await svc.getMetadata(for: media.filePath) {
                        resumePos = meta.lastPlayedPosition
                    }
                }
            } catch { /* ignore */ }
            group.leave()
        }
        _ = group.wait(timeout: .now() + timeout)
        if let pos = resumePos, pos.isFinite, pos > 0.25 { // skip tiny offsets
            let clamped = clamp(pos, min: 0, max: duration)
            seekBaseSeconds = clamped
            media.currentPosition = clamped
        }
    }

    public func pause() {
        configurationResumeTask?.cancel()
        resumeAfterInterruption = false
        wantsPlayback = false
        // Capture position BEFORE pausing, as currentTime relies on lastRenderTime which becomes stale after pause
        let position = currentTime
        audioEngine.playerNode.pause()
        media.currentPosition = position
        onPause?()
        streaming = false
    }

    public func stop() {
        // Fully stop playback and clear scheduling so we can restart cleanly later
        configurationResumeTask?.cancel()
        resumeAfterInterruption = false
        wantsPlayback = false
        let cur = currentTime
        streaming = false
        isScheduled = false
        scheduledBuffers = 0
        eofPending = false
        audioEngine.playerNode.stop()
        audioEngine.playerNode.reset()
        audioEngine.stop()
        audioEngine.engine.reset()
        media.currentPosition = cur
        onPause?()
    }

    public func seek(to time: TimeInterval) {
        let clamped = clamp(time, min: 0, max: duration)
        let wasPlaying = isPlaying
        audioEngine.playerNode.stop()
        audioEngine.playerNode.reset()
        seekBaseSeconds = clamped
        media.currentPosition = clamped
        isScheduled = false
        streaming = false
        startStreamingFromCurrentPosition()
        if wasPlaying { audioEngine.playerNode.play() }
        onSeek?(clamped)
    }

    public func setVolume(_ volume: Float) {
        let v = clamp(volume, min: 0, max: 1)
        media.volume = v
        applyVolume(v)
    }

    public func setSpeed(_ speed: Float) {
        let r = clamp(speed, min: 0.5, max: 2.0)
        media.speed = r
        applySpeed(r)
    }

    // MARK: - Audio session events
    private func prepareAudioSessionObservers() {
        sessionObserver = AudioSessionObserver(
            onInterruptionBegan: { [weak self] in self?.interruptionBegan() },
            onInterruptionEnded: { [weak self] shouldResume in self?.interruptionEnded(shouldResume: shouldResume) },
            onOutputDeviceLost: { [weak self] in self?.outputDeviceLost() }
        )
        // The engine stops itself when the hardware format changes (new route, sample
        // rate switch) and stays silent until someone restarts it.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(engineConfigurationDidChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: audioEngine.engine
        )
    }

    /// The system stopped the engine under us. Drop everything that was scheduled and
    /// park at the last known position, so the next `play()` reschedules from there
    /// instead of trusting a node queue that no longer plays. Only touches the player
    /// node — the effects graph stays wired.
    private func parkAfterEngineStop() {
        let position = currentTime
        streaming = false
        isScheduled = false
        scheduledBuffers = 0
        eofPending = false
        audioEngine.playerNode.stop()
        seekBaseSeconds = position
        media.currentPosition = position
    }

    private func interruptionBegan() {
        let wasPlaying = wantsPlayback
        configurationResumeTask?.cancel()
        parkAfterEngineStop()
        wantsPlayback = false
        resumeAfterInterruption = wasPlaying
        onInterruptionBegan?()
        if wasPlaying { onPause?() }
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
        configurationResumeTask?.cancel()
        if wantsPlayback { pause() }
    }

    @objc nonisolated private func engineConfigurationDidChange(_ note: Notification) {
        // Posted on an arbitrary thread.
        Task { @MainActor [weak self] in self?.handleEngineConfigurationChange() }
    }

    private func handleEngineConfigurationChange() {
        // The live compressor rewire stops and restarts the engine on its own.
        guard !reconfiguringEffects else { return }
        let wasPlaying = wantsPlayback
        parkAfterEngineStop()
        guard wasPlaying else { return }
        // Unplugging headphones produces this *and* a route change, in either order.
        // Wait a beat so the route-change pause can land first; otherwise playback
        // would restart on the speaker for an instant before being paused.
        configurationResumeTask?.cancel()
        configurationResumeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled, self.wantsPlayback else { return }
            self.play()
        }
    }

    // MARK: - EffectsConfigurable
    public func applyEffects(_ settings: EffectsSettings) {
        // Apply parameters only; avoid rewiring during idle/scheduling to prevent invalid states
        audioEngine.apply(settings: settings)
    }

    @objc private func effectsDidChange(_ note: Notification) {
        let s = EffectsSettingsStore.load()
        audioEngine.apply(settings: s)
        // If compressor toggled on mid-playback, do a safe pause → rewire → prebuffer → resume.
        if s.compressorEnabled {
            if isPlaying || streaming || isScheduled {
                applyCompressorChangeLive(enabled: true)
            } else {
                audioEngine.instantiateAndInsertCompressorIfAvailable()
            }
        }
    }

    // Safely rebuild engine graph to insert/remove compressor during playback.
    private func applyCompressorChangeLive(enabled: Bool) {
        if reconfiguringEffects { return }
        reconfiguringEffects = true
        let resume = isPlaying || streaming
        let resumeTime = currentTime
        // Stop scheduling and player cleanly
        streaming = false
        isScheduled = false
        scheduledBuffers = 0
        eofPending = false
        audioEngine.playerNode.stop()
        audioEngine.playerNode.reset()
        // Persist position for resume
        seekBaseSeconds = resumeTime
        media.currentPosition = resumeTime
        // Fully stop engine before rewiring to avoid -10868
        audioEngine.stop()
        audioEngine.engine.reset()
        let fmt = lastFileFormat
        if enabled {
            audioEngine.instantiateAndInsertCompressorIfAvailable { [weak self] in
                guard let self else { return }
                if let f = fmt { self.audioEngine.setProcessingFormat(f) }
                do { try self.audioEngine.startIfNeeded() } catch { print("[EngineLog] start after comp insert:", error) }
                self.startStreamingFromCurrentPosition()
                if resume { self.audioEngine.playerNode.play(); self.onPlay?() }
                self.reconfiguringEffects = false
            }
        } else {
            // Currently we keep compressor in chain but bypass it; still rebuild for consistent state
            if let f = fmt { audioEngine.setProcessingFormat(f) }
            do { try audioEngine.startIfNeeded() } catch { print("[EngineLog] start after comp disable:", error) }
            startStreamingFromCurrentPosition()
            if resume { audioEngine.playerNode.play(); onPlay?() }
            reconfiguringEffects = false
        }
    }

    // MARK: - Utils
    nonisolated private func clamp<T: Comparable>(_ value: T, min: T, max: T) -> T {
        if value < min { return min }
        if value > max { return max }
        return value
    }

    private func shouldDirectPass(settings: EffectsSettings) -> Bool {
        let noEQ = settings.eqEnabled == false && settings.lowCutEnabled == false
        let noRev = settings.reverbEnabled == false
        let noComp = settings.compressorEnabled == false
        let unitySpeed = abs(currentSpeed - 1.0) < 0.0001
        return noEQ && noRev && noComp && unitySpeed
    }

    // private func rewire(...) disabled to avoid transient disconnects during playback

    nonisolated private func logEngineState(context: String) {
        guard logCount < 6 else { return }
        guard !loggedContexts.contains(context) else { return }
        loggedContexts.insert(context)
        logCount += 1
        let engine = audioEngine.engine
        let mixerFmt = engine.mainMixerNode.outputFormat(forBus: 0)
        let fileSR = lastFileFormat?.sampleRate ?? sampleRate
        let fileCH = Int(lastFileFormat?.channelCount ?? 0)
        let mixSR = mixerFmt.sampleRate
        let mixCH = Int(mixerFmt.channelCount)
        let curStr = String(format: "%.3f", currentTime)
        let durStr = String(format: "%.3f", duration)
        print("[EngineLog] ctx=\(context) running=\(engine.isRunning) nodePlaying=\(audioEngine.playerNode.isPlaying) scheduled=\(isScheduled) schedKind=\(lastScheduleKind) cur=\(curStr) dur=\(durStr) fileSR=\(fileSR) fileCH=\(fileCH) mixSR=\(mixSR) mixCH=\(mixCH)")
    }
}

// This type is used only from the main/UI context; mark unchecked for Sendable closures used by DispatchQueue.
extension EngineMediaPlayer: @unchecked Sendable {}
