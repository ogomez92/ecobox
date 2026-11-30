import SwiftUI

struct ImportProgressView: View {
    let progress: FileImportService.Progress?
    let isCancelling: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("Importando…", comment: "importing")).font(.title3).bold()

            if let p = progress {
                ProgressView(value: p.fraction)
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .frame(maxWidth: 320)
                Text("\(p.completed)/\(p.total)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if let name = p.currentFileName {
                    Text(name)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(String(format: NSLocalizedString("Archivo actual: %@", comment: "current file"), name)))
                }
            } else {
                ProgressView(NSLocalizedString("Preparando…", comment: "preparing"))
                    .progressViewStyle(.circular)
            }

            Button(role: .destructive, action: onCancel) {
                HStack(spacing: 8) {
                    if isCancelling {
                        ProgressView().progressViewStyle(.circular)
                    }
                    Text(isCancelling ? NSLocalizedString("Cancelando…", comment: "canceling") : NSLocalizedString("Cancelar", comment: "cancel"))
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(isCancelling)
            .frame(maxWidth: 320)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .accessibilityElement(children: .contain)
    }
}
