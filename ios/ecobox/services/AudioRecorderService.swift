import AVFoundation
import Combine
import UIKit

@MainActor
final class AudioRecorderService: NSObject, ObservableObject {
    @Published var isRecording = false
    @Published var duration: TimeInterval = 0
    @Published var error: String?

    private var recorder: AVAudioRecorder?

    private var timer: Timer?
    private var startTime: Date?
    private(set) var recordingURL: URL?

    /// Whether the current device supports stereo recording via built-in mic.
    static var deviceSupportsStereo: Bool {
        let session = AVAudioSession.sharedInstance()
        guard let inputs = session.availableInputs else {
            #if DEBUG
            print("[REC] deviceSupportsStereo: availableInputs is nil (category=\(session.category.rawValue))")
            #endif
            return false
        }
        let supported = inputs.contains { port in
            guard port.portType == .builtInMic, let sources = port.dataSources else { return false }
            return sources.contains { source in
                source.supportedPolarPatterns?.contains(.stereo) == true
            }
        }
        #if DEBUG
        print("[REC] deviceSupportsStereo=\(supported) category=\(session.category.rawValue) ports=\(inputs.map(\.portType.rawValue))")
        #endif
        return supported
    }

    func startRecording(in directory: URL, stereo: Bool) -> URL? {
        let fileName = Self.generateFileName()
        let fileURL = directory.appendingPathComponent(fileName)
        recordingURL = fileURL

        do {
            try startRecorder(to: fileURL, stereo: stereo)

            isRecording = true
            duration = 0
            startTime = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let start = self.startTime else { return }
                    self.duration = Date().timeIntervalSince(start)
                }
            }
            return fileURL
        } catch {
            self.error = error.localizedDescription
            #if DEBUG
            print("Recording error:", error.localizedDescription)
            #endif
            return nil
        }
    }

    func stopRecording(completion: (@Sendable @MainActor () -> Void)? = nil) {
        timer?.invalidate()
        timer = nil
        startTime = nil
        isRecording = false

        recorder?.stop()
        recorder = nil
        Self.restorePlaybackSession()
        completion?()
    }

    // MARK: - Recorder setup

    private func startRecorder(to fileURL: URL, stereo: Bool) throws {
        let session = AVAudioSession.sharedInstance()

        // Always record from built-in mic — no Bluetooth HFP path.
        // Mode must stay .default for stereo: the built-in-mic stereo beamforming is
        // input DSP, and .measurement strips it, silently downgrading to mono.
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
        try session.setActive(true)

        #if DEBUG
        print("[REC] startRecorder stereo=\(stereo)")
        #endif

        var channels = 1
        if stereo {
            try Self.configureBuiltInMicStereo(session: session)
            channels = 2
        }

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 48000.0,
            AVNumberOfChannelsKey: channels,
            AVEncoderAudioQualityKey: AVAudioQuality.max.rawValue,
            AVEncoderBitRatePerChannelKey: 128_000
        ]

        let r = try AVAudioRecorder(url: fileURL, settings: settings)
        r.record()
        self.recorder = r

        #if DEBUG
        print("[REC] recording: requested \(channels) ch, clientFormat=\(r.format), sessionInputCh=\(session.inputNumberOfChannels), file=\(fileURL.lastPathComponent)")
        #endif
    }

    /// Configures the built-in mic for stereo.
    /// Order matters: preferences must be set AFTER activation but BEFORE creating the recorder,
    /// and `setPreferredInputOrientation` is required — without it iOS falls back to mono even
    /// though `.stereo` polar pattern is set.
    ///
    /// Don't read `session.inputNumberOfChannels` here to decide the recorder's channel count:
    /// the hardware only reconfigures to 2 channels once an I/O starts with a 2-channel client
    /// format, so that property still reports 1 at this point and would force a mono file.
    private static func configureBuiltInMicStereo(session: AVAudioSession) throws {
        #if DEBUG
        for port in session.availableInputs ?? [] {
            print("[REC] input port: \(port.portType.rawValue) '\(port.portName)'")
            for ds in port.dataSources ?? [] {
                print("[REC]   source: '\(ds.dataSourceName)' patterns=\(ds.supportedPolarPatterns?.map(\.rawValue) ?? [])")
            }
        }
        #endif

        guard let input = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
            throw NSError(domain: "AudioRecorderService", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Built-in microphone not available."])
        }
        try session.setPreferredInput(input)

        guard let source = input.dataSources?.first(where: {
            $0.supportedPolarPatterns?.contains(.stereo) == true
        }) else {
            throw NSError(domain: "AudioRecorderService", code: -2,
                          userInfo: [NSLocalizedDescriptionKey: "No data source on built-in mic supports stereo."])
        }
        try input.setPreferredDataSource(source)
        try source.setPreferredPolarPattern(.stereo)
        try session.setPreferredInputOrientation(currentStereoOrientation())
        try session.setPreferredInputNumberOfChannels(2)

        #if DEBUG
        print("[REC] after config: selectedPattern=\(source.selectedPolarPattern?.rawValue ?? "nil") preferredPattern=\(source.preferredPolarPattern?.rawValue ?? "nil") inputCh=\(session.inputNumberOfChannels) maxInputCh=\(session.maximumInputNumberOfChannels) orientation=\(currentStereoOrientation().rawValue)")
        for port in session.currentRoute.inputs {
            print("[REC] route input: '\(port.portName)' selectedSource=\(port.selectedDataSource?.dataSourceName ?? "nil")")
        }
        #endif
    }

    // MARK: - Helpers

    private static func currentStereoOrientation() -> AVAudioSession.StereoOrientation {
        let interfaceOrientation = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.interfaceOrientation ?? .portrait
        switch interfaceOrientation {
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portrait, .unknown: return .portrait
        @unknown default: return .portrait
        }
    }

    private static func restorePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
    }

    private static func generateFileName() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "Grabación \(formatter.string(from: Date())).m4a"
    }
}
