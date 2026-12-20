import SwiftUI

struct ICloudBackupView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var backupService = ICloudBackupService.shared
    @State private var showBackupConfirm = false
    @State private var showRestoreConfirm = false
    @State private var showDeleteConfirm = false
    @State private var backupError: String?

    var body: some View {
        Form {
            Section {
                Text(NSLocalizedString(
                    "Crea una copia de seguridad de tus archivos de audio y tu progreso de escucha en iCloud. Tus datos se almacenan de forma privada en tu cuenta de iCloud y solo tú puedes acceder a ellos. La información viaja directamente a los servidores de Apple y no pasa por ningún otro servidor.",
                    comment: "iCloud backup privacy explanation"
                ))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Section(header: Text(NSLocalizedString("Acciones", comment: "actions section header"))) {
                Button {
                    showBackupConfirm = true
                } label: {
                    HStack {
                        Label(NSLocalizedString("Crear copia de seguridad", comment: "create backup button"), systemImage: "icloud.and.arrow.up")
                        Spacer()
                        if backupService.activeOperation == .backup {
                            ProgressView()
                        }
                    }
                }
                .disabled(backupService.isWorking)
                .confirmationDialog(
                    NSLocalizedString("Se copiarán todos tus archivos de audio y tu progreso de escucha a iCloud. Los archivos que ya estén respaldados no se volverán a subir.", comment: "backup confirm message"),
                    isPresented: $showBackupConfirm,
                    titleVisibility: .visible
                ) {
                    Button(NSLocalizedString("Crear copia de seguridad", comment: "confirm backup")) {
                        Task { await performBackup() }
                    }
                }

                Button {
                    showRestoreConfirm = true
                } label: {
                    HStack {
                        Label(NSLocalizedString("Restaurar copia de seguridad", comment: "restore backup button"), systemImage: "icloud.and.arrow.down")
                        Spacer()
                        if backupService.activeOperation == .restore {
                            ProgressView()
                        }
                    }
                }
                .disabled(backupService.isWorking)
                .confirmationDialog(
                    NSLocalizedString("Se descargarán los archivos de audio y el progreso de escucha desde iCloud. Los archivos que ya tengas no se duplicarán.", comment: "restore confirm message"),
                    isPresented: $showRestoreConfirm,
                    titleVisibility: .visible
                ) {
                    Button(NSLocalizedString("Restaurar", comment: "confirm restore")) {
                        Task { await performRestore() }
                    }
                }

                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    HStack {
                        Label(NSLocalizedString("Eliminar copia de iCloud", comment: "delete icloud backup button"), systemImage: "trash")
                            .foregroundStyle(.red)
                        Spacer()
                        if backupService.activeOperation == .delete {
                            ProgressView()
                        }
                    }
                }
                .disabled(backupService.isWorking)
                .confirmationDialog(
                    NSLocalizedString("Se eliminará toda la copia de seguridad de iCloud. Tus archivos locales no se verán afectados. Esta acción no se puede deshacer.", comment: "delete backup confirm message"),
                    isPresented: $showDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button(NSLocalizedString("Eliminar de iCloud", comment: "confirm delete backup"), role: .destructive) {
                        Task { await performDelete() }
                    }
                }
            }

            if backupService.isWorking {
                Section(header: Text(NSLocalizedString("Progreso", comment: "progress section header"))) {
                    VStack(alignment: .leading, spacing: 8) {
                        ProgressView(value: backupService.progressFraction)
                        Text(backupService.progress)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if let error = backupError {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            } else if !backupService.progress.isEmpty {
                Section {
                    Label(backupService.progress, systemImage: "checkmark.circle")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                }
            }

            if !backupService.isWorking && backupService.pendingUploads > 0 {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(String(
                            format: NSLocalizedString("iCloud está sincronizando %d archivos…", comment: "pending uploads count"),
                            backupService.pendingUploads
                        ))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section(header: Text(NSLocalizedString("Información", comment: "info section header"))) {
                if let date = backupService.lastBackupDate {
                    HStack {
                        Text(NSLocalizedString("Última copia de seguridad", comment: "last backup label"))
                        Spacer()
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(NSLocalizedString("Aún no se ha creado ninguna copia de seguridad.", comment: "no backup yet"))
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Text(NSLocalizedString(
                    "La copia de seguridad incluye todos tus archivos de audio, posiciones de reproducción, marcadores y favoritos. Solo se suben los archivos nuevos o modificados, por lo que las copias siguientes son más rápidas. Puedes usar esta función para transferir tu biblioteca a otro dispositivo o recuperarla si reinstalas la app.",
                    comment: "iCloud backup details explanation"
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .navigationTitle(NSLocalizedString("Copia de seguridad", comment: "icloud backup view title"))
        .navigationBarTitleDisplayMode(.inline)
        .tutorialTip(.backup)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(NSLocalizedString("Cerrar", comment: "close")) { dismiss() }
            }
        }
        .task {
            await backupService.refreshLastBackupDate()
            await backupService.refreshPendingUploads()
            if backupService.pendingUploads > 0 {
                await backupService.monitorUploadProgress()
            }
        }
    }

    private func performBackup() async {
        backupError = nil
        do {
            try await backupService.backup()
            // Monitor iCloud upload progress in background
            if backupService.pendingUploads > 0 {
                Task { await backupService.monitorUploadProgress() }
            }
        } catch is CancellationError {
            print("[iCloudBackup] backup cancelled")
        } catch {
            print("[iCloudBackup] backup error: \(error)")
            backupError = error.localizedDescription
        }
    }

    private func performRestore() async {
        backupError = nil
        do {
            try await backupService.restore()
        } catch is CancellationError {
            print("[iCloudBackup] restore cancelled")
        } catch {
            print("[iCloudBackup] restore error: \(error)")
            backupError = error.localizedDescription
        }
    }

    private func performDelete() async {
        backupError = nil
        do {
            try await backupService.deleteBackup()
        } catch is CancellationError {
            print("[iCloudBackup] delete cancelled")
        } catch {
            print("[iCloudBackup] delete error: \(error)")
            backupError = error.localizedDescription
        }
    }
}
