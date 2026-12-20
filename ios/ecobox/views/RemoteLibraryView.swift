import SwiftUI
import ZIPFoundation

struct RemoteLibraryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var viewModel: RemoteLibraryViewModel
    @State private var showUnlockSheet = false
    @State private var pendingDeletion: RemoteFileEntry?
    @State private var showDeleteAlert = false
    @State private var download: DownloadState?
    @State private var downloadTask: Task<Void, Never>?
    @State private var isCancellingDownload = false
    @State private var downloadError: String?
    @State private var convertingBookPath: String?
    @State private var bookConvertError: String?
    @State private var showBookBetaAlert = false
    @State private var showEditServer = false
    @State private var showNewFolder = false
    private let store = RemoteServerStore.shared
    private let client: RemoteAPIClient
    private let metadataService: RemoteMetadataService

    /// Snapshot of an in-progress download — driven from the streaming callback.
    struct DownloadState: Equatable {
        let name: String
        let isFolder: Bool
        var received: Int64
        var total: Int64?
    }

    init(client: RemoteAPIClient, currentPath: String = "") {
        self.client = client
        self.metadataService = RemoteMetadataService(client: client)
        _viewModel = State(initialValue: RemoteLibraryViewModel(client: client, currentPath: currentPath))
    }

    var body: some View {
        VStack(spacing: 0) {
            if viewModel.isLoading && viewModel.entries.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let msg = viewModel.errorMessage, viewModel.entries.isEmpty {
                ContentUnavailableView(
                    NSLocalizedString("No se puede cargar", comment: "unable to load"),
                    systemImage: "wifi.exclamationmark",
                    description: Text(msg)
                )
            } else if viewModel.entries.isEmpty {
                ContentUnavailableView(
                    NSLocalizedString("Sin archivos", comment: "no files"),
                    systemImage: "folder",
                    description: Text("")
                )
            } else {
                headerControls
                if viewModel.filtered.isEmpty, viewModel.isSearching {
                    ProgressView(NSLocalizedString("Buscando en subcarpetas…", comment: "remote recursive search in progress"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if viewModel.filtered.isEmpty {
                    ContentUnavailableView(
                        NSLocalizedString("Sin resultados", comment: "no results"),
                        systemImage: "magnifyingglass",
                        description: Text(NSLocalizedString("No se encontraron archivos que coincidan con tu búsqueda", comment: "no matching files"))
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(viewModel.filtered) { entry in
                        decorated(entry)
                    }
                    .listStyle(.plain)
                }
                footer
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .tutorialTip(.remoteLibrary)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    RemoteRecentFilesView(client: client)
                } label: {
                    Image(systemName: "clock").accessibilityHidden(true)
                }
                .accessibilityLabel(NSLocalizedString("Recientes", comment: "recents title"))
                .accessibilityHint(NSLocalizedString("Ver archivos abiertos recientemente", comment: "recents hint"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        showNewFolder = true
                    } label: {
                        Label(NSLocalizedString("Nueva carpeta", comment: "new folder"), systemImage: "folder.badge.plus")
                    }

                    Divider()

                    if store.isUnlocked {
                        Button {
                            Task { await lockProtected() }
                        } label: {
                            Label(NSLocalizedString("Bloquear contenido protegido", comment: "lock protected content"), systemImage: "lock")
                        }
                    } else {
                        Button {
                            showUnlockSheet = true
                        } label: {
                            Label(NSLocalizedString("Desbloquear contenido protegido", comment: "unlock protected content"), systemImage: "lock.open")
                        }
                    }

                    Divider()

                    Button {
                        showEditServer = true
                    } label: {
                        Label(NSLocalizedString("Editar servidor", comment: "edit server"), systemImage: "pencil")
                    }

                    Button(role: .destructive) {
                        signOut()
                    } label: {
                        Label(NSLocalizedString("Cerrar sesión", comment: "sign out"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel(Text(NSLocalizedString("Más acciones", comment: "more actions")))
            }
        }
        .alert(NSLocalizedString("¿Eliminar elemento?", comment: "delete alert title"), isPresented: $showDeleteAlert, presenting: pendingDeletion) { entry in
            Button(NSLocalizedString("Eliminar", comment: "delete"), role: .destructive) {
                Task { await viewModel.delete(entry) }
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) { pendingDeletion = nil }
        } message: { entry in
            Text(String(format: NSLocalizedString("¿Seguro que quieres eliminar %@? Esta aplicación no tiene papelera.", comment: "delete confirmation message"), entry.name))
        }
        .sheet(isPresented: $showUnlockSheet) {
            RemoteUnlockView(client: client, onUnlocked: {
                Task { await viewModel.load() }
            })
        }
        .sheet(isPresented: $showNewFolder) {
            RemoteFolderCreationView(client: client, parentPath: viewModel.currentPath) { _ in
                Task {
                    await viewModel.load()
                    await store.refreshStorage(using: client)
                }
            }
        }
        .sheet(isPresented: $showEditServer) {
            NavigationStack {
                RemoteLoginView(onConnected: {
                    // URL/password may have changed; this view's `client` is built
                    // from the old config at init and can't be rebuilt in place, so
                    // pop back home — re-entering rebuilds the client with new creds.
                    showEditServer = false
                    dismiss()
                })
            }
        }
        .sheet(isPresented: Binding(get: { download != nil }, set: { _ in })) {
            if let state = download {
                DownloadProgressSheet(
                    state: state,
                    isCancelling: isCancellingDownload,
                    onCancel: {
                        isCancellingDownload = true
                        downloadTask?.cancel()
                    }
                )
                .interactiveDismissDisabled()
            }
        }
        .alert(NSLocalizedString("Error de descarga", comment: "download error title"),
               isPresented: Binding(get: { downloadError != nil }, set: { if !$0 { downloadError = nil } })) {
            Button(NSLocalizedString("OK", comment: "ok"), role: .cancel) { downloadError = nil }
        } message: {
            Text(downloadError ?? "")
        }
        .alert(NSLocalizedString("No se pudo convertir el libro", comment: "book conversion failed"),
               isPresented: Binding(get: { bookConvertError != nil }, set: { if !$0 { bookConvertError = nil } })) {
            Button(NSLocalizedString("OK", comment: "ok"), role: .cancel) { bookConvertError = nil }
        } message: {
            Text(bookConvertError ?? "")
        }
        .alert(TutorialTip.bookBeta.title, isPresented: $showBookBetaAlert) {
            Button(TutorialTip.dismissButtonTitle, role: .cancel) {}
        } message: {
            Text(TutorialTip.bookBeta.message)
        }
        .task {
            await viewModel.load()
            // Only fetch storage if we don't have a cached value yet — sub-folder
            // navigations reuse the value cached on RemoteServerStore.
            if store.storage == nil {
                await store.refreshStorage(using: client)
            }
        }
        .refreshable {
            // Pull-to-refresh always re-fetches both listing and storage.
            await viewModel.load()
            await store.refreshStorage(using: client)
        }
        .onChange(of: scenePhase) { _, phase in
            // App returning to foreground may have stale storage (e.g., user uploaded
            // a file from a desktop browser while iOS was backgrounded).
            if phase == .active {
                Task { await store.refreshStorage(using: client) }
            }
        }
    }

    @ViewBuilder
    private var headerControls: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(NSLocalizedString("Buscar archivos...", comment: "search placeholder"), text: $viewModel.searchText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onChange(of: viewModel.searchText) { _, _ in viewModel.applyFilter() }
                if !viewModel.searchText.isEmpty {
                    Button {
                        viewModel.searchText = ""
                        viewModel.applyFilter()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(NSLocalizedString("Limpiar búsqueda", comment: "clear search")))
                }
            }
            .padding(8)
            .background(Color(.systemGray6))
            .cornerRadius(10)

            HStack {
                Text(NSLocalizedString("Ordenar por:", comment: "sort by"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { viewModel.sortOption },
                    set: { viewModel.setSortOption($0) }
                )) {
                    ForEach(MediaExplorer.SortOption.allCases, id: \.self) { option in
                        Text(option.shortTitle).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }

            if viewModel.isShowingSearch {
                HStack(spacing: 6) {
                    if viewModel.isSearching {
                        ProgressView().controlSize(.mini)
                        Text(NSLocalizedString("Buscando en subcarpetas…", comment: "remote recursive search in progress"))
                    } else if let total = viewModel.searchTotal {
                        let shown = viewModel.filtered.count
                        Text(shown < total
                             ? String(format: NSLocalizedString("Mostrando los primeros %d de %d", comment: "search: showing first n of total"), shown, total)
                             : String(format: NSLocalizedString("%d resultados", comment: "search: result count"), total))
                    }
                    Spacer(minLength: 0)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    /// Entry name, plus — while a recursive search is showing — the sub-folder it was
    /// found in, so two same-named results in different folders can be told apart.
    @ViewBuilder
    private func nameLabel(_ entry: RemoteFileEntry) -> some View {
        let parent = RecentFilesStore.parentPath(of: entry.path)
        if viewModel.isShowingSearch, parent != viewModel.currentPath {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).lineLimit(1)
                Text(relativeFolder(parent))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        } else {
            Text(entry.name).lineLimit(1)
        }
    }

    /// `folder` relative to the folder being browsed ("" means the browsed folder itself).
    private func relativeFolder(_ folder: String) -> String {
        let base = viewModel.currentPath
        if base.isEmpty { return folder }
        if folder.hasPrefix(base + "/") { return String(folder.dropFirst(base.count + 1)) }
        return folder
    }

    /// A row, or with large text a column, so that no label is broken across lines.
    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                localLibraryButton
                Spacer(minLength: 0)
                storageLabel
            }
            VStack(alignment: .leading, spacing: 10) {
                localLibraryButton
                storageLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal)
        .padding(.bottom, 6)
    }

    private var localLibraryButton: some View {
        Button {
            dismiss()
        } label: {
            Label(
                NSLocalizedString("Biblioteca local", comment: "local library footer button"),
                systemImage: "internaldrive"
            )
        }
        .accessibilityHint(Text(NSLocalizedString("Volver a la biblioteca local", comment: "back to local hint")))
    }

    @ViewBuilder
    private var storageLabel: some View {
        if let storage = store.storage {
            let usedGB = Double(storage.used) / 1_000_000_000.0
            let freeGB = Double(storage.free) / 1_000_000_000.0
            Text(String(format: NSLocalizedString("🟥 %.1f GB   🟩 %.1f GB", comment: "used and free space footer"), usedGB, freeGB))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityLabel("\(NSLocalizedString("Espacio usado", comment: "used space")): \(String(format: "%.1f", usedGB)) GB, \(NSLocalizedString("Espacio libre", comment: "free space")): \(String(format: "%.1f", freeGB)) GB")
        }
    }

    private var navigationTitle: String {
        if viewModel.currentPath.isEmpty {
            return NSLocalizedString("Servidor remoto", comment: "remote root title")
        }
        return viewModel.breadcrumbs.last?.name ?? viewModel.currentPath
    }

    @ViewBuilder
    private func row(for entry: RemoteFileEntry) -> some View {
        if (entry.isProtected ?? false), !store.isUnlocked {
            // Server only sends `isProtected: true` items when the cookie is unlocked,
            // so this branch is rarely hit — but if state ever drifts, render an
            // explicit locked row that prompts the user to unlock on tap.
            Button {
                showUnlockSheet = true
            } label: {
                HStack {
                    Image(systemName: "lock")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    Text(entry.name)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "key")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel("\(NSLocalizedString("Carpeta protegida", comment: "protected folder")): \(entry.name)")
            .accessibilityHint(Text(NSLocalizedString("Toca para desbloquear", comment: "tap to unlock hint")))
        } else if entry.isBookFolderResolved {
            NavigationLink {
                BookReaderView(provider: RemoteBookReadingService(client: client, path: entry.path))
            } label: {
                HStack {
                    Image(systemName: "book.fill")
                        .foregroundStyle(.primary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    nameLabel(entry)
                    if entry.bookVerified == false {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    Image(systemName: "play.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(NSLocalizedString("Libro", comment: "book")) \(entry.name)")
        } else if entry.isChapteredFolderResolved {
            // A DAISY book or .CHAPTERED folder is one playable unit, not a folder to
            // browse: open the player on the folder itself, as the local library does.
            NavigationLink {
                if let folderURL = RemoteServerStore.shared.authedMediaURL(for: entry.path) {
                    FilePlaybackView(
                        fileURL: folderURL,
                        metadataService: metadataService,
                        mediaKind: .audiobookRemote,
                        remoteAPIClient: client,
                        isChapteredBook: true
                    )
                } else {
                    ContentUnavailableView(
                        NSLocalizedString("No se puede cargar", comment: "unable to load"),
                        systemImage: "exclamationmark.triangle"
                    )
                }
            } label: {
                HStack {
                    Image(systemName: "books.vertical")
                        .foregroundStyle(.primary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    nameLabel(entry)
                    if entry.isProtected == true {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Spacer()
                    Image(systemName: "play.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel({
                let base = "\(NSLocalizedString("Libro por capítulos", comment: "chaptered book")) \(entry.name)"
                return entry.isProtected == true
                    ? "\(base), \(NSLocalizedString("protegida", comment: "protected adjective"))"
                    : base
            }())
        } else if entry.isDirectory {
            NavigationLink {
                RemoteLibraryView(client: client, currentPath: entry.path)
            } label: {
                HStack {
                    Image(systemName: "folder")
                        .foregroundStyle(.primary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    nameLabel(entry)
                    if entry.isProtected == true {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Spacer()
                }
            }
            .accessibilityLabel({
                let base = "\(NSLocalizedString("Carpeta", comment: "folder")) \(entry.name)"
                return entry.isProtected == true
                    ? "\(base), \(NSLocalizedString("protegida", comment: "protected adjective"))"
                    : base
            }())
        } else if entry.isAudio {
            NavigationLink {
                if let mediaURL = RemoteServerStore.shared.authedMediaURL(for: entry.path) {
                    FilePlaybackView(
                        fileURL: mediaURL,
                        metadataService: metadataService,
                        mediaKind: .audiobookRemote,
                        remoteAPIClient: client
                    )
                } else {
                    ContentUnavailableView(
                        NSLocalizedString("No se puede cargar", comment: "unable to load"),
                        systemImage: "exclamationmark.triangle"
                    )
                }
            } label: {
                HStack {
                    Image(systemName: "waveform")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        nameLabel(entry)
                        if let duration = entry.duration, duration > 0 {
                            Text(formatHMSCompact(duration))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "play.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
        } else if entry.isRawBook == true {
            let converting = convertingBookPath == entry.path
            Button {
                convertRemoteBook(entry)
            } label: {
                HStack {
                    Image(systemName: "book.closed")
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 26)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        nameLabel(entry)
                        Text(converting
                             ? NSLocalizedString("Convirtiendo…", comment: "converting")
                             : NSLocalizedString("Libro sin convertir", comment: "unconverted book"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if converting {
                        ProgressView()
                    } else {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .disabled(converting)
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text(NSLocalizedString("Convertir a libro", comment: "convert to book")))
        } else {
            HStack {
                Image(systemName: "doc")
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26)
                    .accessibilityHidden(true)
                Text(entry.name)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
    }

    private func convertRemoteBook(_ entry: RemoteFileEntry) {
        guard convertingBookPath == nil else { return }
        convertingBookPath = entry.path
        if TutorialCenter.consume(.bookBeta) { showBookBetaAlert = true }
        Task {
            do {
                _ = try await client.convertBook(path: entry.path)
                await viewModel.load()
            } catch {
                bookConvertError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            convertingBookPath = nil
        }
    }

    private func signOut() {
        // Best-effort lock so the cookie is cleared on the server too.
        Task { await client.lock() }
        RemoteServerStore.shared.clear()
        dismiss()
    }

    private func lockProtected() async {
        await client.lock()
        store.markLocked()
        await viewModel.load()
    }

    // MARK: - Download

    /// Wraps each list row with the swipe-to-delete action plus (when applicable) a download
    /// context menu and VoiceOver rotor action. Locked-protected and unknown-file rows get
    /// neither — they aren't downloadable.
    @ViewBuilder
    private func decorated(_ entry: RemoteFileEntry) -> some View {
        let base = row(for: entry)
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    pendingDeletion = entry
                    showDeleteAlert = true
                } label: {
                    Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
                }
            }

        let downloadable = canDownload(entry)
        let protectable = canToggleProtection(entry)

        if downloadable || protectable {
            base
                .contextMenu {
                    if downloadable {
                        Button {
                            startDownload(entry: entry)
                        } label: {
                            Label(NSLocalizedString("Descargar al dispositivo", comment: "download to device"),
                                  systemImage: "arrow.down.circle")
                        }
                    }
                    if protectable {
                        Button {
                            Task { await viewModel.toggleProtection(entry) }
                        } label: {
                            Label(protectionActionTitle(entry),
                                  systemImage: entry.isProtected == true ? "lock.open" : "lock")
                        }
                    }
                }
                .accessibilityActions {
                    if downloadable {
                        Button(NSLocalizedString("Descargar al dispositivo", comment: "download to device")) {
                            startDownload(entry: entry)
                        }
                    }
                    if protectable {
                        Button(protectionActionTitle(entry)) {
                            Task { await viewModel.toggleProtection(entry) }
                        }
                    }
                }
        } else {
            base
        }
    }

    /// Protection can only be toggled by an unlocked session (the server answers 403
    /// otherwise). The server protects by path, so any listed file or folder qualifies.
    private func canToggleProtection(_ entry: RemoteFileEntry) -> Bool {
        store.isUnlocked
    }

    private func protectionActionTitle(_ entry: RemoteFileEntry) -> String {
        entry.isProtected == true
            ? NSLocalizedString("Desproteger", comment: "unprotect remote path")
            : NSLocalizedString("Proteger", comment: "protect remote path")
    }

    private func canDownload(_ entry: RemoteFileEntry) -> Bool {
        // Rows rendered as "locked" (a rare state-drift case) shouldn't offer a download.
        if (entry.isProtected ?? false) && !store.isUnlocked { return false }
        return entry.isDirectory || entry.isAudio
    }

    private func startDownload(entry: RemoteFileEntry) {
        guard download == nil else { return }
        download = DownloadState(name: entry.name, isFolder: entry.isDirectory, received: 0, total: nil)
        isCancellingDownload = false
        downloadTask = Task {
            do {
                if entry.isDirectory {
                    try await performFolderDownload(entry: entry)
                } else {
                    try await performFileDownload(entry: entry)
                }
                await MainActor.run {
                    download = nil
                    downloadTask = nil
                    isCancellingDownload = false
                    NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
                }
            } catch is CancellationError {
                await MainActor.run {
                    download = nil
                    downloadTask = nil
                    isCancellingDownload = false
                }
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                await MainActor.run {
                    download = nil
                    downloadTask = nil
                    isCancellingDownload = false
                    downloadError = message
                }
            }
        }
    }

    private func performFileDownload(entry: RemoteFileEntry) async throws {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let target = Self.uniqueDestination(for: docs.appendingPathComponent(entry.name), fm: fm)
        try await client.downloadFile(path: entry.path, to: target) { received, total in
            Task { @MainActor in
                guard download != nil else { return }
                download?.received = received
                download?.total = total
            }
        }
    }

    private func performFolderDownload(entry: RemoteFileEntry) async throws {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let tmpZip = fm.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        let tmpExtract = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        defer {
            try? fm.removeItem(at: tmpZip)
            try? fm.removeItem(at: tmpExtract)
        }

        try await client.downloadFolderZip(path: entry.path, to: tmpZip) { received, total in
            Task { @MainActor in
                guard download != nil else { return }
                download?.received = received
                download?.total = total
            }
        }

        try fm.createDirectory(at: tmpExtract, withIntermediateDirectories: true)
        try fm.unzipItem(at: tmpZip, to: tmpExtract)

        // Server may or may not wrap zip contents in a top-level <folderName>/ — handle both:
        // single top-level directory → move it directly; flat contents → create container.
        let contents = try fm.contentsOfDirectory(
            at: tmpExtract,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        if contents.count == 1,
           (try? contents[0].resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let dest = Self.uniqueDestination(
                for: docs.appendingPathComponent(contents[0].lastPathComponent, isDirectory: true),
                fm: fm
            )
            try fm.moveItem(at: contents[0], to: dest)
        } else {
            let dest = Self.uniqueDestination(
                for: docs.appendingPathComponent(entry.name, isDirectory: true),
                fm: fm
            )
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for item in contents {
                try fm.moveItem(at: item, to: dest.appendingPathComponent(item.lastPathComponent))
            }
        }
    }

    private static func uniqueDestination(for url: URL, fm: FileManager) -> URL {
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var idx = 1
        while true {
            let candidateName = ext.isEmpty ? "\(base) (\(idx))" : "\(base) (\(idx)).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            idx += 1
        }
    }
}

private struct DownloadProgressSheet: View {
    let state: RemoteLibraryView.DownloadState
    let isCancelling: Bool
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(NSLocalizedString("Descargando…", comment: "downloading")).font(.title3).bold()

            Text(state.name)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .foregroundStyle(.secondary)

            if let total = state.total, total > 0 {
                ProgressView(value: Double(state.received), total: Double(total))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)
                    .frame(maxWidth: 320)
                Text("\(byteString(state.received)) / \(byteString(total))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .progressViewStyle(.circular)
                Text(byteString(state.received))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button(role: .destructive, action: onCancel) {
                HStack(spacing: 8) {
                    if isCancelling {
                        ProgressView().progressViewStyle(.circular)
                    }
                    Text(isCancelling
                         ? NSLocalizedString("Cancelando…", comment: "canceling")
                         : NSLocalizedString("Cancelar", comment: "cancel"))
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

    private func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
