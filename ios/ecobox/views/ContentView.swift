import SwiftUI

struct ContentView: View {
    @State private var viewModel = ViewModel()
    @State private var showingShare = false
    @EnvironmentObject private var importOverlay: ImportOverlayModel

    var body: some View {
        NavigationStack {
            VStack {
                MediaExplorer()
            }
            .padding()
            .navigationTitle(NSLocalizedString("Ecobox", comment: "app name"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .fullScreenCover(
            isPresented: Binding(get: { importOverlay.isPresenting }, set: { importOverlay.isPresenting = $0 })
        ) {
            ImportProgressView(progress: importOverlay.progress.map { FileImportService.Progress(total: $0.total, completed: $0.completed, currentFileName: $0.currentFileName) }, isCancelling: importOverlay.isCancelling) {
                importOverlay.cancel()
            }
            .interactiveDismissDisabled(true)
        }
    }
}

#Preview {
    ContentView()
}
