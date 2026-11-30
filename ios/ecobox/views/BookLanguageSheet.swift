import SwiftUI

/// Lets the user pick (or override) the language of a raw book before conversion starts.
/// The choice drives sentence segmentation + the TTS voice for every format, and the OCR
/// recognition language for scanned PDFs. "Detect automatically" (nil) keeps the prior
/// behavior: language is inferred from metadata/text, and OCR auto-detects per page.
struct BookLanguageSheet: View {
    let bookName: String
    /// Called with the chosen 2-letter language code, or nil for automatic detection.
    let onConvert: (String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?

    /// Offered languages (2-letter codes). The app's own UI languages first, then other
    /// common ones; display names are localized to the user's current locale.
    private static let codes = ["es", "en", "fr", "pl", "el", "pt", "it", "de", "ca", "nl", "ru"]

    private static func name(for code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code)?.capitalized(with: .current) ?? code.uppercased()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row(code: nil, label: NSLocalizedString("Detectar automáticamente", comment: "auto-detect book language"))
                    ForEach(Self.codes, id: \.self) { code in
                        row(code: code, label: Self.name(for: code))
                    }
                } header: {
                    Text(NSLocalizedString("Idioma del libro", comment: "book language"))
                } footer: {
                    Text(NSLocalizedString("Se usa para la voz y, en los PDF escaneados, para el reconocimiento de texto (OCR).", comment: "book language footer"))
                }
            }
            .navigationTitle(bookName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("Cancelar", comment: "cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(NSLocalizedString("Convertir", comment: "convert")) {
                        onConvert(selection)
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(code: String?, label: String) -> some View {
        Button {
            selection = code
        } label: {
            HStack {
                Text(label)
                    .foregroundStyle(.primary)
                Spacer()
                if selection == code {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selection == code ? [.isSelected] : [])
    }
}
