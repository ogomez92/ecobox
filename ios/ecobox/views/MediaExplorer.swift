import SwiftUI
import Combine
import AVFoundation

struct MediaExplorer: View {
    private let rootURL: URL

    @State private var viewModel: ViewModel
    @State private var pendingDeletion: FileSystemEntry?
    @State private var showDeleteAlert = false
    @State private var pendingBookConvert: FileSystemEntry?
    /// One-time "book reading is beta" notice, shown the first time any book conversion starts.
    @State private var showBookBetaAlert = false
    /// Set by the language sheet's convert action; the alert is presented once the sheet is gone.
    @State private var bookBetaAlertAfterSheet = false
    @AppStorage("effectsEnabled") private var effectsEnabled = false

    // Transcription UI state
    @State private var pendingTranscriptionURL: URL?
    @State private var showOverwriteAlert = false
    @State private var showLanguagePicker = false
    @State private var languageInfos: [TextTranscriptionService.LanguageInfo] = []
    @State private var transcriptionInProgress = false
    @State private var transcriptionProgress: Double = 0
    @State private var transcriptionText: String = ""
    @State private var transcribeError: String?
    @State private var transcriptionController: TextTranscriptionService.TranscriptionController?
    @State private var userCancelledTranscription = false
    @State private var showSettings = false
    @State private var showWebServer = false
    @State private var showEffects = false
    @State private var showICloudBackup = false
    @State private var showDebugModeAlert = false
    // item-based presentation: passing the flag through the cover item avoids the
    // stale-@State snapshot bug where isPresented-based content saw recordStereo=false.
    private struct RecordingRequest: Identifiable {
        let id = UUID()
        let stereo: Bool
    }
    @State private var recordingRequest: RecordingRequest?

    // Share-sheet export of a single audio file
    @State private var exportRequest: ExportRequest?

    // Debug mode is unlocked by tapping the storage footer 4 times within 1000 ms.
    @State private var debugTapCount = 0
    @State private var debugTapWindowStart: Date?

    // Remote library
    enum RemoteRoute: Hashable { case login, library }
    @State private var remoteRoute: RemoteRoute?
    @State private var showRemoteUnconfiguredAlert = false

    init(
        rootURL: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
        initialURL: URL? = nil
    ) {
        self.rootURL = rootURL
        _viewModel = State(initialValue: ViewModel(rootURL: rootURL, initialURL: initialURL))
    }

    var body: some View {
        Group {
            // The search field and the footer are always on screen; only the middle
            // varies. Swapping the whole screen for "no results" used to take the
            // field (and the keyboard focus) away mid-typing, with no way to clear it.
            VStack(spacing: 0) {
                // Search and Sort Controls
                VStack(spacing: 8) {
                    HStack {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibility(hidden: true)
                        TextField(NSLocalizedString("Buscar archivos...", comment: "search placeholder"), text: $viewModel.searchText)
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .submitLabel(.search)
                            .onChange(of: viewModel.searchText) { _, _ in
                                viewModel.applyFiltersAndSort()
                            }
                        if !viewModel.searchText.isEmpty {
                            Button {
                                viewModel.searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(NSLocalizedString("Limpiar búsqueda", comment: "clear search"))
                        }
                    }
                    .padding(8)
                    .background(Color(.systemGray6))
                    .cornerRadius(10)

                    HStack {
                        Text(NSLocalizedString("Ordenar por:", comment: "sort by"))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Picker("", selection: $viewModel.sortOption) {
                            ForEach(MediaExplorer.SortOption.allCases, id: \.self) { option in
                                Text(option.shortTitle).tag(option)
                            }
                        }
                        .pickerStyle(.segmented)
                        .onChange(of: viewModel.sortOption) { _, _ in
                            viewModel.applyFiltersAndSort()
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)

                if viewModel.items.isEmpty && viewModel.isSearchActive {
                    if viewModel.isSearching {
                        ProgressView(NSLocalizedString("Buscando en subcarpetas…", comment: "recursive search in progress"))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(NSLocalizedString("Sin resultados", comment: "no results"), systemImage: "magnifyingglass", description: Text(NSLocalizedString("No se encontraron archivos que coincidan con tu búsqueda", comment: "no matching files")))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if viewModel.items.isEmpty, let msg = viewModel.errorMessage {
                    ContentUnavailableView(NSLocalizedString("No se puede cargar", comment: "unable to load"), systemImage: "exclamationmark.triangle", description: Text(msg))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(viewModel.items) { entry in
                        row(for: entry)
                    }
                    .listStyle(.plain)
                }

                footer
                    .padding(.horizontal)
                    .padding(.bottom, 6)
            }
        }
        .onAppear { viewModel.load() }
        .onReceive(NotificationCenter.default.publisher(for: .ecoboxLibraryDidChange)) { _ in
            viewModel.load()
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Menu {
                    Button(NSLocalizedString("Servidor Web", comment: "web server")) { showWebServer = true }
                    Button(NSLocalizedString("Efectos de Sonido", comment: "sound effects")) { showEffects = true }
                    Button(NSLocalizedString("Copia de seguridad", comment: "icloud backup menu")) { showICloudBackup = true }
                    Button(NSLocalizedString("Configuración", comment: "settings")) { showSettings = true }
                } label: {
                    Label(NSLocalizedString("Menú", comment: "menu"), systemImage: "line.3.horizontal")
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                NavigationLink {
                    RecentFilesView(rootURL: rootURL)
                } label: {
                    Image(systemName: "clock").accessibilityHidden(true)
                }
                .accessibilityLabel(NSLocalizedString("Recientes", comment: "recents title"))
                .accessibilityHint(NSLocalizedString("Ver archivos abiertos recientemente", comment: "recents hint"))
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                ShareView(
                    destinationDirectory: viewModel.currentURL,
                    onImportCompleted: { viewModel.load() },
                    onFolderCreated: { viewModel.load() }
                )
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsView() }
        }
        .sheet(isPresented: $showEffects) {
            NavigationStack { EffectsSettingsView(onDone: { showEffects = false }) }
        }
        .sheet(isPresented: $showWebServer) {
            WebServerView()
        }
        .sheet(isPresented: $showICloudBackup) {
            NavigationStack { ICloudBackupView() }
        }
        .sheet(item: $pendingBookConvert, onDismiss: {
            if bookBetaAlertAfterSheet {
                bookBetaAlertAfterSheet = false
                showBookBetaAlert = true
            }
        }) { entry in
            BookLanguageSheet(bookName: entry.name) { language in
                if TutorialCenter.consume(.bookBeta) { bookBetaAlertAfterSheet = true }
                BookConversionCoordinator.shared.convert(entry.url, language: language)
            }
        }
        .alert(TutorialTip.bookBeta.title, isPresented: $showBookBetaAlert) {
            Button(TutorialTip.dismissButtonTitle, role: .cancel) {}
        } message: {
            Text(TutorialTip.bookBeta.message)
        }
        .alert(NSLocalizedString("¿Eliminar elemento?", comment: "delete alert title"), isPresented: $showDeleteAlert, presenting: pendingDeletion) { entry in
            Button(NSLocalizedString("Eliminar", comment: "delete"), role: .destructive) {
                Task { await viewModel.delete(entry) }
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) { pendingDeletion = nil }
        } message: { entry in
            Text(String(format: NSLocalizedString("¿Seguro que quieres eliminar %@? Esta aplicación no tiene papelera.", comment: "delete confirmation message"), entry.name))
        }
        // Overwrite transcript confirmation
        .alert(NSLocalizedString("¿Reemplazar transcripción existente?", comment: "replace transcript alert"), isPresented: $showOverwriteAlert) {
            Button(NSLocalizedString("Reemplazar", comment: "replace"), role: .destructive) {
                presentLanguagePicker()
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) {
                pendingTranscriptionURL = nil
            }
        } message: {
            Text(NSLocalizedString("Ya existe un archivo .transcript para este audio. ¿Quieres volver a transcribir y sobrescribirlo?", comment: "replace transcript message"))
        }
        // Language picker sheet
        .sheet(isPresented: $showLanguagePicker) {
            NavigationStack {
                Group {
                    if languageInfos.isEmpty {
                        VStack(spacing: 16) {
                            ProgressView()
                            Text(NSLocalizedString("Cargando…", comment: "loading"))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        List(languageInfos, id: \.self) { info in
                            Button {
                                showLanguagePicker = false
                                if let url = pendingTranscriptionURL {
                                    startTranscription(for: url, languageCode: info.code, onDeviceOnly: info.onDevice)
                                }
                            } label: {
                                HStack {
                                    Text(info.localizedName)
                                    Spacer()
                                    Group {
                                        if info.onDevice {
                                            Text(NSLocalizedString("En el dispositivo", comment: "on device"))
                                        } else {
                                            Text(NSLocalizedString("Requiere red", comment: "requires network"))
                                        }
                                    }
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .navigationTitle(NSLocalizedString("Idioma", comment: "language"))
            }
            .presentationDetents([.medium, .large])
        }
        // Progress sheet
        .sheet(isPresented: $transcriptionInProgress) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(NSLocalizedString("Transcribiendo…", comment: "transcribing")).font(.headline)
                    Spacer()
                    Button(NSLocalizedString("Cancelar", comment: "cancel")) { cancelTranscription() }
                        .buttonStyle(.bordered)
                }
                ProgressView(value: transcriptionProgress)
                ScrollView {
                    Text(transcriptionText).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
                HStack {
                    Spacer()
                    Text(String(format: "%.0f%%", transcriptionProgress * 100)).foregroundStyle(.secondary)
                }
            }
            .padding()
            .presentationDetents([.fraction(0.4), .large])
        }
        // Error alert
        .alert(NSLocalizedString("Error de transcripción", comment: "transcription error"), isPresented: Binding(get: { transcribeError != nil }, set: { if !$0 { transcribeError = nil } })) {
            Button(NSLocalizedString("OK", comment: "ok"), role: .cancel) { transcribeError = nil }
        } message: {
            Text(transcribeError ?? "")
        }
        .alert("Debug Mode Enabled", isPresented: $showDebugModeAlert) {
            Button("OK", role: .cancel) { }
        }
        .fullScreenCover(item: $recordingRequest) { request in
            RecordingView(directory: viewModel.currentURL, stereo: request.stereo) {
                viewModel.load()
            }
        }
        .sheet(item: $exportRequest) { request in
            ActivityView(items: [request.url])
        }
        .alert(
            NSLocalizedString("Servidor remoto no configurado", comment: "remote unconfigured alert title"),
            isPresented: $showRemoteUnconfiguredAlert
        ) {
            Button(NSLocalizedString("Configurar", comment: "configure")) {
                remoteRoute = .login
            }
            Button(NSLocalizedString("Cancelar", comment: "cancel"), role: .cancel) { }
        } message: {
            Text(NSLocalizedString("No has configurado un servidor remoto Ecobox. Configúralo para navegar y reproducir archivos desde otro dispositivo.", comment: "remote unconfigured alert message"))
        }
        .navigationDestination(item: $remoteRoute) { route in
            switch route {
            case .login:
                RemoteLoginView(onConnected: {
                    remoteRoute = .library
                })
            case .library:
                if let cfg = RemoteServerStore.shared.config {
                    RemoteLibraryView(client: RemoteAPIClient(
                        config: cfg,
                        password: RemoteServerStore.shared.resolvedPassword()
                    ))
                } else {
                    // Config was cleared while we were navigating — bounce back.
                    Color.clear.task { remoteRoute = nil }
                }
            }
        }
    }

    private var navigationTitle: String {
        if viewModel.currentURL.path == rootURL.path { return "Ecobox" }
        return viewModel.currentURL.lastPathComponent
    }

    // MARK: - Footer

    /// One row where it fits (iPad), otherwise two, otherwise (large text) a column, so
    /// that no label is broken across lines. The reading order is always the same.
    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                recordButtons
                remoteServerButton
                Spacer(minLength: 0)
                storageLabel
            }
            VStack(spacing: 10) {
                HStack(spacing: 16) {
                    recordButtons
                    Spacer(minLength: 0)
                }
                HStack {
                    remoteServerButton
                    Spacer(minLength: 12)
                    storageLabel
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                recordButtons
                remoteServerButton
                storageLabel
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var recordButtons: some View {
        Button {
            recordingRequest = RecordingRequest(stereo: false)
        } label: {
            Label(NSLocalizedString("Grabar", comment: "record"), systemImage: "record.circle")
        }
        .accessibilityHint(NSLocalizedString("Comienza a grabar audio mono. Toque dos veces con dos dedos (magic tap) para detener.", comment: "record hint"))
        if AudioRecorderService.deviceSupportsStereo {
            Button {
                recordingRequest = RecordingRequest(stereo: true)
            } label: {
                Label(NSLocalizedString("Grabar en estéreo", comment: "stereo record button"), systemImage: "record.circle.fill")
            }
            .accessibilityHint(NSLocalizedString("Comienza a grabar audio estéreo. Toque dos veces con dos dedos (magic tap) para detener.", comment: "stereo record hint"))
        }
    }

    private var remoteServerButton: some View {
        Button {
            if RemoteServerStore.shared.config != nil {
                remoteRoute = .library
            } else if !RemoteServerStore.shared.savedSessions.isEmpty {
                // The user has connected before — skip the explainer
                // alert and go straight to the server list.
                remoteRoute = .login
            } else {
                showRemoteUnconfiguredAlert = true
            }
        } label: {
            Label(NSLocalizedString("Servidor remoto", comment: "remote server footer button"), systemImage: "network")
        }
        .accessibilityHint(NSLocalizedString("Cambiar a la biblioteca de un servidor remoto Ecobox", comment: "switch to remote library hint"))
    }

    private var storageLabel: some View {
        let usedGB = Double(viewModel.usedBytes) / 1_000_000_000.0
        let freeGB = Double(viewModel.freeBytes) / 1_000_000_000.0
        return Text(String(format: NSLocalizedString("🟥 %.1f GB   🟩 %.1f GB", comment: "used and free space footer"), usedGB, freeGB))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel("\(NSLocalizedString("Espacio usado", comment: "used space")): \(String(format: "%.1f", usedGB)) GB, \(NSLocalizedString("Espacio libre", comment: "free space")): \(String(format: "%.1f", freeGB)) GB")
            .contentShape(Rectangle())
            .onTapGesture {
                guard !DebugMode.shared.isEnabled else { return }
                let now = Date()
                // Restart the window if this tap is the first or lands
                // more than 1000 ms after the window opened.
                if let start = debugTapWindowStart, now.timeIntervalSince(start) <= 1.0 {
                    debugTapCount += 1
                } else {
                    debugTapWindowStart = now
                    debugTapCount = 1
                }
                if debugTapCount >= 4 {
                    DebugMode.shared.enable()
                    showDebugModeAlert = true
                    debugTapCount = 0
                    debugTapWindowStart = nil
                }
            }
    }

    @ViewBuilder
    private func row(for entry: FileSystemEntry) -> some View {
        switch entry.kind {
        case .bookFolder: bookFolderRow(entry)
        case .rawBook: rawBookRow(entry)
        default: standardRow(entry)
        }
    }

    // MARK: - Book rows (TTS)

    private func bookFolderRow(_ entry: FileSystemEntry) -> some View {
        HStack {
            Text("📕")
                .frame(width: 22)
                .accessibilityHidden(true)
            NavigationLink {
                BookReaderView(provider: LocalBookReadingService(folderURL: entry.url, metadata: try? SwiftDataMetadataService()))
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.name)
                            .lineLimit(1)
                            .accessibilityHidden(true)
                        if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                            Text(relativePath)
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                        BookFolderRowInfo(url: entry.url)
                    }
                    Spacer()
                    Image(systemName: "book.fill")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(NSLocalizedString("Libro", comment: "book")) \(entry.name)")
            .contextMenu { deleteButton(entry) }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) { deleteSwipe(entry) }
        }
    }

    private func rawBookRow(_ entry: FileSystemEntry) -> some View {
        let converting = BookConversionCoordinator.shared.isConverting(entry.url)
        return HStack {
            Text("📘")
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .lineLimit(1)
                Text(converting
                     ? NSLocalizedString("Convirtiendo…", comment: "converting")
                     : NSLocalizedString("Libro sin convertir", comment: "unconverted book"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if converting { ProgressView() }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.name) \(converting ? NSLocalizedString("Convirtiendo…", comment: "converting") : NSLocalizedString("Libro sin convertir", comment: "unconverted book"))")
        .task {
            if BookConversionCoordinator.shared.autoConvertIfNeeded(url: entry.url),
               TutorialCenter.consume(.bookBeta) {
                showBookBetaAlert = true
            }
        }
        .onTapGesture { if !converting { pendingBookConvert = entry } }
        .accessibilityAction(named: Text(NSLocalizedString("Convertir a libro", comment: "convert to book"))) {
            pendingBookConvert = entry
        }
        .contextMenu {
            Button {
                pendingBookConvert = entry
            } label: {
                Label(NSLocalizedString("Convertir a libro", comment: "convert to book"), systemImage: "book")
            }
            deleteButton(entry)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) { deleteSwipe(entry) }
    }

    @ViewBuilder
    private func deleteButton(_ entry: FileSystemEntry) -> some View {
        Button(role: .destructive) {
            pendingDeletion = entry
            showDeleteAlert = true
        } label: {
            Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
        }
    }

    @ViewBuilder
    private func deleteSwipe(_ entry: FileSystemEntry) -> some View {
        Button(role: .destructive) {
            pendingDeletion = entry
            showDeleteAlert = true
        } label: { Label("Eliminar", systemImage: "trash") }
    }

    private func standardRow(_ entry: FileSystemEntry) -> some View {
        HStack {
            if entry.kind == .radio {
                Text("📻")
                    .frame(width: 22)
                    .accessibilityHidden(true)
            } else if entry.kind == .chaptered {
                Text("📖")
                    .frame(width: 22)
                    .accessibilityHidden(true)
            } else {
                Image(systemName: entry.isDirectory ? "folder" : iconName(for: entry))
                    .foregroundStyle(entry.isDirectory ? .primary : .secondary)
                    .imageScale(.medium)
                    .frame(width: 22)
                    .accessibility(hidden: true)
                    .accessibilityLabel(entry.isDirectory ? NSLocalizedString("Carpeta", comment: "folder") + " " : "")
            }
            if entry.isDirectory {
                let isChaptered = entry.kind == .chaptered
                Group {
                    if isChaptered {
                        NavigationLink(destination: FilePlaybackView(fileURL: entry.url)) {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    DaisyBookTitle(url: entry.url)
                                        .lineLimit(1)
                                        .accessibilityHidden(true)
                                    // Show relative path when folder is from a subfolder during search
                                    if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                                        Text(relativePath)
                                            .font(.caption)
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                    }
                                    ChapteredFolderRowInfo(url: entry.url)
                                }
                                Spacer()
                                Image(systemName: "play.fill")
                                    .foregroundStyle(.secondary)
                                    .accessibility(hidden: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        NavigationLink(destination: MediaExplorer(rootURL: rootURL, initialURL: entry.url)) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .lineLimit(1)
                                // Show relative path when folder is from a subfolder during search
                                if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                                    Text(relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .accessibilityLabel("\(NSLocalizedString("Carpeta", comment: "folder")) \(entry.name)")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        pendingDeletion = entry
                        showDeleteAlert = true
                    } label: {
                        Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
                    }
                    if isChaptered {
                        Button {
                            Task {
                                try? ChapteredFolder.removeChapteredMarker(entry.url)
                                viewModel.load()
                            }
                        } label: {
                            Label(NSLocalizedString("Quitar capítulos", comment: "remove chapters"), systemImage: "book.closed")
                        }
                    } else {
                        Button {
                            Task {
                                try? ChapteredFolder.convertToChaptered(entry.url)
                                viewModel.load()
                            }
                        } label: {
                            Label(NSLocalizedString("Convertir a capítulos", comment: "convert to chapters"), systemImage: "book")
                        }
                    }
                }
                .accessibilityAction(named: isChaptered ? Text(NSLocalizedString("Quitar capítulos", comment: "remove chapters")) : Text(NSLocalizedString("Convertir a capítulos", comment: "convert to chapters"))) {
                    Task {
                        if isChaptered {
                            try? ChapteredFolder.removeChapteredMarker(entry.url)
                        } else {
                            try? ChapteredFolder.convertToChaptered(entry.url)
                        }
                        viewModel.load()
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        pendingDeletion = entry
                        showDeleteAlert = true
                    } label: { Label("Eliminar", systemImage: "trash") }
                }
            } else {
                NavigationLink(destination: FilePlaybackView(fileURL: entry.url)) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            if isRadio(entry.url) {
                                Text(entry.name)
                                    .lineLimit(1)
                                    .accessibilityHidden(true)
                                // Show relative path when file is from a subfolder during search
                                if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                                    Text(relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                RadioRowInfo(fileName: entry.name)
                            } else if isAudio(entry.url) {
                                Text(entry.name)
                                    .lineLimit(1)
                                    .accessibilityHidden(true)
                                // Show relative path when file is from a subfolder during search
                                if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                                    Text(relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                                AudioRowInfo(url: entry.url)
                            } else {
                                Text(entry.name)
                                    .lineLimit(1)
                                // Show relative path when file is from a subfolder during search
                                if viewModel.isSearchActive, let relativePath = relativePathFromCurrent(for: entry.url), !relativePath.isEmpty {
                                    Text(relativePath)
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        Spacer()
                        Image(systemName: "play.fill")
                            .foregroundStyle(.secondary)
                            .accessibility(hidden: true)
                    }
                }
                .accessibilityElement(children: (isAudio(entry.url) || isRadio(entry.url)) ? .combine : .contain)
                .accessibilityAction(named: Text(NSLocalizedString("Transcribir", comment: "transcribe"))) {
                    if isAudio(entry.url) {
                        beginTranscriptionFlow(for: entry.url)
                    }
                }
                .accessibilityAction(named: Text(NSLocalizedString("Exportar", comment: "export"))) {
                    if isAudio(entry.url) {
                        exportRequest = ExportRequest(url: entry.url)
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        pendingDeletion = entry
                        showDeleteAlert = true
                    } label: {
                        Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
                    }
                    if isAudio(entry.url) {
                        Button {
                            beginTranscriptionFlow(for: entry.url)
                        } label: {
                            Label(NSLocalizedString("Transcribir", comment: "transcribe"), systemImage: "text.alignleft")
                        }
                        Button {
                            exportRequest = ExportRequest(url: entry.url)
                        } label: {
                            Label(NSLocalizedString("Exportar", comment: "export"), systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        pendingDeletion = entry
                        showDeleteAlert = true
                    } label: { Label("Eliminar", systemImage: "trash") }
                }
            }
        }
    }

    private func iconName(for entry: FileSystemEntry) -> String {
        let ext = entry.url.pathExtension.lowercased()
        switch ext {
        case _ where isAudio(entry.url): return "waveform"
        case "mp4", "mov", "m4v": return "film"
        case "png", "jpg", "jpeg", "heic", "gif": return "photo"
        case "pdf": return "doc.richtext"
        case "txt", "md", "rtf": return "doc.text"
        default: return "doc"
        }
    }

    private func isAudio(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac": return true
        default: return false
        }
    }

    private func isRadio(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "radio"
    }

    private func relativePathFromCurrent(for url: URL) -> String? {
        let currentPath = viewModel.currentURL.path
        let filePath = url.deletingLastPathComponent().path

        // If file is in current directory, return nil
        if filePath == currentPath {
            return nil
        }

        // If file is in a subdirectory, return the relative path
        if filePath.hasPrefix(currentPath) {
            let relativePath = String(filePath.dropFirst(currentPath.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return relativePath.isEmpty ? nil : relativePath
        }

        return nil
    }

    private func accessibilityLabel(for entry: FileSystemEntry) -> String {
        // No longer used for audio entries; rely on combined children
        return "File: \(entry.name)"
    }

    // MARK: - Transcription helpers

    private func beginTranscriptionFlow(for url: URL) {
        pendingTranscriptionURL = url
        let tURL = transcriptSidecarURL(for: url)
        if FileManager.default.fileExists(atPath: tURL.path) {
            showOverwriteAlert = true
        } else {
            presentLanguagePicker()
        }
    }

    private func presentLanguagePicker() {
        languageInfos = []
        showLanguagePicker = true
        Task.detached {
            let infos = await TextTranscriptionService.loadLanguageInfos()
            await MainActor.run {
                if infos.isEmpty {
                    self.transcribeError = NSLocalizedString("No hay idiomas disponibles para transcripción.", comment: "no languages")
                    self.showLanguagePicker = false
                } else {
                    self.languageInfos = infos
                }
            }
        }
    }

    private func startTranscription(for url: URL, languageCode: String, onDeviceOnly: Bool) {
        transcriptionInProgress = true
        transcriptionProgress = 0
        transcriptionText = ""
        transcribeError = nil
        userCancelledTranscription = false

        Task.detached {
            do {
                let service = try await TextTranscriptionService(languageCode: languageCode, onDeviceOnly: onDeviceOnly)
                // Incremental append + throttled full refresh using an actor for thread safety
                let throttle = TranscriptionThrottle()
                let controller = try await service.startStreaming(fileAt: url) { update in
                    Task {
                        await throttle.process(newText: update.text, progress: update.progress) { replace, suffix, full, prog in
                            if replace {
                                self.transcriptionText = full
                            } else if let s = suffix {
                                self.transcriptionText.append(s)
                            }
                            self.transcriptionProgress = prog
                        }
                    }
                }
                await MainActor.run { self.transcriptionController = controller }
                let segments = try await controller.finished.value
                let finalText = segments.map { $0.text }.joined(separator: " ")
                let tURL = transcriptSidecarURL(for: url)
                try finalText.write(to: tURL, atomically: true, encoding: .utf8)
            } catch {
                await MainActor.run {
                    if self.userCancelledTranscription == false {
                        self.transcribeError = error.localizedDescription
                    }
                }
            }
            await MainActor.run {
                self.transcriptionInProgress = false
                self.transcriptionController = nil
                self.userCancelledTranscription = false
            }
        }
    }

    private func displayName(forLanguageCode code: String) -> String {
        let locale = Locale(identifier: code)
        return locale.localizedString(forIdentifier: code) ?? code
    }

    private func cancelTranscription() {
        userCancelledTranscription = true
        // Cancel the underlying speech task
        transcriptionController?.cancel()
        transcriptionController = nil
        // Remove any partially created transcript file (defensive; we only write on success)
        if let url = pendingTranscriptionURL {
            let tURL = transcriptSidecarURL(for: url)
            if FileManager.default.fileExists(atPath: tURL.path) {
                try? FileManager.default.removeItem(at: tURL)
            }
        }
        // Clear in-memory text and progress
        transcriptionText = ""
        transcriptionProgress = 0
        transcriptionInProgress = false
    }
}

// Actor to throttle and coalesce UI updates for live transcription text
private actor TranscriptionThrottle {
    private var lastSentText: String = ""
    private var lastUiEmit: Date = .distantPast
    private let throttleInterval: TimeInterval = 0.3

    /// Calls `update` on MainActor with either an appended suffix or a full replacement, throttled.
    func process(newText: String, progress: Double, update: @escaping @MainActor (_ replace: Bool, _ suffix: String?, _ full: String, _ progress: Double) -> Void) async {
        // Prefer append-only path
        if newText.hasPrefix(lastSentText) {
            let suffix = String(newText.dropFirst(lastSentText.count))
            if !suffix.isEmpty {
                await update(false, suffix, newText, progress)
                lastSentText = newText
                lastUiEmit = Date()
                return
            }
        }
        // Fallback to throttled full replace
        let now = Date()
        if now.timeIntervalSince(lastUiEmit) >= throttleInterval {
            await update(true, nil, newText, progress)
            lastSentText = newText
            lastUiEmit = now
        }
    }
}

private struct AudioRowInfo: View {
    let url: URL
    @State private var meta: MediaMetadata?
    private let metadataService = try? SwiftDataMetadataService()
    private let audioService: AudioService = AVAudioService()

    var body: some View {
        Group {
            if let meta {
                let dur = meta.duration ?? 0
                let cur = meta.lastPlayedPosition
                let percentage = dur > 0 ? Int((cur / dur * 100).rounded()) : 0
                let visualText = cur == 0
                    ? NSLocalizedString("no reproducido", comment: "not played")
                    : String(format: NSLocalizedString("%d%% de %@", comment: "percentage of duration"), percentage, formatHMSCompact(dur))
                let accessibilityText = cur == 0
                    ? NSLocalizedString("no reproducido", comment: "not played")
                    : String(format: NSLocalizedString("%d%% de %@", comment: "percentage of duration"), percentage, formatHMS(dur))
                Text(visualText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(url.lastPathComponent) \(accessibilityText)")
            } else {
                Text("—")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("\(url.lastPathComponent)")
            }
        }
        .task {
            do {
                if let service = metadataService, let loaded = try await service.getMetadata(for: url) {
                    meta = loaded
                } else {
                    // No metadata available yet; compute duration and show immediately
                    let duration = try await audioService.getDuration(for: url)
                   let baseline = MediaMetadata(fileURL: url, lastPlayedPosition: 0, duration: duration, isFavorite: false, updatedAt: .now)
                    meta = baseline
                    // Persist if possible (best-effort)
                    try? await metadataService?.upsertMetadata(baseline)
                }
            } catch {
                // ignore silently in UI
            }
        }
    }
}

private struct BookFolderRowInfo: View {
    let url: URL
    @State private var label: String = "—"
    private let metadataService = try? SwiftDataMetadataService()

    var body: some View {
        Text(label)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .task {
                let marker = BookFolder.readMarker(url)
                let total = marker?.totalChunks ?? 0
                let verified = marker?.verified ?? true
                var pct = 0
                if total > 0, let pos = ((try? await metadataService?.getBookPosition(for: url)) ?? nil) {
                    pct = Int((Double(pos.currentChunkIndex + 1) / Double(total) * 100).rounded())
                }
                var text = NSLocalizedString("Libro", comment: "book")
                if total > 0 && pct > 0 {
                    text = String(format: NSLocalizedString("%@ · %d%%", comment: "book progress"), text, pct)
                }
                if !verified { text += " ⚠️" }
                label = text
            }
    }
}

private struct RadioRowInfo: View {
    let fileName: String
    var body: some View {
        let label = String(format: "%@ %@", fileName, NSLocalizedString("Radio por Internet", comment: "internet radio label"))
        Text(NSLocalizedString("Radio por Internet", comment: "internet radio label"))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .accessibilityLabel(Text(label))
    }
}

private struct DaisyBookTitle: View {
    let url: URL
    @State private var title: String?

    var body: some View {
        Text(title ?? url.lastPathComponent)
            .task {
                if ChapteredFolder.isDaisyBook(url) {
                    title = ChapteredFolder.extractDaisyBookTitle(from: url)
                }
            }
    }
}

private struct ChapteredFolderRowInfo: View {
    let url: URL
    @State private var totalDuration: TimeInterval?
    @State private var currentPosition: TimeInterval = 0
    @State private var displayTitle: String?
    private let metadataService = try? SwiftDataMetadataService()

    var body: some View {
        Group {
            if let totalDur = totalDuration {
                let percentage = totalDur > 0 ? Int((currentPosition / totalDur * 100).rounded()) : 0
                let visualText = currentPosition == 0
                    ? NSLocalizedString("no reproducido", comment: "not played")
                    : String(format: NSLocalizedString("%d%% de %@", comment: "percentage of duration"), percentage, formatHMSCompact(totalDur))
                let accessibilityText = currentPosition == 0
                    ? NSLocalizedString("no reproducido", comment: "not played")
                    : String(format: NSLocalizedString("%d%% de %@", comment: "percentage of duration"), percentage, formatHMS(totalDur))
                let title = displayTitle ?? url.lastPathComponent
                Text(visualText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(title) \(NSLocalizedString("Libro por capítulos", comment: "chaptered book")) \(accessibilityText)")
            } else {
                let title = displayTitle ?? url.lastPathComponent
                Text("—")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("\(title) \(NSLocalizedString("Libro por capítulos", comment: "chaptered book"))")
            }
        }
        .task {
            // Load DAISY title if available
            if ChapteredFolder.isDaisyBook(url) {
                displayTitle = ChapteredFolder.extractDaisyBookTitle(from: url)
            }

            do {
                // Try to get saved chaptered metadata
                if let service = metadataService, let saved = try await service.getChapteredMetadata(for: url) {
                    totalDuration = saved.totalDuration
                    // Calculate elapsed time from current file + position
                    let files = try ChapteredFolder.getAudioFiles(in: url)
                    let currentFileURL = URL(fileURLWithPath: saved.currentFilePath)

                    var elapsed: TimeInterval = saved.currentFilePosition
                    if let currentIndex = files.firstIndex(of: currentFileURL) {
                        // Add durations of all previous files
                        for i in 0..<currentIndex {
                            let asset = AVURLAsset(url: files[i])
                            let duration = try await asset.load(.duration)
                            elapsed += CMTimeGetSeconds(duration)
                        }
                    }
                    currentPosition = elapsed
                } else {
                    // Calculate total duration
                    let duration = try await ChapteredFolder.calculateTotalDuration(for: url)
                    totalDuration = duration
                    currentPosition = 0
                }
            } catch {
                // Silently ignore errors
            }
        }
    }
}

// File-scope helper to compute the transcript sidecar URL without touching View state.
nonisolated fileprivate func transcriptSidecarURL(for audioURL: URL) -> URL {
    audioURL.deletingPathExtension().appendingPathExtension("transcript")
}
