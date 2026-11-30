import Foundation
import AVFoundation

/// Funnels the `AVAudioSession` notifications every playback backend has to honor
/// (AVAudioPlayer, AVPlayer, AVAudioEngine and the TTS book reader) into three
/// main-actor callbacks, so each backend only decides *what* to do:
///
///  - an interruption began (phone call, Siri, alarm, another app taking the session);
///  - it ended, and whether the system says playback should resume;
///  - the output device went away (headphones unplugged, AirPods removed, Bluetooth
///    or CarPlay disconnected) — playback must pause instead of spilling onto the speaker.
///
/// The owner keeps the observer alive; observation stops when it is released.
final class AudioSessionObserver {
    private let onInterruptionBegan: () -> Void
    private let onInterruptionEnded: (_ shouldResume: Bool) -> Void
    private let onOutputDeviceLost: () -> Void
    nonisolated(unsafe) private var tokens: [any NSObjectProtocol] = []

    init(
        onInterruptionBegan: @escaping () -> Void,
        onInterruptionEnded: @escaping (_ shouldResume: Bool) -> Void,
        onOutputDeviceLost: @escaping () -> Void
    ) {
        self.onInterruptionBegan = onInterruptionBegan
        self.onInterruptionEnded = onInterruptionEnded
        self.onOutputDeviceLost = onOutputDeviceLost

        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        // Both notifications are re-dispatched onto the main queue: the route-change one
        // is posted on a secondary thread, and the backends are main-actor types.
        tokens.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification, object: session, queue: .main
        ) { [weak self] note in
            let info = note.userInfo
            guard let rawType = info?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            let options = AVAudioSession.InterruptionOptions(
                rawValue: info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            )
            let reason = (info?[AVAudioSessionInterruptionReasonKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
            MainActor.assumeIsolated {
                self?.handleInterruption(type: type, options: options, reason: reason)
            }
        })

        tokens.append(center.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
        ) { [weak self] note in
            guard let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: rawReason) == .oldDeviceUnavailable else { return }
            MainActor.assumeIsolated {
                self?.onOutputDeviceLost()
            }
        })
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
    }

    private func handleInterruption(
        type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions,
        reason: AVAudioSession.InterruptionReason?
    ) {
        switch type {
        case .began:
            // Posted on the way back to the foreground when the system deactivated the
            // session of a suspended app. Nothing was playing and no `.ended` follows.
            if reason == .appWasSuspended { return }
            onInterruptionBegan()
        case .ended:
            onInterruptionEnded(options.contains(.shouldResume))
        @unknown default:
            break
        }
    }
}
