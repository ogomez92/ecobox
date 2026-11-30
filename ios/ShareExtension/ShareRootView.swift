import SwiftUI
import UniformTypeIdentifiers
import UIKit

@MainActor
final class ShareModel: ObservableObject {
    @Published var isImporting = false
    @Published var progressCompleted: Int = 0
    @Published var progressTotal: Int = 0
    @Published var currentName: String?
    @Published var errorMessage: String?
    @Published var isCancelling: Bool = false

    var onFinish: (() -> Void)?
    var onCancelRequest: (() -> Void)?

    func cancel() {
        guard isImporting, !isCancelling else { return }
        isCancelling = true
        onCancelRequest?()
    }

    func beginImport(from context: NSExtensionContext) async {
        guard !isImporting else { return }
        isImporting = true
        errorMessage = nil
        do {
            try await ShareTransferCoordinator.importFromExtension(context: context) { update in
                Task { @MainActor in
                    // light haptic on file completion
                    if update.completed > self.progressCompleted {
                        let gen = UIImpactFeedbackGenerator(style: .soft)
                        gen.impactOccurred()
                    }
                    self.progressTotal = update.total
                    self.progressCompleted = update.completed
                    self.currentName = update.currentFileName
                }
            }
            self.isCancelling = false
            onFinish?()
        } catch is CancellationError {
            self.isCancelling = false
            onFinish?()
        } catch {
            self.errorMessage = error.localizedDescription
            self.isCancelling = false
            onFinish?()
        }
    }
}

struct ShareRootView: View {
    @StateObject var model: ShareModel
    @State private var lastCompleted: Int = 0

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("Importando…", comment: "importing")).font(.headline)
            if model.progressTotal > 0 {
                ProgressView(value: Double(model.progressCompleted), total: Double(model.progressTotal))
                    .progressViewStyle(.linear)
                Text("\(model.progressCompleted)/\(model.progressTotal)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView().progressViewStyle(.circular)
            }
            if let name = model.currentName {
                Text(name)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            Button(role: .destructive) { model.cancel() } label: {
                HStack(spacing: 8) {
                    if model.isCancelling { ProgressView().progressViewStyle(.circular) }
                    Text(model.isCancelling ? NSLocalizedString("Cancelando…", comment: "canceling") : NSLocalizedString("Cancelar", comment: "cancel"))
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isCancelling)

            if let err = model.errorMessage { Text(err).foregroundStyle(.red).font(.footnote) }
        }
        .padding(20)
    }
}
