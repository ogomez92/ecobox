import UIKit

// Centralized haptics utility to avoid scattered generator usage.
@MainActor
final class Haptics {
    static let shared = Haptics()

    private let impactSoft = UIImpactFeedbackGenerator(style: .soft)
        private let impactMedium = UIImpactFeedbackGenerator(style: .medium)
    private let impactRigid = UIImpactFeedbackGenerator(style: .rigid)
    private let selection = UISelectionFeedbackGenerator()
    private let notify = UINotificationFeedbackGenerator()

    private init() {}

    // Play: noticeable pulse
    func playPulse() {
        impactMedium.prepare()
        impactMedium.impactOccurred()
    }

    // Pause: softer pulse
    func pauseSoftPulse() {
        impactSoft.prepare()
        impactSoft.impactOccurred()
    }

    // Back/Forward: a tighter, "twisty" feel
    func twist() {
        impactRigid.prepare()
        impactRigid.impactOccurred(intensity: 0.9)
    }

    // Confirming value change (e.g., seek interval picker)
    func confirm() {
        notify.prepare()
        notify.notificationOccurred(.success)
    }

    // Longer, celebratory feedback for saving a marker
    func markSaved() {
        notify.prepare()
        notify.notificationOccurred(.success) // multi-bump, longer than impact
    }

    // Generic selection change (not used yet, available for sliders/lists)
    func selectionChanged() {
        selection.prepare()
        selection.selectionChanged()
    }

    // Strong warning for sleep timer (1 second of pulses)
    func sleepWarning() {
        Task { @MainActor in
            for _ in 0..<5 {
                impactRigid.prepare()
                impactRigid.impactOccurred(intensity: 1.0)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
    }
}
