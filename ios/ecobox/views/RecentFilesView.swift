import SwiftUI

// MARK: - Shared row

/// One row of a Recents list, local or remote. Every entry is openable, including
/// entries whose file has since been deleted: those are marked "no longer available"
/// both visually and in their accessible name, followed by where they open instead.
struct RecentEntryRow: View {
    let name: String
    let kind: RecentKind
    /// Folder the entry lived in; empty for a top-level entry.
    let folder: String
    let accessedAt: Date
    let exists: Bool
    /// Name of the folder a missing entry opens instead; empty = the library root.
    let fallbackName: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: kind.systemImage)
                .foregroundStyle(exists ? Color.secondary : Color.orange)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .lineLimit(1)
                    .strikethrough(!exists)
                    .foregroundStyle(exists ? .primary : .secondary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(formatRelativeAccessTime(accessedAt))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var folderLabel: String {
        folder.isEmpty ? NSLocalizedString("Inicio", comment: "library root folder name") : folder
    }

    private var fallbackLabel: String {
        fallbackName.isEmpty
            ? NSLocalizedString("se abre la carpeta de inicio", comment: "recent: missing entry opens root")
            : String(format: NSLocalizedString("se abre %@", comment: "recent: missing entry opens folder"), fallbackName)
    }

    private var subtitle: String {
        if exists { return folderLabel }
        return "\(NSLocalizedString("Ya no está disponible", comment: "recent: file missing")) — \(fallbackLabel)"
    }

    private var accessibilityText: String {
        var parts = [
            name,
            kind.localizedLabel,
            String(format: NSLocalizedString("en %@", comment: "recent: in folder"), folderLabel),
            formatRelativeAccessTime(accessedAt)
        ]
        if !exists {
            parts.append(NSLocalizedString("Ya no está disponible", comment: "recent: file missing"))
            parts.append(fallbackLabel)
        }
        return parts.joined(separator: ", ")
    }
}

private struct RecentEmptyState: View {
    var body: some View {
        ContentUnavailableView(
            NSLocalizedString("Nada reciente todavía", comment: "recent: empty title"),
            systemImage: "clock",
            description: Text(NSLocalizedString("Los archivos que reproduzcas o leas aparecerán aquí, los más recientes primero.", comment: "recent: empty hint"))
        )
    }
}

// MARK: - Local

/// Recently opened items of the local library — the iOS twin of the web app's
/// "Recent" tab. Backed by `RecentFilesStore`; tapping an entry opens the player,
/// the book reader or the folder browser depending on what the target is *now*.
struct RecentFilesView: View {
    let rootURL: URL
    private let store = RecentFilesStore.shared
    @State private var entries: [ResolvedRecentEntry] = []
    @State private var showClearConfirm = false

    var body: some View {
        Group {
            if entries.isEmpty {
                RecentEmptyState()
            } else {
                List {
                    ForEach(entries) { entry in
                        NavigationLink {
                            destination(for: entry)
                        } label: {
                            RecentEntryRow(
                                name: entry.record.name,
                                kind: entry.exists ? entry.targetKind : entry.record.kind,
                                folder: RecentFilesStore.parentPath(of: entry.record.relativePath),
                                accessedAt: entry.record.accessedAt,
                                exists: entry.exists,
                                fallbackName: entry.targetName
                            )
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                store.remove(entry.record)
                                refresh()
                            } label: {
                                Label(NSLocalizedString("Quitar de recientes", comment: "remove from recents"), systemImage: "clock.badge.xmark")
                            }
                        }
                        .accessibilityAction(named: Text(NSLocalizedString("Quitar de recientes", comment: "remove from recents"))) {
                            store.remove(entry.record)
                            refresh()
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(NSLocalizedString("Recientes", comment: "recents title"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Image(systemName: "trash").accessibilityHidden(true)
                    }
                    .accessibilityLabel(NSLocalizedString("Vaciar recientes", comment: "clear recents"))
                }
            }
        }
        .confirmationDialog(
            NSLocalizedString("¿Vaciar la lista de recientes?", comment: "clear recents confirm title"),
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button(NSLocalizedString("Vaciar recientes", comment: "clear recents"), role: .destructive) {
                store.removeAll()
                refresh()
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) {}
        } message: {
            Text(NSLocalizedString("Tus archivos y posiciones de reproducción no se tocan; solo se borra esta lista.", comment: "clear recents confirm message"))
        }
        // Re-resolved on every appearance: coming back from the player reorders the
        // list, and a deletion in between changes where an entry points.
        .onAppear { refresh() }
    }

    private func refresh() {
        entries = store.resolved()
    }

    @ViewBuilder
    private func destination(for entry: ResolvedRecentEntry) -> some View {
        switch entry.targetKind {
        case .file, .radio, .chaptered, .daisy:
            FilePlaybackView(fileURL: entry.targetURL)
        case .book:
            BookReaderView(provider: LocalBookReadingService(folderURL: entry.targetURL,
                                                             metadata: try? SwiftDataMetadataService()))
        case .rawbook:
            // Not playable until converted — open its folder, where the Convert action lives.
            MediaExplorer(rootURL: rootURL, initialURL: entry.targetURL.deletingLastPathComponent())
        case .folder:
            MediaExplorer(rootURL: rootURL, initialURL: entry.targetURL)
        }
    }
}

// MARK: - Remote

/// Recently opened items on the Ecobox server (`GET /api/recent`). The server resolves
/// each entry to a target that still exists and hides protected content for a locked
/// session, so this view only has to render and route.
struct RemoteRecentFilesView: View {
    let client: RemoteAPIClient
    private let metadataService: RemoteMetadataService
    @State private var entries: [RemoteRecentEntry] = []
    @State private var isLoading = false
    @State private var loaded = false
    @State private var errorMessage: String?

    init(client: RemoteAPIClient) {
        self.client = client
        self.metadataService = RemoteMetadataService(client: client)
    }

    var body: some View {
        Group {
            if isLoading && !loaded {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, entries.isEmpty {
                ContentUnavailableView {
                    Label(NSLocalizedString("No se pudieron cargar los recientes", comment: "recent: load failed"), systemImage: "wifi.exclamationmark")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(NSLocalizedString("Reintentar", comment: "retry")) {
                        Task { await load() }
                    }
                }
            } else if entries.isEmpty {
                RecentEmptyState()
            } else {
                List(entries) { entry in
                    NavigationLink {
                        destination(for: entry)
                    } label: {
                        RecentEntryRow(
                            name: entry.name,
                            kind: entry.exists ? entry.target.kind : entry.kind,
                            folder: RecentFilesStore.parentPath(of: entry.path),
                            accessedAt: entry.accessedAt,
                            exists: entry.exists,
                            fallbackName: entry.target.name
                        )
                    }
                }
                .listStyle(.plain)
                .refreshable { await load() }
            }
        }
        .navigationTitle(NSLocalizedString("Recientes", comment: "recents title"))
        .navigationBarTitleDisplayMode(.inline)
        // Re-fetched on every appearance (not just the first): coming back from the
        // player reorders the list, and a play on another device changes it too.
        .onAppear { Task { await load() } }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            entries = try await client.recent()
            errorMessage = nil
            loaded = true
        } catch let err as RemoteAPIError {
            errorMessage = err.errorDescription ?? String(describing: err)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @ViewBuilder
    private func destination(for entry: RemoteRecentEntry) -> some View {
        let target = entry.target
        switch target.kind {
        case .file, .radio, .chaptered, .daisy:
            if let mediaURL = RemoteServerStore.shared.authedMediaURL(for: target.path) {
                FilePlaybackView(
                    fileURL: mediaURL,
                    metadataService: metadataService,
                    mediaKind: .audiobookRemote,
                    remoteAPIClient: client,
                    isChapteredBook: target.kind == .chaptered || target.kind == .daisy
                )
            } else {
                ContentUnavailableView(
                    NSLocalizedString("No se puede cargar", comment: "unable to load"),
                    systemImage: "exclamationmark.triangle"
                )
            }
        case .book:
            BookReaderView(provider: RemoteBookReadingService(client: client, path: target.path))
        case .rawbook:
            RemoteLibraryView(client: client, currentPath: RecentFilesStore.parentPath(of: target.path))
        case .folder:
            RemoteLibraryView(client: client, currentPath: target.path)
        }
    }
}
