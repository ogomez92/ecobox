import SwiftUI

/// Modal that asks for the global protection keyword and calls
/// `RemoteAPIClient.unlock(key:)`. The unlock cookie is held in the client's
/// private cookie storage and forgotten when the app process exits.
struct RemoteUnlockView: View {
    @Environment(\.dismiss) private var dismiss
    let client: RemoteAPIClient
    /// Called after the unlock succeeds. The parent should refresh its listing.
    var onUnlocked: () -> Void

    @State private var key: String = ""
    @State private var statusText: String?
    @State private var isError: Bool = false
    @State private var isWorking: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(
                        NSLocalizedString("Clave de desbloqueo", comment: "unlock key field"),
                        text: $key
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .onSubmit { Task { await submit() } }
                } header: {
                    Text(NSLocalizedString("Desbloquear contenido protegido", comment: "unlock section header"))
                } footer: {
                    Text(NSLocalizedString("La clave se olvida al cerrar la app.", comment: "unlock forgotten on app close"))
                }

                Section {
                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            if isWorking { ProgressView() }
                            Text(NSLocalizedString("Desbloquear", comment: "unlock button"))
                                .fontWeight(.semibold)
                        }
                    }
                    .disabled(isWorking || key.isEmpty)
                }

                if let statusText {
                    Section {
                        Text(statusText)
                            .foregroundStyle(isError ? Color.red : Color.green)
                            .accessibilityLabel(Text(statusText))
                    }
                }
            }
            .navigationTitle(NSLocalizedString("Desbloquear", comment: "unlock title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(NSLocalizedString("Cancelar", comment: "cancel")) { dismiss() }
                }
            }
        }
    }

    private func submit() async {
        guard !key.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        statusText = nil
        do {
            try await client.unlock(key: key)
            RemoteServerStore.shared.markUnlocked()
            isError = false
            onUnlocked()
            dismiss()
        } catch let err as RemoteAPIError {
            isError = true
            switch err {
            case .unauthorized:
                statusText = NSLocalizedString("Clave incorrecta", comment: "wrong unlock key")
            case .network:
                statusText = NSLocalizedString("No se puede conectar al servidor", comment: "network err")
            default:
                statusText = err.errorDescription
            }
        } catch {
            isError = true
            statusText = NSLocalizedString("No se puede conectar al servidor", comment: "network err")
        }
    }
}
