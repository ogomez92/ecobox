import Foundation
import AVFoundation
@preconcurrency import Speech

public struct TranscriptSegment: Sendable {
    public let text: String
    public let start: TimeInterval   // seconds from start of audio
    public let duration: TimeInterval
}

public enum TranscriptionError: LocalizedError {
    case authorizationDenied
    case authorizationRestricted
    case unsupportedLocale(String)
    case recognizerUnavailable
    case noFinalResult

    public var errorDescription: String? {
        switch self {
        case .authorizationDenied: return "Speech recognition authorization was denied."
        case .authorizationRestricted: return "Speech recognition is restricted on this device."
        case .unsupportedLocale(let code): return "Unsupported speech locale: \(code)"
        case .recognizerUnavailable: return "Speech recognizer is currently unavailable."
        case .noFinalResult: return "No final transcription result was produced."
        }
    }
}

public final class TextTranscriptionService: @unchecked Sendable {

    private let recognizer: SFSpeechRecognizer
    private let onDeviceOnly: Bool

    /// Initialize with a BCP-47 language code (e.g., "en-US", "es-ES").
    /// Requests speech authorization as part of initialization.
    public init(languageCode: String, onDeviceOnly: Bool = true) async throws {
        guard let r = SFSpeechRecognizer(locale: Locale(identifier: languageCode)) else {
            throw TranscriptionError.unsupportedLocale(languageCode)
        }
        self.recognizer = r
        self.onDeviceOnly = onDeviceOnly

        // Request / validate authorization up front
        let status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            let granted = try await TextTranscriptionService.requestAuthorization()
            if !granted { throw TranscriptionError.authorizationDenied }
        } else {
            switch status {
            case .authorized:
                break
            case .denied:
                throw TranscriptionError.authorizationDenied
            case .restricted:
                throw TranscriptionError.authorizationRestricted
            default:
                throw TranscriptionError.authorizationDenied
            }
        }
    }

    /// Transcribe a local audio file (e.g., .wav, .m4a) and return timestamped segments.
    public func transcribe(fileAt url: URL) async throws -> [TranscriptSegment] {
        guard recognizer.isAvailable else {
            throw TranscriptionError.recognizerUnavailable
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = onDeviceOnly

        // Await the final recognition result
        let finalResult: SFSpeechRecognitionResult = try await withCheckedThrowingContinuation { continuation in
            let gate = DispatchQueue(label: "tts.transcribe.finish.gate")
            var finished = false
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error = error {
                    gate.sync { if !finished { finished = true; continuation.resume(throwing: error) } }
                    return
                }
                if let result, result.isFinal {
                    gate.sync { if !finished { finished = true; continuation.resume(returning: result) } }
                }
            }
            _ = task // keep task alive within continuation scope
        }

        // Map segments to a lightweight, stable model
        let segments = finalResult.bestTranscription.segments.map {
            TranscriptSegment(text: $0.substring,
                              start: $0.timestamp,
                              duration: $0.duration)
        }

        guard !segments.isEmpty else { throw TranscriptionError.noFinalResult }
        return segments
    }

    public struct Update: Sendable {
        public let progress: Double // 0...1
        public let text: String
    }

    private final class TaskBox: @unchecked Sendable {
        nonisolated(unsafe) var task: SFSpeechRecognitionTask?
    }

    public final class TranscriptionController: @unchecked Sendable {
        private let cancelBlock: @Sendable () -> Void
        public let finished: Task<[TranscriptSegment], Error>
        init(cancel: @escaping @Sendable () -> Void, finished: Task<[TranscriptSegment], Error>) {
            self.cancelBlock = cancel
            self.finished = finished
        }
        public func cancel() { cancelBlock() }
    }

    /// Streaming transcription with partial results and progress callbacks.
    public func transcribeStreaming(fileAt url: URL, onUpdate: @Sendable @escaping (Update) -> Void) async throws -> [TranscriptSegment] {
        guard recognizer.isAvailable else {
            throw TranscriptionError.recognizerUnavailable
        }

        let asset = AVURLAsset(url: url)
        let durationSeconds: Double
        if let d = try? await asset.load(.duration), d.isNumeric {
            durationSeconds = CMTimeGetSeconds(d)
        } else {
            durationSeconds = 0
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDeviceOnly

        var finalResult: SFSpeechRecognitionResult?

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = DispatchQueue(label: "tts.transcribeStreaming.finish.gate")
            var finished = false
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let error = error {
                    gate.sync { if !finished { finished = true; continuation.resume(throwing: error) } }
                    return
                }
                guard let result else { return }

                let text = result.bestTranscription.formattedString
                var progress: Double = 0
                if durationSeconds > 0, let last = result.bestTranscription.segments.last {
                    let end = last.timestamp + last.duration
                    progress = max(0, min(1, end / durationSeconds))
                }
                onUpdate(Update(progress: progress, text: text))

                if result.isFinal {
                    gate.sync {
                        if !finished {
                            finished = true
                            finalResult = result
                            continuation.resume()
                        }
                    }
                }
            }
            _ = task // keep task alive within continuation scope
        }

        guard let final = finalResult else { throw TranscriptionError.noFinalResult }
        let segments = final.bestTranscription.segments.map {
            TranscriptSegment(text: $0.substring,
                              start: $0.timestamp,
                              duration: $0.duration)
        }
        return segments
    }

    /// Start streaming transcription and obtain a cancellable controller.
    /// Use the returned controller's `finished` Task to await completion and `cancel()` to stop.
    public func startStreaming(fileAt url: URL, onUpdate: @Sendable @escaping (Update) -> Void) async throws -> TranscriptionController {
        guard recognizer.isAvailable else { throw TranscriptionError.recognizerUnavailable }

        let asset = AVURLAsset(url: url)
        let durationSeconds: Double
        if let d = try? await asset.load(.duration), d.isNumeric {
            durationSeconds = CMTimeGetSeconds(d)
        } else {
            durationSeconds = 0
        }

        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = onDeviceOnly

        let box = TaskBox()

        let finished = Task<[TranscriptSegment], Error> {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[TranscriptSegment], Error>) in
                let gate = DispatchQueue(label: "tts.startStreaming.finish.gate")
                var finished = false
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    if let error = error {
                        gate.sync { if !finished { finished = true; continuation.resume(throwing: error) } }
                        return
                    }
                    guard let result else { return }

                    let text = result.bestTranscription.formattedString
                    var progress: Double = 0
                    if durationSeconds > 0, let last = result.bestTranscription.segments.last {
                        let end = last.timestamp + last.duration
                        progress = max(0, min(1, end / durationSeconds))
                    }
                    onUpdate(Update(progress: progress, text: text))

                    if result.isFinal {
                        let segments = result.bestTranscription.segments.map {
                            TranscriptSegment(text: $0.substring, start: $0.timestamp, duration: $0.duration)
                        }
                        gate.sync { if !finished { finished = true; continuation.resume(returning: segments) } }
                    }
                }
                _ = box // keep a strong ref inside the continuation's lifetime
            }
        }

        return TranscriptionController(cancel: { box.task?.cancel() }, finished: finished)
    }

    public struct LanguageInfo: Sendable, Hashable {
        public let code: String
        public let localizedName: String
        public let onDevice: Bool
    }

    /// On-device languages only. Sorted by localized display name.
    public static func onDeviceLanguageInfos() -> [LanguageInfo] {
        let locales = Array(SFSpeechRecognizer.supportedLocales())
        let infos: [LanguageInfo] = locales.compactMap { locale in
            guard let r = SFSpeechRecognizer(locale: locale) else { return nil }
            guard r.supportsOnDeviceRecognition else { return nil }
            let code = locale.identifier
            let name = Locale.current.localizedString(forIdentifier: code) ?? code
            return LanguageInfo(code: code, localizedName: name, onDevice: true)
        }
        return infos.sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
    }

    /// Returns on-device languages if any; otherwise returns all languages with onDevice=false.
    public static func languageInfosWithFallback() -> [LanguageInfo] {
        let onDevice = onDeviceLanguageInfos()
        if !onDevice.isEmpty { return onDevice }

        let locales = Array(SFSpeechRecognizer.supportedLocales())
        let infos: [LanguageInfo] = locales.compactMap { locale in
            guard let r = SFSpeechRecognizer(locale: locale) else { return nil }
            let code = locale.identifier
            let name = Locale.current.localizedString(forIdentifier: code) ?? code
            return LanguageInfo(code: code, localizedName: name, onDevice: r.supportsOnDeviceRecognition)
        }
        return infos.sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
    }

    /// Async loader that gently requests speech auth (if not determined) and then resolves languages.
    public static func loadLanguageInfos() async -> [LanguageInfo] {
        // Trigger the permission sheet if needed (best-effort). We ignore the outcome for listing.
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { (cont: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
                SFSpeechRecognizer.requestAuthorization { cont.resume(returning: $0) }
            }
        }

    let infos = onDeviceLanguageInfos()
        if !infos.isEmpty { return infos }

        // Fallback scan: try to instantiate recognizers for available Locale identifiers
        // and include them even if not on-device.
        let codes = Locale.availableIdentifiers
        var tmp: [LanguageInfo] = []
        tmp.reserveCapacity(64)
        for code in codes {
            let locale = Locale(identifier: code)
            if let r = SFSpeechRecognizer(locale: locale) {
                let name = Locale.current.localizedString(forIdentifier: code) ?? code
                tmp.append(LanguageInfo(code: code, localizedName: name, onDevice: r.supportsOnDeviceRecognition))
            }
        }
        // Deduplicate by code and sort
        var seen = Set<String>()
        let deduped = tmp.filter { seen.insert($0.code).inserted }
        return deduped.sorted { $0.localizedName.localizedCaseInsensitiveCompare($1.localizedName) == .orderedAscending }
    }

    // MARK: - Helpers

    private static func requestAuthorization() async throws -> Bool {
        let status = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        switch status {
        case .authorized: return true
        case .denied: return false
        case .restricted: throw TranscriptionError.authorizationRestricted
        default: return false
        }
    }
}
