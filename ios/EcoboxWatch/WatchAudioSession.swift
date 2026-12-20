import AVFoundation

/// watchOS only keeps an app playing with the wrist down under the long-form policy,
/// and that policy has to be activated asynchronously: when no headphones are connected
/// the system shows its own output picker first.
enum WatchAudioSession {
    /// False when the user dismissed the picker or no output could be used.
    static func activate() async -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
            return try await session.activate(options: [])
        } catch {
            return false
        }
    }
}
