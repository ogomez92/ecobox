import SwiftUI

/// One folder of the server library, with the iPhone's sorting and recursive search.
struct FolderView: View {
    @State private var model: RemoteLibraryViewModel
    @State private var isSorting = false
    @AppStorage("sortOption") private var savedSort = LibrarySortOption.name

    init(client: RemoteAPIClient, path: String) {
        _model = State(initialValue: RemoteLibraryViewModel(client: client, currentPath: path))
    }

    /// What the watch can open. Radio files and unconverted books are not playable from the
    /// remote library on the iPhone either.
    private var entries: [RemoteFileEntry] {
        model.filtered.filter { $0.isDirectory || $0.isAudio }
    }

    var body: some View {
        List {
            if let message = model.errorMessage {
                Text(message)
                Button(NSLocalizedString("Reintentar", comment: "retry")) { Task { await model.load() } }
            } else if entries.isEmpty {
                if model.isLoading || model.isSearching {
                    ProgressView()
                } else {
                    Text(NSLocalizedString("Sin resultados", comment: "no results")).foregroundStyle(.secondary)
                }
            }
            ForEach(entries) { entry in
                NavigationLink(value: route(for: entry)) { row(for: entry) }
            }
        }
        .searchable(text: $model.searchText, prompt: NSLocalizedString("Buscar archivos...", comment: "search placeholder"))
        .onChange(of: model.searchText) { _, _ in model.applyFilter() }
        .navigationTitle(model.breadcrumbs.last?.name ?? NSLocalizedString("Servidor remoto", comment: "remote root title"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { isSorting = true } label: { Image(systemName: "arrow.up.arrow.down") }
                    .accessibilityLabel(Text(NSLocalizedString("Ordenar", comment: "watch: sort button")))
                    .accessibilityValue(Text(NSLocalizedString(model.sortOption.rawValue, comment: "sort option")))
            }
        }
        .sheet(isPresented: $isSorting) {
            SortSheet(selected: model.sortOption) { model.setSortOption($0) }
        }
        .tutorialTip(.watchLibrary)
        // Also on the way back: from the player, so "recently played" is up to date, and
        // from a subfolder, where another order may have been chosen.
        .onAppear {
            if model.sortOption != savedSort { model.setSortOption(savedSort) }
            Task { await model.load() }
        }
    }

    private func route(for entry: RemoteFileEntry) -> Route {
        if entry.isBookFolderResolved { return .play(.textBook(path: entry.path), title: entry.name) }
        if entry.isChapteredFolderResolved { return .play(.remoteBook(path: entry.path), title: entry.name) }
        if entry.isDirectory { return .folder(path: entry.path) }
        return .play(.remoteFile(path: entry.path), title: entry.name)
    }

    @ViewBuilder
    private func row(for entry: RemoteFileEntry) -> some View {
        if entry.isBookFolderResolved {
            IconRow(entry.name, systemImage: "book.fill", detail: NSLocalizedString("Libro", comment: "book"))
        } else if entry.isChapteredFolderResolved {
            IconRow(entry.name, systemImage: "books.vertical", detail: NSLocalizedString("Libro por capítulos", comment: "chaptered book"))
        } else if entry.isDirectory {
            IconRow(entry.name, systemImage: "folder", detail: NSLocalizedString("Carpeta", comment: "folder"))
        } else {
            let length = entry.duration.flatMap { $0 > 0 ? formatHMSCompact($0) : nil }
            IconRow(entry.name, systemImage: "waveform", detail: length)
        }
    }
}

/// The iPhone's three sort orders. Choosing one applies it, here and in every other
/// folder, and closes the sheet.
private struct SortSheet: View {
    let selected: LibrarySortOption
    let onSelect: (LibrarySortOption) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(LibrarySortOption.allCases, id: \.self) { option in
                Button {
                    onSelect(option)
                    dismiss()
                } label: {
                    HStack {
                        Text(NSLocalizedString(option.rawValue, comment: "sort option"))
                        Spacer()
                        if option == selected {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityAddTraits(option == selected ? .isSelected : [])
            }
            .navigationTitle(NSLocalizedString("Ordenar", comment: "watch: sort button"))
        }
    }
}

/// The server's "recently opened" list.
struct RecentsView: View {
    let client: RemoteAPIClient
    @State private var entries: [RemoteRecentEntry] = []
    @State private var isLoading = true
    @State private var errorMessage: String?

    var body: some View {
        List {
            if let errorMessage {
                Text(errorMessage)
                Button(NSLocalizedString("Reintentar", comment: "retry")) { Task { await load() } }
            } else if entries.isEmpty {
                if isLoading {
                    ProgressView()
                } else {
                    Text(NSLocalizedString("Sin resultados", comment: "no results")).foregroundStyle(.secondary)
                }
            }
            ForEach(entries) { entry in
                NavigationLink(value: route(for: entry.target)) {
                    IconRow(entry.name, systemImage: entry.target.kind.systemImage, detail: entry.target.kind.localizedLabel)
                }
            }
        }
        .navigationTitle(NSLocalizedString("Recientes", comment: "recents title"))
        .onAppear { Task { await load() } }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await client.recent().filter { ![.radio, .rawbook].contains($0.target.kind) }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func route(for target: RemoteRecentEntry.Target) -> Route {
        switch target.kind {
        case .chaptered, .daisy: return .play(.remoteBook(path: target.path), title: target.name)
        case .book: return .play(.textBook(path: target.path), title: target.name)
        case .file, .radio: return .play(.remoteFile(path: target.path), title: target.name)
        case .folder, .rawbook: return .folder(path: target.path)
        }
    }
}
