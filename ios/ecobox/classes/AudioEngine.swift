import Foundation
@preconcurrency import AVFoundation
import AudioToolbox

/// Lightweight wrapper around AVAudioEngine graph for playback and effects.
public final class AudioEngine: @unchecked Sendable {
    nonisolated(unsafe) public let engine = AVAudioEngine()
    nonisolated(unsafe) public let playerNode = AVAudioPlayerNode()
    nonisolated(unsafe) public let timePitch = AVAudioUnitTimePitch()
    nonisolated(unsafe) public let eqUnit = AVAudioUnitEQ(numberOfBands: 6)
    nonisolated(unsafe) private var compressor: AVAudioUnitEffect?
    nonisolated(unsafe) public let reverb = AVAudioUnitReverb()
    nonisolated(unsafe) private let fxMixer = AVAudioMixerNode()
    nonisolated public static let compressorUnavailableNotification = Notification.Name("AudioEngine.compressorUnavailable")
    nonisolated(unsafe) private var lastSettings: EffectsSettings?
    nonisolated(unsafe) private var currentFormat: AVAudioFormat?

    nonisolated(unsafe) private var configured = false

    public init() {}

    /// Attaches nodes and prepares the graph. Actual connections are made once
    /// the file processing format is known (via setProcessingFormat).
    nonisolated public func configureGraphIfNeeded() {
        guard !configured else { return }
        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(eqUnit)
        engine.attach(reverb)
        engine.attach(fxMixer)
        let mainMixer = engine.mainMixerNode
        mainMixer.outputVolume = 1.0
        fxMixer.outputVolume = 1.0
        configured = true
    }

    nonisolated public func startIfNeeded() throws {
        configureGraphIfNeeded()
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    nonisolated public func stop() {
        playerNode.stop()
        engine.stop()
    }

    // MARK: - Effects application
    nonisolated public func apply(settings: EffectsSettings) {
        let previous = lastSettings
        // EQ bands mapping
        let bands = eqUnit.bands
        for (i, band) in bands.enumerated() {
            if i < settings.eqBands.count {
                let s = settings.eqBands[i]
                switch s.type {
                case .lowShelf: band.filterType = .lowShelf
                case .highShelf: band.filterType = .highShelf
                case .parametric: band.filterType = .parametric
                case .highPass: band.filterType = .highPass
                }
                band.frequency = s.frequency
                band.bandwidth = s.bandwidth
                band.gain = s.gain
                band.bypass = !settings.eqEnabled || s.bypass
            } else {
                band.bypass = true
            }
        }

        // Low cut option maps to first band if it's highPass
        if !bands.isEmpty {
            let b = bands[0]
            if b.filterType == .highPass {
                b.bypass = !settings.lowCutEnabled
                b.frequency = settings.lowCutFrequency
            }
        }

        // Compressor via Dynamics Processor AU parameters (if available)
        if let compressor {
            if let tree = compressor.auAudioUnit.parameterTree {
                let thresholdParam = tree.parameter(withAddress: AUParameterAddress(kDynamicsProcessorParam_Threshold))
                let headroomParam = tree.parameter(withAddress: AUParameterAddress(kDynamicsProcessorParam_HeadRoom))
                let attackParam = tree.parameter(withAddress: AUParameterAddress(kDynamicsProcessorParam_AttackTime))
                let releaseParam = tree.parameter(withAddress: AUParameterAddress(kDynamicsProcessorParam_ReleaseTime))
                let overallGainParam = tree.parameter(withAddress: AUParameterAddress(kDynamicsProcessorParam_OverallGain))

                // Map user controls to Apple's Dynamics Processor
                let ratio = max(1.0, min(8.0, settings.compressorRatio))
                // Headroom is derived from ratio for a single clear control: higher ratio → tighter knee (smaller headroom)
                let appliedHeadroom = max(2.0, min(12.0, 12.0 / ratio))

                thresholdParam?.value = AUValue(settings.compressorThreshold)
                headroomParam?.value = AUValue(appliedHeadroom)
                attackParam?.value = AUValue(settings.compressorAttack)
                releaseParam?.value = AUValue(settings.compressorRelease)

                // Gentle auto-makeup so compression is audible without just sounding quieter
                let referenceAbove = max(0.0, 12.0 - (appliedHeadroom * 0.5))
                let estimatedReduction = referenceAbove * (1.0 - (1.0 / ratio))
                let makeup = max(0.0, min(12.0, estimatedReduction * 0.8))
                overallGainParam?.value = AUValue(makeup)
            }
            compressor.bypass = !settings.compressorEnabled
        }

        // Reverb: avoid resetting or reloading preset unnecessarily during playback to prevent crashes.
        // Only load a new preset when it actually changed.
        if previous?.reverbPreset != settings.reverbPreset {
            reverb.loadFactoryPreset(AVAudioUnitReverbPreset(rawValue: settings.reverbPreset) ?? .smallRoom)
        }
        reverb.wetDryMix = settings.reverbWetDryMix
        reverb.bypass = !settings.reverbEnabled

        // Keep the latest snapshot for next-diff application
        lastSettings = settings
    }

    // MARK: - Capability
    public static func isCompressorAvailable() -> Bool {
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        return AudioComponentFindNext(nil, &desc) != nil
    }

    // Instantiate the compressor asynchronously and (safely) insert into the graph.
    // If the engine is currently running/playing, we avoid rewiring immediately to
    // prevent graph reconfiguration errors (-10868). Callers can choose to rebuild
    // the graph later (e.g., via setProcessingFormat) once stopped.
    nonisolated public func instantiateAndInsertCompressorIfAvailable(onInserted: (@Sendable () -> Void)? = nil) {
        // If already created, just invoke completion and return
        if compressor != nil {
            onInserted?()
            return
        }
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard AudioComponentFindNext(nil, &desc) != nil else {
            NotificationCenter.default.post(name: Self.compressorUnavailableNotification, object: nil)
            return
        }
        AVAudioUnit.instantiate(with: desc, options: []) { [weak self] unit, error in
            guard let self else { return }
            guard error == nil, let effect = unit as? AVAudioUnitEffect else {
                NotificationCenter.default.post(name: Self.compressorUnavailableNotification, object: nil)
                return
            }
            self.engine.attach(effect)
            self.compressor = effect
            if let s = self.lastSettings { self.apply(settings: s) }

            // Only rewire immediately when the engine is not running to avoid -10868.
            // Otherwise, defer wiring until the next setProcessingFormat call.
            if !self.engine.isRunning && !self.playerNode.isPlaying {
                if let fmt = self.currentFormat {
                    // Rebuild the chain to include compressor
                    self.setProcessingFormat(fmt)
                }
            }

            onInserted?()
        }
    }

    /// Set the file's processing format and connect the FX chain using this format up to the mixer.
    nonisolated public func setProcessingFormat(_ fileFormat: AVAudioFormat) {
        currentFormat = fileFormat
        configureGraphIfNeeded()
        let mainMixer = engine.mainMixerNode
        engine.disconnectNodeOutput(playerNode)
        engine.disconnectNodeOutput(timePitch)
        engine.disconnectNodeOutput(eqUnit)
        if let compressor { engine.disconnectNodeOutput(compressor) }
        engine.disconnectNodeOutput(reverb)
        engine.disconnectNodeOutput(fxMixer)

        // Minimal stable path: insert an intermediate mixer to adapt file format to FX chain safely.
        engine.connect(playerNode, to: fxMixer, format: fileFormat)
        // Speed control via timePitch sits right after fxMixer
        engine.connect(fxMixer, to: timePitch, format: nil)
        // Then EQ → (optional) Compressor → Reverb → Main mixer
        engine.connect(timePitch, to: eqUnit, format: nil)
        if let compressor {
            engine.connect(eqUnit, to: compressor, format: nil)
            engine.connect(compressor, to: reverb, format: nil)
        } else {
            engine.connect(eqUnit, to: reverb, format: nil)
        }
        engine.connect(reverb, to: mainMixer, format: nil)
    }

    /// Connects player directly to the mixer (no effects), using the file's processing format.
    nonisolated public func setDirectPassThrough(_ fileFormat: AVAudioFormat) {
        // Keep existing graph; avoid disconnects here to prevent transient invalid states
        configureGraphIfNeeded()
    }
}
