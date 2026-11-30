import SwiftUI
import AVFoundation

/// Full-screen voice selector for the book reader: pick the reading language, set the
/// speed (used for both reading and previews), and choose a voice from a list. Each voice
/// row exposes a **preview** swipe action — SwiftUI surfaces it automatically as a
/// VoiceOver action (rotor) — that speaks a sample with that voice at the selected speed.
struct VoiceSelectionView: View {
    let vm: BookReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var language: String = ""

    private var rateBinding: Binding<Double> {
        Binding(get: { Double(vm.rate) }, set: { vm.setRate(Float($0)) })
    }

    private var voicesForLanguage: [AVSpeechSynthesisVoice] {
        vm.voices.filter { $0.language == language }.sorted { $0.name < $1.name }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                List(voicesForLanguage, id: \.identifier) { voice in
                    voiceRow(voice)
                }
                .listStyle(.plain)
            }
            .navigationTitle(NSLocalizedString("Seleccionar voz", comment: "select voice"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Hecho", comment: "done")) { dismiss() }
                }
            }
            .onAppear { if language.isEmpty { language = initialLanguage() } }
        }
    }

    private var header: some View {
        VStack(spacing: 16) {
            Picker(NSLocalizedString("Idioma", comment: "language"), selection: $language) {
                ForEach(vm.availableLanguages, id: \.self) { lang in
                    Text(Self.displayName(lang)).tag(lang)
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel(NSLocalizedString("Idioma", comment: "language"))

            VStack(spacing: 4) {
                HStack {
                    Text(NSLocalizedString("Velocidad", comment: "speed"))
                    Spacer()
                    Text(String(format: "%.1f×", vm.rate)).monospacedDigit()
                }
                .font(.subheadline)
                Slider(value: rateBinding, in: 0.5...2.0, step: 0.1)
                    .accessibilityLabel(NSLocalizedString("Velocidad", comment: "speed"))
                    .accessibilityValue(String(format: "%.1f×", vm.rate))
            }
        }
        .padding()
    }

    private func voiceRow(_ voice: AVSpeechSynthesisVoice) -> some View {
        let isSelected = voice.identifier == vm.voiceIdentifier
        return Button {
            vm.setVoice(voice.identifier)
        } label: {
            HStack {
                Image(systemName: "checkmark")
                    .opacity(isSelected ? 1 : 0)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(voice.name)
                    if let quality = Self.qualityLabel(voice) {
                        Text(quality).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(voice.name)
        .accessibilityValue(isSelected ? NSLocalizedString("Seleccionada", comment: "selected voice") : "")
        // SwiftUI exposes this swipe action as a VoiceOver action automatically.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                vm.preview(voiceIdentifier: voice.identifier)
            } label: {
                Label(NSLocalizedString("Escuchar", comment: "preview voice"), systemImage: "speaker.wave.2.fill")
            }
            .tint(.blue)
        }
    }

    /// Default the language to the current voice's language, else the book's locale, else the first.
    private func initialLanguage() -> String {
        let langs = vm.availableLanguages
        if let id = vm.voiceIdentifier, let v = vm.voices.first(where: { $0.identifier == id }) {
            return v.language
        }
        let base = String(vm.locale.prefix(2)).lowercased()
        return langs.first(where: { $0.lowercased().hasPrefix(base) }) ?? langs.first ?? ""
    }

    private static func displayName(_ bcp47: String) -> String {
        Locale.current.localizedString(forIdentifier: bcp47) ?? bcp47
    }

    private static func qualityLabel(_ voice: AVSpeechSynthesisVoice) -> String? {
        switch voice.quality {
        case .premium: return NSLocalizedString("Premium", comment: "premium voice quality")
        case .enhanced: return NSLocalizedString("Mejorada", comment: "enhanced voice quality")
        default: return nil
        }
    }
}
