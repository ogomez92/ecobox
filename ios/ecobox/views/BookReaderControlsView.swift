import SwiftUI
import AVFoundation

/// Transport + rate + voice controls for the book reader. Port of the web app's
/// `ReaderControls`. Sentence-level nav on the inner buttons, chapter (heading) nav on
/// the outer buttons, a play/pause button in the centre, plus a rate slider and a voice
/// picker. All controls carry explicit accessibility labels (the decorative glyphs are
/// hidden), per this codebase's conventions.
struct BookReaderControlsView: View {
    @Bindable var vm: BookReaderViewModel
    @State private var showVoices = false

    private var rateBinding: Binding<Double> {
        Binding(get: { Double(vm.rate) }, set: { vm.setRate(Float($0)) })
    }

    var body: some View {
        VStack(spacing: 20) {
            transport
            rateControl
            voicePicker
        }
        .padding(.horizontal)
        .fullScreenCover(isPresented: $showVoices) {
            VoiceSelectionView(vm: vm)
        }
    }

    private var transport: some View {
        HStack(spacing: 24) {
            controlButton("backward.end.fill", NSLocalizedString("Capítulo anterior", comment: "previous chapter")) { vm.prevHeading() }
            controlButton("backward.fill", NSLocalizedString("Frase anterior", comment: "previous sentence")) { vm.prev() }

            Button { vm.togglePlayPause() } label: {
                Image(systemName: vm.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
            }
            .accessibilityLabel(vm.isPlaying
                ? NSLocalizedString("Pausar", comment: "pause")
                : NSLocalizedString("Reproducir", comment: "play"))

            controlButton("forward.fill", NSLocalizedString("Frase siguiente", comment: "next sentence")) { vm.next() }
            controlButton("forward.end.fill", NSLocalizedString("Capítulo siguiente", comment: "next chapter")) { vm.nextHeading() }
        }
    }

    private var rateControl: some View {
        VStack(spacing: 4) {
            HStack {
                Text(NSLocalizedString("Velocidad", comment: "speed"))
                Spacer()
                Text(String(format: "%.1fx", vm.rate))
                    .monospacedDigit()
            }
            .font(.subheadline)
            .accessibilityHidden(true)
            Slider(value: rateBinding, in: 0.5...2.0, step: 0.1)
                .accessibilityLabel(NSLocalizedString("Velocidad", comment: "speed"))
                .accessibilityValue(String(format: "%.1fx", vm.rate))
        }
    }

    private var voicePicker: some View {
        Button {
            showVoices = true
        } label: {
            HStack {
                Image(systemName: "person.wave.2.fill").accessibilityHidden(true)
                Text(currentVoiceLabel).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .accessibilityLabel(NSLocalizedString("Voz", comment: "voice"))
        .accessibilityValue(currentVoiceLabel)
        .accessibilityHint(Text(NSLocalizedString("Seleccionar voz", comment: "select voice")))
    }

    private var currentVoiceLabel: String {
        if let id = vm.voiceIdentifier, let voice = vm.voices.first(where: { $0.identifier == id }) {
            return "\(voice.name) (\(voice.language))"
        }
        return NSLocalizedString("Voz", comment: "voice")
    }

    private func controlButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .accessibilityHidden(true)
        }
        .accessibilityLabel(label)
    }
}
