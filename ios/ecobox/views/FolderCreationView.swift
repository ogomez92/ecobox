import SwiftUI

struct FolderCreationView: View {
    var parentDirectory: URL?
    var onCreated: ((URL) -> Void)?
    @State private var folderName: String = ""
    @State private var statusMessage: String?
    @FocusState private var isFolderNameEditFieldFocused
    @Environment(\.dismiss) private var dismiss

    private let fileManager: FileManager = .default
    private var defaultDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(NSLocalizedString("Nueva carpeta", comment: "new folder"))
                .font(.headline)

            HStack {
                TextField(NSLocalizedString("Nombre de la carpeta", comment: "folder name"), text: $folderName)
                    .textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.none)
                    .disableAutocorrection(true)
                    .focused($isFolderNameEditFieldFocused)
                    .accessibilityLabel(Text(NSLocalizedString("Nombre de la carpeta", comment: "folder name")))

                Button {
                    createFolder()
                } label: {
                    Label(NSLocalizedString("Crear", comment: "create"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)

                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            }
            .onAppear { isFolderNameEditFieldFocused = true}

            if let statusMessage {
                Text(statusMessage)
                    .font(.footnote)
                    .foregroundStyle(statusMessage.hasPrefix("Error") ? .red : .secondary)
            }

            Text(NSLocalizedString("Los archivos que importes desde la vista Compartir se pueden colocar en esta carpeta para reflejar tu organización.", comment: "folder explanation"))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private func createFolder() {
        let trimmed = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let base = parentDirectory ?? defaultDirectory
        let newFolderURL = base.appendingPathComponent(trimmed, isDirectory: true)
        do {
            try fileManager.createDirectory(at: newFolderURL, withIntermediateDirectories: true)
            statusMessage = String(format: NSLocalizedString("Creado: %@", comment: "folder created status"), newFolderURL.lastPathComponent)
            AccessibilityNotification.Announcement(NSLocalizedString("Carpeta creada", comment: "folder created announcement")).post()
            onCreated?(newFolderURL)
            // Dismiss shortly to let announcement complete
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                dismiss()
            }
        } catch {
            statusMessage = String(format: NSLocalizedString("Error: %@", comment: "error status"), error.localizedDescription)
            AccessibilityNotification.Announcement(NSLocalizedString("No se pudo crear la carpeta", comment: "folder create failed")).post()
        }
    }
}

#Preview {
    FolderCreationView()
}
