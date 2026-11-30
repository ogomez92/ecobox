import SwiftUI

/// Create a folder on the Ecobox server (`POST /api/files`) — the remote twin of
/// `FolderCreationView`. The server validates the name (reserved names, bad
/// characters, length) and answers 400/409 for refusals, which are mapped to a
/// sentence the user can act on.
struct RemoteFolderCreationView: View {
    let client: RemoteAPIClient
    /// Server-relative parent path; empty = media root.
    let parentPath: String
    /// Called with the new folder's name once the server has created it.
    var onCreated: (String) -> Void

    @State private var folderName = ""
    @State private var errorMessage: String?
    @State private var isCreating = false
    @FocusState private var isNameFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var trimmedName: String {
        folderName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(NSLocalizedString("Nombre de la carpeta", comment: "folder name"), text: $folderName)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        .onSubmit { create() }
                        .accessibilityLabel(Text(NSLocalizedString("Nombre de la carpeta", comment: "folder name")))
                } footer: {
                    let location = parentPath.isEmpty
                        ? NSLocalizedString("Inicio", comment: "library root folder name")
                        : parentPath
                    Text(String(format: NSLocalizedString("Se creará en %@", comment: "new folder location"), location))
                }
                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.footnote)
                    }
                }
            }
            .navigationTitle(NSLocalizedString("Nueva carpeta", comment: "new folder"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(NSLocalizedString("Cancelar", comment: "cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        ProgressView()
                    } else {
                        Button(NSLocalizedString("Crear", comment: "create")) { create() }
                            .disabled(trimmedName.isEmpty)
                    }
                }
            }
            .onAppear { isNameFocused = true }
        }
    }

    private func create() {
        let name = trimmedName
        guard !name.isEmpty, !isCreating else { return }
        isCreating = true
        errorMessage = nil
        Task {
            defer { isCreating = false }
            do {
                try await client.createFolder(parentPath: parentPath, name: name)
                AccessibilityNotification.Announcement(NSLocalizedString("Carpeta creada", comment: "folder created announcement")).post()
                onCreated(name)
                dismiss()
            } catch let err as RemoteAPIError {
                switch err {
                case .badResponse(409):
                    errorMessage = NSLocalizedString("Ya existe una carpeta con ese nombre", comment: "remote folder exists")
                case .badResponse(400):
                    errorMessage = NSLocalizedString("Nombre de carpeta no válido", comment: "remote folder name invalid")
                default:
                    errorMessage = err.errorDescription ?? String(describing: err)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
