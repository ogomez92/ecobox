import Foundation
import Combine

/// Manages sleep timer functionality for automatic playback pause.
/// Uses Timer on the main RunLoop - works in background when audio session is active.
@MainActor
final class SleepTimerService: ObservableObject {
    @MainActor static let shared = SleepTimerService()

    // MARK: - Published State

    @Published private(set) var isActive: Bool = false
    @Published private(set) var remainingSeconds: Int = 0
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled {
                stopTimer()
            }
        }
    }
    @Published var selectedDurationSeconds: Int {
        didSet {
            UserDefaults.standard.set(selectedDurationSeconds, forKey: Self.durationKey)
        }
    }

    // MARK: - Configuration

    /// All duration options in seconds (20s is debug-only).
    private nonisolated static let allDurations: [Int] = [20, 5 * 60, 10 * 60, 15 * 60, 30 * 60, 60 * 60]

    /// Duration options in seconds. Values >= 60 are shown as minutes.
    /// The 20-second option is only available when debug mode is enabled.
    static var durations: [Int] {
        if DebugMode.shared.isEnabled {
            return allDurations
        } else {
            return allDurations.filter { $0 >= 60 }
        }
    }
    private let warningThreshold: Int = 15

    // MARK: - Callbacks

    var onTimerFired: (() -> Void)?

    // MARK: - Persistence Keys

    private nonisolated static let enabledKey = "sleepTimerEnabled"
    private nonisolated static let durationKey = "sleepTimerDurationV2"

    // MARK: - Private State

    private var timer: Timer?
    private var warningFired = false

    // MARK: - Init

    private init() {
        // Load from UserDefaults
        self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        let stored = UserDefaults.standard.integer(forKey: Self.durationKey)
        self.selectedDurationSeconds = Self.durations.contains(stored) ? stored : 15 * 60
    }

    // MARK: - Timer Control

    /// Resets and starts the timer with the current duration setting.
    /// Called when playback starts (from UI or remote).
    func resetAndStart() {
        guard isEnabled else { return }
        stopTimerInternal()

        remainingSeconds = selectedDurationSeconds
        isActive = true
        warningFired = false

        startTimer()
    }

    /// Stops the timer completely without changing enabled state.
    func stopTimer() {
        stopTimerInternal()
        isActive = false
        remainingSeconds = 0
    }

    /// Pauses the countdown. Call when playback pauses.
    func pause() {
        stopTimerInternal()
    }

    /// Resumes countdown from current remaining time.
    func resume() {
        guard isEnabled, isActive, remainingSeconds > 0 else { return }
        startTimer()
    }

    // MARK: - Formatted Output

    /// Compact visual format: "5:30" or "20s"
    var formattedRemaining: String {
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        if mins > 0 {
            return String(format: "%d:%02d", mins, secs)
        } else {
            return "\(secs)s"
        }
    }

    /// Accessibility-friendly format: "5 minutes 30 seconds" or "20 seconds"
    var formattedRemainingAccessibility: String {
        let mins = remainingSeconds / 60
        let secs = remainingSeconds % 60
        if mins > 0 && secs > 0 {
            return String(format: NSLocalizedString("%d minutos %d segundos", comment: "minutes and seconds"), mins, secs)
        } else if mins > 0 {
            return String(format: NSLocalizedString("%d minutos", comment: "minutes only"), mins)
        } else {
            return String(format: NSLocalizedString("%d segundos", comment: "seconds only"), secs)
        }
    }

    // MARK: - Private Timer Implementation

    private func startTimer() {
        timer?.invalidate()

        // Use common RunLoop mode so timer continues during scrolling and other UI interactions
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tick()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func stopTimerInternal() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        guard remainingSeconds > 0 else {
            stopTimer()
            return
        }

        remainingSeconds -= 1

        // Warning haptic 15 seconds before timer fires
        if remainingSeconds == warningThreshold && !warningFired {
            warningFired = true
            Haptics.shared.sleepWarning()
        }

        // Timer fires
        if remainingSeconds == 0 {
            isEnabled = false  // Disable so play doesn't restart timer
            stopTimer()
            onTimerFired?()
        }
    }
}
