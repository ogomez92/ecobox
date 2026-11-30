import SwiftUI
      import UniformTypeIdentifiers
import UIKit

struct ShareView: View {
    var destinationDirectory: URL?
    var onImportCompleted: (() -> Void)?
    var onFolderCreated: (() -> Void)?
    @State private var isImporterPresented = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var isImporterAlertShown = false
    @State private var isCreatingFolder = false
    @State private var isCreatingRadio = false
    @State private var importProgress: FileImportService.Progress?
    @State private var importTask: Task<Void, Never>?
    @State private var isProgressAlertShown = false
    @State private var lastCompletedCount: Int = 0
    @State private var isCancelling = false
    @State private var showAddContentTip = false

    private let importService = FileImportService()

    var body: some View {
        VStack(spacing: 16) {
            Button {
                // First time: explain supported formats, then open the chooser.
                if TutorialCenter.consume(.addContent) {
                    showAddContentTip = true
                } else {
                    isImporterAlertShown = true
                }
            } label: {
                Label(NSLocalizedString("Añadir Contenido", comment: "add content"), systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(isImporting)


            if let importError {
                Text(importError)
                    .foregroundStyle(.red)
                    .accessibilityLabel(Text("Error de importación"))
            }
        }
        .padding()
        .alert(TutorialTip.addContent.title, isPresented: $showAddContentTip) {
            Button(TutorialTip.dismissButtonTitle) { isImporterAlertShown = true }
        } message: {
            Text(TutorialTip.addContent.message)
        }
        .alert(NSLocalizedString("Selecciona el origen del contenido", comment: "select content source"), isPresented: $isImporterAlertShown) {
            Button(NSLocalizedString("Desde Archivos", comment: "from files")) {
                isImporterPresented = true
            }
            Button(NSLocalizedString("Crear Carpeta", comment: "create folder")) {
                isCreatingFolder = true
            }
            Button(NSLocalizedString("Añadir radio a esta carpeta", comment: "add radio option")) {
                isCreatingRadio = true
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) {}
        }
        .overlay(alignment: .center) {
            if false && isProgressAlertShown {
                ZStack {
                    Color.black.opacity(0.25).ignoresSafeArea()
                    VStack(spacing: 12) {
                        Text(NSLocalizedString("Importando…", comment: "importing")).font(.headline)
                        if let p = importProgress {
                            Text("\(p.completed)/\(p.total)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            if let name = p.currentFileName {
                                Text(name)
                                    .font(.footnote)
                                    .multilineTextAlignment(.center)
                                    .lineLimit(2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(NSLocalizedString("Preparando…", comment: "preparing")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        Button(role: .cancel) {
                            importTask?.cancel()
                        } label: {
                            Text(NSLocalizedString("Cancelar", comment: "cancel")).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(16)
                    .frame(maxWidth: 320)
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(radius: 10)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .sheet(isPresented: $isCreatingFolder) {
            FolderCreationView(parentDirectory: destinationDirectory) { _ in
                isCreatingFolder = false
                onFolderCreated?()
            }
        }
        .sheet(isPresented: $isCreatingRadio) {
            RadioCreationView(parentDirectory: destinationDirectory) { _ in
                isCreatingRadio = false
                onImportCompleted?()
            }
        }
        .fullScreenCover(isPresented: $isProgressAlertShown) {
            ImportProgressView(progress: importProgress, isCancelling: isCancelling) {
                isCancelling = true
                importTask?.cancel()
            }
            .interactiveDismissDisabled(true)
        }
        
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.folder, .item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                // Service handles background execution
                importTask = Task(priority: .userInitiated) {
                    isImporting = true
                    importError = nil
                    importProgress = nil
                    lastCompletedCount = 0
                    isProgressAlertShown = true
                    isCancelling = false

                    do {
                        try await importService.importItems(urls, destinationRoot: destinationDirectory) { progress in
                            Task { @MainActor in
                                if progress.completed > lastCompletedCount {
                                    lastCompletedCount = progress.completed
                                    lightHaptic()
                                }
                                importProgress = progress
                            }
                        }
                        isImporting = false
                        importTask = nil
                        isProgressAlertShown = false
                        isCancelling = false
                        onImportCompleted?()
                    } catch is CancellationError {
                        isImporting = false
                        importTask = nil
                        importProgress = nil
                        isProgressAlertShown = false
                        isCancelling = false
                        onImportCompleted?()
                    } catch {
                        importError = error.localizedDescription
                        isImporting = false
                        importTask = nil
                        isProgressAlertShown = false
                        isCancelling = false
                    }
                }
            case .failure(let error):
                importError = error.localizedDescription
            }
        }
    }

    private func lightHaptic() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
    }
}

#Preview {
    ShareView()
}
