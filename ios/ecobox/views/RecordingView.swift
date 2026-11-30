import SwiftUI
import AVFoundation

struct RecordingView: View {
    let directory: URL
    let stereo: Bool
    let onDone: () -> Void

    @StateObject private var recorder = AudioRecorderService()
    @State private var recordingURL: URL?
    @State private var permissionDenied = false
    @State private var stopping = false
    @State private var showRecordingTip = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.red.opacity(0.15)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { stop() }

            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "record.circle")
                    .font(.system(size: 80))
                    .foregroundStyle(.red)
                    .symbolEffect(.pulse, isActive: recorder.isRecording)

                Text(stereo
                    ? NSLocalizedString("Grabando en estéreo", comment: "recording stereo")
                    : NSLocalizedString("Grabando", comment: "recording"))
                    .font(.title)
                    .fontWeight(.semibold)

                Text(formattedDuration)
                    .font(.system(.largeTitle, design: .monospaced))
                    .accessibilityLabel(NSLocalizedString("Duración", comment: "duration") + ": " + formattedDuration)

                Spacer()

                Text(NSLocalizedString("Toca en cualquier lugar para detener", comment: "tap anywhere to stop"))
                    .font(.callout)
                    .foregroundStyle(.secondary)

                Spacer().frame(height: 40)
            }
            .accessibilityElement(children: .combine)

            if stopping {
                Color.black.opacity(0.3).ignoresSafeArea()
                ProgressView()
                    .scaleEffect(1.5)
                    .tint(.white)
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(NSLocalizedString("Grabando audio", comment: "recording audio"))
        .accessibilityHint(NSLocalizedString("Toque dos veces con dos dedos (magic tap) o toque una vez para detener la grabación", comment: "magic tap or single tap to stop"))
        .accessibilityAction(.magicTap) { stop() }
        .onAppear {
            // First-ever recording: explain how to stop BEFORE starting; the
            // recording begins when the tip is dismissed.
            if TutorialCenter.consume(.recording) {
                showRecordingTip = true
            } else {
                requestPermissionAndStart()
            }
        }
        .alert(TutorialTip.recording.title, isPresented: $showRecordingTip) {
            Button(TutorialTip.dismissButtonTitle) { requestPermissionAndStart() }
        } message: {
            Text(TutorialTip.recording.message)
        }
        .alert(NSLocalizedString("Micrófono no disponible", comment: "mic unavailable"), isPresented: $permissionDenied) {
            Button(NSLocalizedString("OK", comment: "ok"), role: .cancel) { dismiss() }
        } message: {
            Text(NSLocalizedString("Permite el acceso al micrófono en Ajustes para grabar audio.", comment: "mic permission message"))
        }
        .alert(NSLocalizedString("Error de grabación", comment: "recording error"), isPresented: Binding(get: { recorder.error != nil }, set: { if !$0 { recorder.error = nil } })) {
            Button(NSLocalizedString("OK", comment: "ok"), role: .cancel) { dismiss() }
        } message: {
            Text(recorder.error ?? "")
        }
    }

    private var formattedDuration: String {
        let t = Int(recorder.duration)
        let h = t / 3600
        let m = (t % 3600) / 60
        let s = t % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func requestPermissionAndStart() {
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                if granted {
                    recordingURL = recorder.startRecording(in: directory, stereo: stereo)
                    if recordingURL == nil && recorder.error == nil {
                        recorder.error = NSLocalizedString("No se pudo iniciar la grabación.", comment: "could not start recording")
                    }
                } else {
                    permissionDenied = true
                }
            }
        }
    }

    private func stop() {
        guard recorder.isRecording, !stopping else { return }
        stopping = true
        recorder.stopRecording {
            NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
            onDone()
            dismiss()
        }
    }
}
