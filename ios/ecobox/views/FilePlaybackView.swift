import SwiftUI
import Combine
import AVFoundation
import NaturalLanguage

struct FilePlaybackView: View {
    let fileURL: URL
    let mediaKind: MediaKind
    private let remoteAPIClient: RemoteAPIClient?
    private var isRemote: Bool { mediaKind == .audiobookRemote }

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var hSizeClass
    @State private var player: MediaPlayerProtocol?
    @State private var isPlaying = false
    @State private var setupError: String?
    @State private var meta: MediaMetadata?
    @State private var seekInterval: TimeInterval = 30
    @State private var showBookmarks = false
    @State private var transientMessage: String?
    @State private var bookmarkEffectToggle = false
    @State private var currentPosition: TimeInterval = 0
    @State private var totalDuration: TimeInterval = 0
    @State private var tick = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
    @State private var showRemainingTime = true
    @State private var forceStartFromBeginning = false
    @State private var currentURL: URL
    @State private var showEffectsConfig = false
    // Chaptered folder state
    @State private var isChapteredFolder = false
    @State private var chapteredFolderURL: URL?
    @State private var chapteredFiles: [URL] = []
    @State private var chapteredFileDurations: [URL: TimeInterval] = [:]
    @State private var chapteredTotalDuration: TimeInterval = 0
    @State private var chapteredFileTitles: [String: String] = [:] // Path -> Title mapping
    @State private var chapteredBookTitle: String? // Book title from DAISY metadata
    @State private var chapteredBookmarks: [(filePath: String, time: TimeInterval)] = []
    /// Chapters of a remote book, kept as the server sent them so the current file's
    /// own chapters can be shown without asking again per file.
    @State private var remoteBookChapters: [RemoteChapter] = []
    // Go to time UI
    @State private var showGotoTime = false
    @State private var gotoHours: String = ""
    @State private var gotoMinutes: String = ""
    @State private var gotoSeconds: String = ""
    @FocusState private var gotoFocusedField: GotoField?
    // Chapters
    @State private var chapters: [Chapter] = []
    @State private var showChapters = false
    // Playback fallback control: force engine for current file if standard fails to start
    @State private var forceEngineForCurrentFile = false
    // Transcript
    @State private var transcriptText: String?
    @State private var hasTranscriptSidecar = false
    @AppStorage("showTranscriptIfAvailable") private var showTranscriptIfAvailable = true
    @State private var transcriptSentenceRanges: [Range<String.Index>] = []
    @State private var transcriptTotalChars: Int = 0
    @State private var lastAnnouncedTranscript: String = ""
    @AppStorage("announceTranscriptSpeech") private var announceTranscriptSpeech = false
    @AppStorage("playbackSpeed") private var storedPlaybackSpeed: Double = 1.0
    @AppStorage("playbackVolume") private var storedPlaybackVolume: Double = 1.0
    @State private var playbackSpeed: Float = 1.0
    @State private var playbackVolume: Float = 1.0
    private let metadataService: MetadataServiceProvider?
    private let playerFactory = MediaPlayerFactory()
    @AppStorage("effectsEnabled") private var effectsEnabled = false
    @AppStorage("createBookmarkOnPause") private var createBookmarkOnPause = false
    /// Seconds to rewind when playback is paused, so resuming replays a little context. 0 = off.
    @AppStorage("seekBackOnPause") private var seekBackOnPause: Double = 0
    private let folderQueue = FolderPlaybackQueue()
    private var isRadioStream: Bool { currentURL.pathExtension.lowercased() == "radio" }
    // Radio Basic Auth prompt state
    @State private var showRadioAuthOverlay = false
    @State private var radioAuthUsername: String = ""
    @State private var radioAuthPassword: String = ""
    @State private var radioAuthStatus: String?
    @State private var radioAuthBusy = false
    @State private var pendingRadioURLNeedingAuth: URL?

    // Sleep timer
    @ObservedObject private var sleepTimer = SleepTimerService.shared

    // Simple chapter model
    private struct Chapter: Identifiable, Hashable {
        let id = UUID()
        let start: TimeInterval
        let title: String?
    }

    private enum GotoField: Hashable {
        case hours, minutes, seconds
    }

    // Computed display title for header
    private var displayTitle: String {
        if isChapteredFolder {
            // For chaptered folders, show "Book Title - Chapter Name"
            let bookTitle = chapteredBookTitle ?? chapteredFolderURL?.lastPathComponent ?? ""
            let chapterName = chapteredFileTitles[chapteredStoredPath(for: currentURL)] ?? currentURL.lastPathComponent

            // If chapter name equals book title (common in single-chapter books), just show the title
            if chapterName == bookTitle {
                return bookTitle
            }

            return "\(bookTitle) - \(chapterName)"
        } else if !chapters.isEmpty, let currentChapter = getCurrentChapter() {
            // For regular files with embedded chapters, show "File Name - Chapter Title"
            let fileName = currentURL.deletingPathExtension().lastPathComponent
            if let chapterTitle = currentChapter.title, !chapterTitle.isEmpty {
                return "\(fileName) - \(chapterTitle)"
            }
            return fileName
        } else {
            // Regular file without chapters
            return currentURL.lastPathComponent
        }
    }

    // Get current chapter based on playback position
    private func getCurrentChapter() -> Chapter? {
        guard !chapters.isEmpty else { return nil }

        // Find the chapter that corresponds to current position
        var currentChapter: Chapter?
        for chapter in chapters.sorted(by: { $0.start < $1.start }) {
            if currentPosition >= chapter.start {
                currentChapter = chapter
            } else {
                break
            }
        }
        return currentChapter
    }

    private var artworkSide: CGFloat { hSizeClass == .compact ? 240 : 400 }

    /// - Parameter isChapteredBook: for remote books only — the library already knows
    ///   from the folder listing, and `ChapteredFolder` can't tell over HTTP.
    init(fileURL: URL,
         metadataService: MetadataServiceProvider? = (try? SwiftDataMetadataService()),
         mediaKind: MediaKind = .audiobookLocal,
         remoteAPIClient: RemoteAPIClient? = nil,
         isChapteredBook: Bool = false) {
        self.fileURL = fileURL
        self.metadataService = metadataService
        self.mediaKind = mediaKind
        self.remoteAPIClient = remoteAPIClient
        _currentURL = State(initialValue: fileURL)
        // Local books are detected here; ChapteredFolder calls FileManager, so a
        // remote book has to be told what it is by whoever opened it.
        let isBook = mediaKind == .audiobookLocal ? ChapteredFolder.isChaptered(fileURL) : isChapteredBook
        if isBook {
            _isChapteredFolder = State(initialValue: true)
            _chapteredFolderURL = State(initialValue: fileURL)
            // We'll determine the actual file to play in onAppear
        }
    }
    
    var body: some View {
        VStack(spacing: 16) {
            if let setupError {
                ContentUnavailableView(
                    "No se puede abrir este archivo",
                    systemImage: "exclamationmark.triangle",
                    description: Text(setupError)
                )
            } else {
                Spacer(minLength: 0)

                VStack(spacing: 16) {
                    // Takes the height the controls leave free, up to a limit.
                    RoundedRectangle(cornerRadius: 28)
                        .fill(.tint.opacity(0.12))
                        .aspectRatio(1, contentMode: .fit)
                        .overlay {
                            Image(systemName: "waveform")
                                .resizable()
                                .scaledToFit()
                                .scaleEffect(0.6)
                                .foregroundStyle(.tint)
                        }
                        .frame(maxWidth: artworkSide, maxHeight: artworkSide)
                        .accessibilityHidden(true)
                    Text(displayTitle)
                        .font(.headline)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        // On a small screen the artwork gives way, not the title.
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                
                // Seek interval slider + bookmarks button
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text(NSLocalizedString("Intervalo de salto", comment: "seek interval label"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .layoutPriority(1)
                            .accessibilityHidden(true)
                        Slider(
                            value: Binding(
                                get: { Double(seekOptionIndex) },
                                set: { newVal in
                                    let idx = Int(newVal.rounded())
                                    let opts = seekOptions
                                    guard idx >= 0, idx < opts.count else { return }
                                    seekInterval = opts[idx].seconds
                                    Haptics.shared.selectionChanged()
                                    AccessibilityNotification.Announcement(opts[idx].label).post()
                                }
                            ),
                            in: 0...Double(seekOptions.count - 1),
                            step: 1
                        )
                        .frame(minWidth: 80, maxWidth: 120)
                        .accessibilityLabel(Text(NSLocalizedString("Intervalo de salto", comment: "seek interval slider")))
                        .accessibilityValue(Text(seekOptions[seekOptionIndex].label))
                        .accessibilityHint(Text(NSLocalizedString("Ajustar el intervalo de salto", comment: "seek interval hint")))
                        Text(seekOptions[seekOptionIndex].label)
                            .font(.caption)
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                            .foregroundStyle(.primary)
                            .accessibilityHidden(true)
                    }
                    .disabled(isRadioStream)
                    
                    Button {
                        showBookmarks = true
                    } label: {
                        Image(systemName: "bookmark")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text("Abrir marcadores"))
                    .controlSize(.large)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(isRadioStream)

                    Button {
                        // Reset inputs (assume 0 later during parsing, not visually)
                        gotoHours = ""; gotoMinutes = ""; gotoSeconds = ""
                        showGotoTime = true
                        gotoFocusedField = .hours
                    } label: {
                        Image(systemName: "clock")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text(NSLocalizedString("Ir a tiempo", comment: "go to time button")))
                    .controlSize(.large)
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(isRadioStream)
                }
                
                // Sleep Timer Button
                SleepTimerButton(sleepTimer: sleepTimer, isPlaying: isPlaying)

                // Bottom controls: back, play, forward, etc (larger hit areas)
                HStack(alignment: .center, spacing: 40) {
                    Button {
                        Haptics.shared.twist()
                        seek(by: -seekInterval)
                    } label: {
                        Image(systemName: "backward.fill")
                            .font(.system(size: 28))
                    }
                    .accessibilityLabel("\(seekBackLabel)")
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(minWidth: 64, minHeight: 64)
                    .disabled(isRadioStream)

                    Button {
                        // Trigger haptics matching the next state
                        if isPlaying {
                            Haptics.shared.pauseSoftPulse()
                        } else {
                            Haptics.shared.playPulse()
                        }
                        togglePlayback()
                    } label: {
                        Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 56))
                    }
                    .accessibilityLabel(NSLocalizedString(isPlaying ? "Pausar" : "Reproducir", comment: "play/pause label"))
                    .frame(minWidth: 72, minHeight: 72)

                    Button {
                        Haptics.shared.twist()
                        seek(by: seekInterval)
                    } label: {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 28))
                    }
                    .accessibilityLabel("\(seekForwardLabel)")
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(minWidth: 64, minHeight: 64)
                    .disabled(isRadioStream)
                }
                .controlSize(.large)
                timeInfoBar
                volumeBar
                transcriptPanel
                if let msg = transientMessage {
                    Text(msg)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 700)
        .padding()
        .frame(maxWidth: .infinity)
        .navigationTitle(displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    addBookmark()
                } label: {
                    Image(systemName: "bookmark.fill")
                        .symbolEffect(.bounce, value: bookmarkEffectToggle)
                }
                .accessibilityLabel(Text("Añadir marcador"))
                .controlSize(.large)
                .frame(minWidth: 44, minHeight: 44)
                .disabled(isRadioStream)
            }
        }

        .tutorialTip(.playback, when: !isRadioStream)
        .accessibilityScrollAction { direction in
            switch direction {
            case .top, .bottom:
                // Cycle seek interval options on up/down
                let options = seekOptions
                guard !options.isEmpty else { return }
                let currentSeconds = seekInterval
                let currentIndex = options.firstIndex(where: { abs($0.seconds - currentSeconds) < 0.001 }) ?? 0
                let nextIndex: Int
                if direction == .top {
                    nextIndex = (currentIndex - 1 + options.count) % options.count
                } else {
                    nextIndex = (currentIndex + 1) % options.count
                }
                let next = options[nextIndex]
                seekInterval = next.seconds
                AccessibilityNotification.Announcement(next.label).post()
            case .leading, .trailing:
                // Preserve existing left/right behavior: seek by interval
                Haptics.shared.twist()
                if !isRadioStream {
                    let delta = (direction == .leading) ? -seekInterval : seekInterval
                    seek(by: delta)
                }
            @unknown default:
                break
            }
        }
    

        .onAppear {
            recordRecentAccess()
            // Configure sleep timer callback
            sleepTimer.onTimerFired = {
                self.player?.pause()
                if let p = self.player { self.applySeekBackOnPause(p) }
                self.isPlaying = false
                Task { @MainActor in
                    NowPlayingManager.shared.update(elapsed: self.player?.currentTime ?? 0, rate: 0)
                }
            }

            // Handle chaptered folder initialization
            if isChapteredFolder, let folderURL = chapteredFolderURL {
                Task {
                    await initializeChapteredFolder(folderURL)
                }
            } else {
                // Preload saved position before constructing the player so playback resumes
                // at the right offset without first auto-playing from 0. Async to avoid
                // blocking the main thread on the metadata service.
                Task { @MainActor in
                    if !isRemote {
                        self.initialResumePosition = await loadSavedPosition()
                    }
                    setupPlayer()
                    playWithFallback()
                    refreshChapters()
                    if showTranscriptIfAvailable, !isRemote { refreshTranscript() }
                }
            }
        }
        .onDisappear {
            // Persist position and pause when leaving the screen
            if let player {
                player.pause()
                // onPause callback will save position automatically
                Task { @MainActor in NowPlayingManager.shared.update(elapsed: player.currentTime, rate: 0) }
            }
            self.player = nil
            Task { @MainActor in NowPlayingManager.shared.clear() }
        }
        // Save current position when app moves to background/inactive (modern lifecycle via scenePhase)
        .onChange(of: scenePhase) { _, phase in
            guard let player else { return }
            switch phase {
            case .background, .inactive:
                Task { await savePosition(from: player) }
            default:
                break
            }
        }
        .onReceive(tick) { _ in
            guard let p = player else { return }
            // Update UI state and Now Playing every tick
            currentPosition = p.currentTime
            if p.duration > 0 {
                totalDuration = p.duration
            } else if totalDuration <= 0, let known = meta?.duration, known > 0 {
                totalDuration = known
            }
            NowPlayingManager.shared.update(elapsed: p.currentTime, rate: p.isPlaying ? 1 : 0)
        }
        .onChange(of: effectsEnabled) { _, _ in
            rebuildPlayerPreservingState()
        }
        .fullScreenCover(isPresented: $showChapters) {
            NavigationView {
                if isChapteredFolder {
                    // Show list of files in chaptered folder
                    List(chapteredFiles, id: \.self) { fileURL in
                        Button {
                            Haptics.shared.selectionChanged()
                            if let folderURL = chapteredFolderURL {
                                switchToChapteredFile(fileURL, in: folderURL)
                            }
                            showChapters = false
                        } label: {
                            let displayTitle = chapteredFileTitles[chapteredStoredPath(for: fileURL)] ?? fileURL.lastPathComponent
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(displayTitle)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .foregroundStyle(fileURL == currentURL ? .blue : .primary)
                                Spacer(minLength: 12)
                                if fileURL == currentURL {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.blue)
                                        .font(.caption)
                                }
                            }
                        }
                        .accessibilityLabel(Text(chapteredFileTitles[chapteredStoredPath(for: fileURL)] ?? fileURL.lastPathComponent))
                        .accessibilityHint(Text(NSLocalizedString("Saltar a este capítulo", comment: "jump to chapter hint")))
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle(NSLocalizedString("Capítulos", comment: "chapters title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(NSLocalizedString("Hecho", comment: "done")) { showChapters = false }
                        }
                    }
                } else {
                    // Show regular chapters
                    List(chapters) { ch in
                        Button {
                            Haptics.shared.selectionChanged()
                            seek(to: ch.start)
                            showChapters = false
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                let title = ch.title?.isEmpty == false ? ch.title! : NSLocalizedString("Capítulo", comment: "chapter generic title")
                                Text(title)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .foregroundStyle(Color.primary)
                                Spacer(minLength: 12)
                                Text(formatHMSVisual(ch.start))
                                    .font(.body.monospacedDigit())
                                    .foregroundStyle(Color.secondary)
                            }
                        }
                        .accessibilityLabel(Text({
                            let title = ch.title?.isEmpty == false ? ch.title! : NSLocalizedString("Capítulo", comment: "chapter generic title")
                            return "\(title) \(formatHMS(ch.start))"
                        }()))
                        .accessibilityHint(Text(NSLocalizedString("Saltar a este capítulo", comment: "jump to chapter hint")))
                    }
                    .listStyle(.insetGrouped)
                    .navigationTitle(NSLocalizedString("Capítulos", comment: "chapters title"))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(NSLocalizedString("Hecho", comment: "done")) { showChapters = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showBookmarks) {
            NavigationView {
                if isChapteredFolder {
                    // Chaptered book bookmarks with chapter titles
                    List(chapteredBookmarksDisplay) { bookmark in
                        Button {
                            Haptics.shared.selectionChanged()
                            seekToChapteredBookmark(bookmark)
                            showBookmarks = false
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Image(systemName: "bookmark")
                                    Text(formatHMS(bookmark.time))
                                        .font(.body.monospacedDigit())
                                }
                                Text(bookmark.chapterTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                removeChapteredBookmark(bookmark)
                            } label: {
                                Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
                            }
                            .accessibilityLabel(Text(NSLocalizedString("Eliminar marcador", comment: "delete bookmark")))
                        }
                    }
                    .navigationTitle(NSLocalizedString("Marcadores", comment: "bookmarks"))
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(NSLocalizedString("Borrar todos", comment: "clear all bookmarks")) {
                                clearAllBookmarks()
                            }
                            .disabled(chapteredBookmarks.isEmpty)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(NSLocalizedString("Hecho", comment: "done")) { showBookmarks = false }
                        }
                    }
                } else {
                    // Normal file bookmarks
                    List(bookmarksSorted, id: \.self) { mark in
                        Button {
                            Haptics.shared.selectionChanged()
                            seek(to: mark)
                            showBookmarks = false
                        } label: {
                            HStack {
                                Image(systemName: "bookmark")
                                Text(formatHMS(mark))
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                removeBookmark(mark)
                            } label: {
                                Label(NSLocalizedString("Eliminar", comment: "delete"), systemImage: "trash")
                            }
                            .accessibilityLabel(Text(NSLocalizedString("Eliminar marcador", comment: "delete bookmark")))
                        }
                    }
                    .navigationTitle(NSLocalizedString("Marcadores", comment: "bookmarks"))
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button(NSLocalizedString("Borrar todos", comment: "clear all bookmarks")) {
                                clearAllBookmarks()
                            }
                            .disabled((meta?.bookmarks.isEmpty) ?? true)
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(NSLocalizedString("Hecho", comment: "done")) { showBookmarks = false }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showEffectsConfig) {
            NavigationView { EffectsSettingsView { showEffectsConfig = false } }
        }

        // Go-to-time sheet with HH:MM:SS fields
        .sheet(isPresented: $showGotoTime) {
            NavigationView {
                VStack(spacing: 20) {
                    Text(NSLocalizedString("Ir a tiempo", comment: "go to time title"))
                        .font(.headline)
                        .padding(.top, 16)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Hours
                        TextField(NSLocalizedString("Horas", comment: "hours"), text: Binding(
                            get: { gotoHours },
                            set: { newVal in
                                handleGotoInput(for: .hours, value: newVal)
                            }
                        ))
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 110)
                        .multilineTextAlignment(.center)
                        .focused($gotoFocusedField, equals: .hours)
                        .accessibilityLabel(Text(NSLocalizedString("Horas", comment: "hours")))

                        Text(":").accessibilityHidden(true)

                        // Minutes
                        TextField(NSLocalizedString("Minutos", comment: "minutes"), text: Binding(
                            get: { gotoMinutes },
                            set: { newVal in
                                handleGotoInput(for: .minutes, value: newVal)
                            }
                        ))
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 110)
                        .multilineTextAlignment(.center)
                        .focused($gotoFocusedField, equals: .minutes)
                        .accessibilityLabel(Text(NSLocalizedString("Minutos", comment: "minutes")))

                        Text(":").accessibilityHidden(true)

                        // Seconds
                        TextField(NSLocalizedString("Segundos", comment: "seconds"), text: Binding(
                            get: { gotoSeconds },
                            set: { newVal in
                                handleGotoInput(for: .seconds, value: newVal)
                            }
                        ))
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 110)
                        .multilineTextAlignment(.center)
                        .focused($gotoFocusedField, equals: .seconds)
                        .accessibilityLabel(Text(NSLocalizedString("Segundos", comment: "seconds")))
                    }
                    .padding(.horizontal)

                    Text(NSLocalizedString("Pon cualquier tiempo (hora 1, minuto 25, segundo 30). Omitir hora, minuto o segundo se considera 0.", comment: "go to time help text"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)

                    Spacer()
                }
                .onAppear {
                    gotoFocusedField = .hours
                    // Ensure focus after sheet presentation animation
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        gotoFocusedField = .hours
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(NSLocalizedString("Cancelar", comment: "cancel")) { showGotoTime = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(NSLocalizedString("Ir", comment: "go")) {
                            commitGotoTime()
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onChange(of: showGotoTime) { _, presented in
            if presented {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    gotoFocusedField = .hours
                }
            } else {
                gotoFocusedField = nil
            }
        }
        // Full-screen Basic Auth prompt for radio streams
        .fullScreenCover(isPresented: $showRadioAuthOverlay) {
            NavigationView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(NSLocalizedString("Autenticación requerida", comment: "auth required title"))
                        .font(.headline)
                    if let pending = pendingRadioURLNeedingAuth {
                        Text(String(format: NSLocalizedString("La emisora en %@ requiere usuario y contraseña.", comment: "auth required message"), pending.host ?? pending.absoluteString))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    TextField(NSLocalizedString("Usuario", comment: "username field"), text: $radioAuthUsername)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .accessibilityLabel(Text(NSLocalizedString("Usuario", comment: "username a11y")))
                    SecureField(NSLocalizedString("Contraseña", comment: "password field"), text: $radioAuthPassword)
                        .textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.none)
                        .disableAutocorrection(true)
                        .accessibilityLabel(Text(NSLocalizedString("Contraseña", comment: "password a11y")))
                    if let msg = radioAuthStatus {
                        Text(msg)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .transition(.opacity)
                    }
                    Spacer()
                }
                .padding()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(NSLocalizedString("Cancelar", comment: "cancel")) { showRadioAuthOverlay = false }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            guard !radioAuthBusy else { return }
                            radioAuthBusy = true
                            radioAuthStatus = nil
                            Task {
                                await trySaveCredentialsAndReload()
                                await MainActor.run { radioAuthBusy = false }
                            }
                        } label: {
                            if radioAuthBusy {
                                ProgressView()
                            } else {
                                Text(NSLocalizedString("Conectar", comment: "connect"))
                            }
                        }
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
    }
    
    private func setupPlayer() {
        // Attempt to initialize the player. If the file is unsupported, show error.
        var targetURL = currentURL
        if isRadioStream {
            if let data = try? Data(contentsOf: currentURL), let text = String(data: data, encoding: .utf8) {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let remote = URL(string: trimmed) else {
                    setupError = NSLocalizedString("Contenido no compatible o no disponible.", comment: "unsupported media")
                    return
                }
                targetURL = remote
                // If no credentials are present, preflight for HTTP Basic auth and prompt if needed.
                if (URLComponents(url: remote, resolvingAgainstBaseURL: false)?.user?.isEmpty ?? true) {
                    Task { @MainActor in
                        self.radioAuthStatus = nil
                        self.radioAuthUsername = ""
                        self.radioAuthPassword = ""
                        self.pendingRadioURLNeedingAuth = remote
                        let needsAuth = await self.checkBasicAuthRequired(for: remote)
                        if needsAuth {
                            self.showRadioAuthOverlay = true
                        }
                    }
                }
            } else {
                setupError = NSLocalizedString("Contenido no compatible o no disponible.", comment: "unsupported media")
                return
            }
        }
        let media = MediaItem(
            filePath: targetURL,
            volume: Float(storedPlaybackVolume),
            speed: Float(storedPlaybackSpeed),
            currentPosition: initialResumePosition
        )
        let mode: MediaPlayerMode = decidePlayerMode()
        var instance: MediaPlayerProtocol
        if isRemote {
            // Always AVPlayer for remote — AVAudioPlayer cannot stream HTTP, and the
            // engine path requires a local file for SFX-style processing.
            instance = playerFactory.makeRemote(media: media)
        } else if isRadioStream {
            instance = AVPlayerMediaPlayer(media: media, kind: .radio)
        } else {
            instance = playerFactory.make(media: media, mode: mode)
        }
        // Only consider duration-based fallback for AVAudioPlayer-backed implementation.
        if !isRadioStream, !isRemote,
           mode == .standard,
           instance.duration <= 0,
           instance.isAVPlayerBacked == false {
            let fallback = playerFactory.make(media: media, mode: .effects)
            if fallback.duration > 0 { instance = fallback }
        }
        self.player = instance
        if forceStartFromBeginning {
            instance.seek(to: 0)
        }
        // Apply stored playback speed adjusted for current player capabilities
        if isRadioStream {
            playbackSpeed = 1.0
            storedPlaybackSpeed = 1.0
            instance.setSpeed(1.0)
        } else {
            let allowed = allowedSpeeds(forEngine: instance is EngineMediaPlayer)
            let desired = Float(storedPlaybackSpeed)
            let effective = closestSpeed(to: desired, in: allowed)
            playbackSpeed = effective
            if abs(Double(desired) - Double(effective)) > 0.0001 {
                storedPlaybackSpeed = Double(effective)
            }
            instance.setSpeed(effective)
        }
        // Apply stored volume
        playbackVolume = Float(storedPlaybackVolume)
        instance.setVolume(playbackVolume)
        // Initialize UI time state
        self.currentPosition = instance.currentTime
        self.totalDuration = instance.duration
        // Hook player events to persist position and update UI/Now Playing
        instance.onPlay = {
            guard let player = self.player else { return }
            Task { await self.savePosition(from: player) }
            Task { @MainActor in
                self.isPlaying = true
                self.currentPosition = player.currentTime
                self.totalDuration = player.duration
                NowPlayingManager.shared.update(elapsed: player.currentTime, rate: 1)
            }
        }
        instance.onPause = {
            guard let player = self.player else { return }
            Task { await self.savePosition(from: player) }
            Task { @MainActor in
                self.isPlaying = false
                self.currentPosition = player.currentTime
                self.totalDuration = player.duration
                NowPlayingManager.shared.update(elapsed: player.currentTime, rate: 0)
            }
        }
        instance.onSeek = { newTime in
            guard let player = self.player else { return }
            Task { await self.savePosition(from: player) }
            Task { @MainActor in
                self.currentPosition = newTime
                self.totalDuration = player.duration
                NowPlayingManager.shared.update(elapsed: newTime, rate: player.isPlaying ? 1 : 0)
            }
        }
        instance.onFinished = {
            guard let player = self.player else { return }
            Task {
                if self.isChapteredFolder, let _ = self.chapteredFolderURL {
                    // For chaptered folders, advance to next file
                    await MainActor.run {
                        self.nextChapter()
                    }
                } else {
                    // Reset finished file position to 0 in metadata and player
                    await self.savePositionOverride(for: self.currentURL, position: 0, duration: player.duration)
                    await MainActor.run {
                        player.seek(to: 0)
                        self.isPlaying = false
                        self.currentPosition = 0
                        self.totalDuration = player.duration
                        NowPlayingManager.shared.update(elapsed: 0, rate: 0)

                        // Ensure the next file begins at the start
                        self.forceStartFromBeginning = true
                        // Attempt to advance to the next audio file in the same folder
                        self.advanceToNextInFolder()
                    }
                }
            }
        }
        instance.onInterruptionBegan = {
            guard let player = self.player else { return }
            Task { await self.savePosition(from: player) }
        }
        instance.onInterruptionEnded = {
            guard let player = self.player else { return }
            Task { @MainActor in
                NowPlayingManager.shared.update(elapsed: player.currentTime, rate: player.isPlaying ? 1 : 0)
            }
        }
        Task { @MainActor in
            if isRadioStream {
                NowPlayingManager.shared.configureLiveStream(
                    title: currentURL.lastPathComponent,
                    onPlay: { remotePlay() },
                    onPause: { remotePause() }
                )
            } else {
                NowPlayingManager.shared.configure(
                    fileURL: currentURL,
                    duration: instance.duration,
                    onPlay: { remotePlay() },
                    onPause: { remotePause() },
                    onSeekBy: { delta in remoteSeek(by: delta) },
                    onSeekTo: { time in remoteSeek(to: time) },
                    onNextFile: { remoteNextFile() },
                    onPreviousFile: { remotePreviousFile() }
                )
            }
        }
        if !isRadioStream {
            // For chaptered folders, don't load individual file metadata
            // as position is managed at the folder level
            if !isChapteredFolder {
                Task { await loadMetadata() }
            }
            // Refresh chapters for the current file
            refreshChapters()
        } else {
            self.meta = nil
            self.totalDuration = 0
        }
    }

    // MARK: - Radio Basic Auth flow
    private func checkBasicAuthRequired(for url: URL, timeout: TimeInterval = 5) async -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = timeout
        do {
            let (responseData, response) = try await URLSession.shared.data(for: request)
            _ = responseData // unused; we only inspect headers
            if let http = response as? HTTPURLResponse {
                if http.statusCode == 401 {
                    let header = http.allHeaderFields["WWW-Authenticate"] as? String ?? http.allHeaderFields["Www-Authenticate"] as? String ?? ""
                    if header.lowercased().contains("basic") { return true }
                }
                return false
            }
        } catch {
            // Some servers don't support HEAD; try a lightweight GET
            do {
                var getReq = URLRequest(url: url)
                getReq.httpMethod = "GET"
                getReq.timeoutInterval = timeout
                getReq.setValue("bytes=0-0", forHTTPHeaderField: "Range")
                let (_, resp) = try await URLSession.shared.data(for: getReq)
                if let http = resp as? HTTPURLResponse {
                    if http.statusCode == 401 {
                        let header = http.allHeaderFields["WWW-Authenticate"] as? String ?? http.allHeaderFields["Www-Authenticate"] as? String ?? ""
                        if header.lowercased().contains("basic") { return true }
                    }
                }
            } catch { /* ignore; treat as not requiring Basic */ }
        }
        return false
    }

    private func trySaveCredentialsAndReload() async {
        guard let remote = pendingRadioURLNeedingAuth else { return }
        let user = radioAuthUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = radioAuthPassword
        guard !user.isEmpty else {
            await MainActor.run { self.radioAuthStatus = NSLocalizedString("Introduce usuario y contraseña", comment: "enter creds prompt") }
            return
        }
        // Validate against server
        var req = URLRequest(url: remote)
        req.httpMethod = "GET"
        let token = Data("\(user):\(pass)".utf8).base64EncodedString()
        req.setValue("Basic \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.timeoutInterval = 7
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) || http.statusCode == 206 {
                // Save credentials to the .radio file in user:pass@host format
                if var comps = URLComponents(url: remote, resolvingAgainstBaseURL: false) {
                    comps.user = user
                    comps.password = pass
                    if let updated = comps.string {
                        do {
                            try updated.write(to: currentURL, atomically: true, encoding: .utf8)
                        } catch {
                            await MainActor.run {
                                self.radioAuthStatus = String(format: NSLocalizedString("Error: %@", comment: "error status"), error.localizedDescription)
                            }
                            return
                        }
                        // Dismiss and reload player
                        await MainActor.run {
                            self.showRadioAuthOverlay = false
                            self.setupError = nil
                        }
                        // Rebuild the player with the new credentials
                        await MainActor.run {
                            self.player = nil
                            self.setupPlayer()
                            self.playWithFallback()
                        }
                        return
                    }
                }
            } else {
                await MainActor.run {
                    self.radioAuthStatus = NSLocalizedString("Usuario o contraseña incorrectos", comment: "invalid creds")
                }
            }
        } catch {
            await MainActor.run {
                self.radioAuthStatus = NSLocalizedString("No se puede conectar. Revisa la URL o la red.", comment: "cannot connect")
            }
        }
    }

    // Saved resume position to honor when constructing the player.
    @State private var initialResumePosition: TimeInterval = 0

    /// Async fetch of saved resume position. Replaces the old sync-wait helper that
    /// blocked the main thread on a `DispatchGroup` — the inner `Task` inherited
    /// MainActor isolation, so its continuation could not run until the timeout
    /// fired, making the result almost always 0 and freezing the UI in the meantime.
    private func loadSavedPosition() async -> TimeInterval {
        guard let service = metadataService else { return 0 }
        do {
            if let meta = try await service.getMetadata(for: currentURL) {
                return meta.lastPlayedPosition
            }
        } catch { /* ignore — best effort */ }
        return 0
    }
    
    private func togglePlayback() {
        guard let player else {
            setupError = NSLocalizedString("Contenido no compatible o no disponible.", comment: "unsupported media")
            return
        }
        if isPlaying {
            player.pause()
            sleepTimer.pause()
            // Auto-create bookmark on pause if setting is enabled and not a radio stream
            if createBookmarkOnPause && !isRadioStream {
                addBookmark()
            }
            applySeekBackOnPause(player)
        } else {
            sleepTimer.resetAndStart()
            playWithFallback()
        }
    }

    /// Rewind a little when playback is paused, so resuming replays some context
    /// (opt-in — `seekBackOnPause == 0` means off). Runs *after* the pause so nothing
    /// is heard at the rewound point, and after the pause bookmark so that marks the
    /// spot the user actually stopped at. Clamps at the start of the *current* file:
    /// a pause two seconds into a chapter rewinds to its beginning, never back into
    /// the previous file. Radio has no position to rewind.
    private func applySeekBackOnPause(_ player: MediaPlayerProtocol) {
        guard seekBackOnPause > 0, !isRadioStream else { return }
        let target = max(0, player.currentTime - seekBackOnPause)
        player.seek(to: target)
        currentPosition = target
    }

    // MARK: - Recents

    /// Log this open in the Recents list: the local store for local media, the
    /// server's `POST /api/recent` for remote media (so the play shows up in the web
    /// app's Recent tab too). Best-effort — opening media never fails on bookkeeping.
    private func recordRecentAccess() {
        if isRemote {
            guard let client = remoteAPIClient, let path = Self.remoteServerPath(from: fileURL) else { return }
            // Kind omitted on purpose: the server classifies the path (file / daisy / chaptered).
            Task { try? await client.recordRecent(path: path) }
        } else {
            let kind: RecentKind
            if isChapteredFolder {
                kind = ChapteredFolder.isDaisyBook(fileURL) ? .daisy : .chaptered
            } else if fileURL.pathExtension.lowercased() == "radio" {
                kind = .radio
            } else {
                kind = .file
            }
            RecentFilesStore.shared.record(url: fileURL, kind: kind)
        }
    }

    private func playWithFallback() {
        guard let player else { return }
        player.play()
        // If playback does not start within a short window, force engine fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if let p = self.player, !p.isPlaying, p.isAVPlayerBacked == false {
                let cur = p.currentTime
                self.forceEngineForCurrentFile = true
                self.rebuildPlayerPreservingState()
                self.player?.seek(to: cur)
                self.player?.play()
            }
        }
    }
    
    private func loadMetadata() async {
        guard let service = metadataService else { return }
        do {
            let loaded = try await service.getMetadata(for: currentURL)
            await MainActor.run {
                self.meta = loaded
                if let player {
                    if self.forceStartFromBeginning {
                        player.seek(to: 0)
                        self.currentPosition = 0
                        let dur = player.duration > 0 ? player.duration : (loaded?.duration ?? 0)
                        self.totalDuration = dur
                    } else if let loaded {
                        player.seek(to: loaded.lastPlayedPosition)
                        self.currentPosition = player.currentTime
                        let dur = player.duration > 0 ? player.duration : (loaded.duration ?? 0)
                        self.totalDuration = dur
                    }
                }
            }
            if self.forceStartFromBeginning {
                // Persist zero position for the new file as well
                let duration = await MainActor.run { self.player?.duration ?? (loaded?.duration ?? 0) }
                await self.savePositionOverride(for: self.currentURL, position: 0, duration: duration)
                await MainActor.run { self.forceStartFromBeginning = false }
            }
        } catch { /* ignore for UI */ }
    }
    
    private func savePosition(from player: MediaPlayerProtocol) async {
        // Do not persist position for Internet Radio (.radio files)
        if isRadioStream { return }

        // For chaptered folders, save to chaptered metadata
        if isChapteredFolder, let folderURL = chapteredFolderURL {
            await saveChapteredPosition(from: player, folderURL: folderURL)
            return
        }

        guard let service = metadataService else { return }
        // Preserve any existing bookmarks even if local state hasn't loaded yet
        let existing = try? await service.getMetadata(for: currentURL)
        let mergedBookmarks = self.meta?.bookmarks ?? existing?.bookmarks ?? []
        // Avoid clobbering a known duration with zero from an unsupported player
        let effectiveDuration: TimeInterval = {
            let d = player.duration
            if d > 0 { return d }
            return existing?.duration ?? self.meta?.duration ?? 0
        }()
        let newMeta = MediaMetadata(
            fileURL: currentURL,
            lastPlayedPosition: player.currentTime,
            duration: effectiveDuration,
            isFavorite: (self.meta?.isFavorite ?? existing?.isFavorite) ?? false,
            updatedAt: .now,
            lastPlayedDate: .now,
            bookmarks: mergedBookmarks
        )
        do {
            try await service.upsertMetadata(newMeta)
            await MainActor.run { meta = newMeta }
        } catch {
            // best-effort; ignore errors in UI layer
        }
    }

    // MARK: - Chaptered folder methods

    /// How a member file of a book is addressed in stored state — bookmark rows,
    /// the chapter-title map, the saved position. Local books key on the file path;
    /// remote books key on the server-relative path the API speaks.
    private func chapteredStoredPath(for url: URL) -> String {
        isRemote ? (Self.remoteServerPath(from: url) ?? url.path) : url.path
    }

    /// The inverse of `chapteredStoredPath`, resolved against the book's own files
    /// so a remote path comes back as the authenticated streaming URL.
    private func chapteredURL(forStoredPath path: String) -> URL? {
        guard isRemote else { return URL(fileURLWithPath: path) }
        return chapteredFiles.first { Self.remoteServerPath(from: $0) == path }
    }

    /// Open a remote book from the server's manifest: one request carries the file
    /// order with durations, the chapter list, the saved position and the bookmarks.
    private func initializeRemoteChapteredFolder(_ folderURL: URL) async {
        guard let client = remoteAPIClient,
              let folderPath = Self.remoteServerPath(from: folderURL) else {
            await MainActor.run {
                self.setupError = NSLocalizedString("No se puede cargar", comment: "unable to load")
            }
            return
        }

        do {
            let book = try await client.chapteredBook(path: folderPath)
            // Every file the book lists, in playback order, as a streamable URL.
            let files: [(url: URL, file: RemoteChapteredFile)] = (book.files ?? []).compactMap { file in
                RemoteServerStore.shared.authedMediaURL(for: file.path).map { ($0, file) }
            }

            guard !files.isEmpty else {
                self.setupError = NSLocalizedString("No se encontraron archivos de audio en la carpeta", comment: "no audio files")
                return
            }

            // A file's title is the first chapter that starts in it (DAISY names its
            // chapters); otherwise the filename, as local books do.
            var titles: [String: String] = [:]
            for chapter in book.chapters ?? [] {
                guard let path = chapter.filePath, titles[path] == nil else { continue }
                titles[path] = chapter.title
            }

            let durations = Dictionary(uniqueKeysWithValues: files.map { ($0.url, $0.file.duration) })
            let totalDuration = book.totalDuration ?? files.reduce(0) { $0 + $1.file.duration }
            let bookmarks = (book.bookmarks ?? []).map { (filePath: $0.filePath, time: TimeInterval($0.time)) }

            // Resume where the book was left, as long as that file is still in it.
            let savedPath = book.metadata?.currentFilePath
            let resumeURL = savedPath.flatMap { path in files.first { $0.file.path == path }?.url }

            self.chapteredFiles = files.map(\.url)
            self.chapteredFileTitles = titles
            self.chapteredBookTitle = book.title
            self.chapteredFileDurations = durations
            self.chapteredTotalDuration = totalDuration
            self.chapteredBookmarks = bookmarks
            self.remoteBookChapters = book.chapters ?? []
            self.currentURL = resumeURL ?? files[0].url
            self.initialResumePosition = resumeURL == nil ? 0 : (book.metadata?.currentFilePosition ?? 0)
            self.totalDuration = totalDuration

            setupPlayer()
            playWithFallback()
            refreshChapters()
        } catch {
            self.setupError = error.localizedDescription
        }
    }

    private func initializeChapteredFolder(_ folderURL: URL) async {
        if isRemote {
            await initializeRemoteChapteredFolder(folderURL)
            return
        }
        guard let service = metadataService else { return }

        do {
            // Get all audio files in the folder
            let files = try ChapteredFolder.getAudioFiles(in: folderURL)

            // Extract DAISY chapter titles and book title if available
            let titles = ChapteredFolder.extractDaisyChapterTitles(from: folderURL)
            let bookTitle = ChapteredFolder.extractDaisyBookTitle(from: folderURL)

            await MainActor.run {
                self.chapteredFiles = files
                self.chapteredFileTitles = titles
                self.chapteredBookTitle = bookTitle
            }

            guard !files.isEmpty else {
                await MainActor.run {
                    self.setupError = NSLocalizedString("No se encontraron archivos de audio en la carpeta", comment: "no audio files")
                }
                return
            }

            // Calculate total duration and individual file durations
            var durations: [URL: TimeInterval] = [:]
            var totalDur: TimeInterval = 0
            for fileURL in files {
                let asset = AVURLAsset(url: fileURL)
                let duration = try await asset.load(.duration)
                let seconds = CMTimeGetSeconds(duration)
                durations[fileURL] = seconds
                totalDur += seconds
            }

            await MainActor.run {
                self.chapteredFileDurations = durations
                self.chapteredTotalDuration = totalDur
            }

            // Try to load saved position
            if let saved = try? await service.getChapteredMetadata(for: folderURL) {
                // Resume from saved position
                let fileURL = URL(fileURLWithPath: saved.currentFilePath)
                await MainActor.run {
                    self.currentURL = fileURL
                    self.initialResumePosition = saved.currentFilePosition
                    self.totalDuration = saved.totalDuration
                }
            } else {
                // Start from first file
                await MainActor.run {
                    self.currentURL = files[0]
                    self.initialResumePosition = 0
                    self.totalDuration = totalDur
                }
                // Save initial metadata
                try? await service.upsertChapteredMetadata(
                    folderURL: folderURL,
                    currentFilePath: files[0].path,
                    currentFilePosition: 0,
                    totalDuration: totalDur
                )
            }

            // Load chaptered bookmarks
            if let bookmarks = try? await service.getChapteredBookmarks(for: folderURL) {
                await MainActor.run {
                    self.chapteredBookmarks = bookmarks
                }
            }

            // Setup player with the determined file
            await MainActor.run {
                self.setupPlayer()
                self.playWithFallback()
                self.refreshChapters()
                if self.showTranscriptIfAvailable { self.refreshTranscript() }
            }
        } catch {
            await MainActor.run {
                self.setupError = error.localizedDescription
            }
        }
    }

    private func saveChapteredPosition(from player: MediaPlayerProtocol, folderURL: URL) async {
        guard let service = metadataService else { return }
        let currentFilePath = chapteredStoredPath(for: currentURL)
        let currentPos = player.currentTime

        do {
            // Get or calculate total duration
            let totalDur: TimeInterval
            if let existing = try? await service.getChapteredMetadata(for: folderURL), existing.totalDuration > 0 {
                totalDur = existing.totalDuration
            } else if isRemote {
                // The book manifest already told us; measuring would mean downloading.
                totalDur = chapteredTotalDuration
            } else {
                totalDur = try await ChapteredFolder.calculateTotalDuration(for: folderURL)
            }

            try await service.upsertChapteredMetadata(
                folderURL: folderURL,
                currentFilePath: currentFilePath,
                currentFilePosition: currentPos,
                totalDuration: totalDur
            )
        } catch {
            // best-effort; ignore errors in UI layer
        }
    }

    /// Step through the book by its own file order — `chapteredFiles` is that order
    /// for local and remote alike (the local helpers read the directory, which can't
    /// work over HTTP and would also re-sort a DAISY book alphabetically).
    private func chapteredFile(offsetFromCurrent offset: Int) -> URL? {
        guard let index = chapteredFiles.firstIndex(of: currentURL) else { return nil }
        let target = index + offset
        guard chapteredFiles.indices.contains(target) else { return nil }
        return chapteredFiles[target]
    }

    private func nextChapter() {
        guard let folderURL = chapteredFolderURL else { return }
        guard let nextFile = chapteredFile(offsetFromCurrent: 1) else {
            // No next file, we're at the end
            return
        }
        switchToChapteredFile(nextFile, in: folderURL)
    }

    private func previousChapter() {
        guard let folderURL = chapteredFolderURL else { return }
        guard let prevFile = chapteredFile(offsetFromCurrent: -1) else {
            // No previous file, seek to start of current file
            seek(to: 0)
            return
        }

        switchToChapteredFile(prevFile, in: folderURL)
    }

    private func switchToChapteredFile(_ fileURL: URL, in folderURL: URL, startPosition: TimeInterval? = nil) {
        // Stop and persist current file state
        if let player {
            player.pause()
            Task { await saveChapteredPosition(from: player, folderURL: folderURL) }
        }
        Task { @MainActor in NowPlayingManager.shared.clear() }
        self.player = nil
        self.meta = nil
        self.currentURL = fileURL
        // Only force start from beginning if no specific position is requested
        self.forceStartFromBeginning = (startPosition == nil)
        self.forceEngineForCurrentFile = false
        self.chapters = []
        self.transcriptText = nil
        self.hasTranscriptSidecar = false

        // Setup player for new file - start from specified position or beginning
        self.initialResumePosition = startPosition ?? 0
        setupPlayer()
        self.player?.play()
        self.isPlaying = true

        // Save position for new file
        if let p = self.player {
            Task { await saveChapteredPosition(from: p, folderURL: folderURL) }
        }
    }

    // Save a specific position for a URL (preserving bookmarks and favorite)
    private func savePositionOverride(for url: URL, position: TimeInterval, duration: TimeInterval) async {
        // Do not persist position for Internet Radio (.radio files)
        if url.pathExtension.lowercased() == "radio" { return }
        guard let service = metadataService else { return }
        let existing = try? await service.getMetadata(for: url)
        let effectiveDuration = duration > 0 ? duration : (existing?.duration ?? 0)
        let newMeta = MediaMetadata(
            fileURL: url,
            lastPlayedPosition: max(0, position),
            duration: effectiveDuration,
            isFavorite: existing?.isFavorite ?? false,
            updatedAt: .now,
            lastPlayedDate: .now,
            bookmarks: existing?.bookmarks ?? []
        )
        do { try await service.upsertMetadata(newMeta) } catch { }
        if url == currentURL {
            await MainActor.run { self.meta = newMeta }
        }
    }
    
    // MARK: - Bookmarks
    private func addBookmark() {
        guard let player else { return }
        let pos = player.currentTime

        // For chaptered folders, use chaptered bookmark system
        if isChapteredFolder, let folderURL = chapteredFolderURL {
            Task {
                guard let service = metadataService else { return }
                do {
                    try await service.addChapteredBookmark(
                        folderURL: folderURL,
                        filePath: chapteredStoredPath(for: currentURL),
                        time: pos
                    )
                    // Reload bookmarks
                    let bookmarks = try await service.getChapteredBookmarks(for: folderURL)
                    await MainActor.run {
                        self.chapteredBookmarks = bookmarks
                    }
                    // Haptic + announcement
                    await MainActor.run {
                        Haptics.shared.markSaved()
                        let msg = String(format: NSLocalizedString("Marcador guardado en %@", comment: "bookmark saved with time"), formatHMS(pos))
                        transientAnnounce(msg)
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                            bookmarkEffectToggle.toggle()
                        }
                    }
                } catch { }
            }
            return
        }

        // For normal files, use existing bookmark system
        var bookmarks = meta?.bookmarks ?? []
        if !bookmarks.contains(where: { abs($0 - pos) < 0.5 }) {
            bookmarks.append(pos)
            bookmarks.sort()
            Task { await saveMetadata(overridingBookmarks: bookmarks) }
            // Haptic + announcement with time + subtle visual bounce
            Haptics.shared.markSaved()
            let msg = String(format: NSLocalizedString("Marcador guardado en %@", comment: "bookmark saved with time"), formatHMS(pos))
            transientAnnounce(msg)
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                bookmarkEffectToggle.toggle()
            }
        }
    }
    
    // Bookmark with chapter context for chaptered books
    private struct ChapteredBookmarkDisplay: Identifiable {
        let id = UUID()
        let filePath: String
        let time: TimeInterval
        let chapterTitle: String
    }

    private var bookmarksSorted: [TimeInterval] {
        // For normal files, use meta bookmarks
        if !isChapteredFolder {
            return (meta?.bookmarks ?? []).sorted()
        }
        // For chaptered books, this is only used for non-chaptered display
        // We'll use chapteredBookmarksDisplay instead
        return []
    }

    private var chapteredBookmarksDisplay: [ChapteredBookmarkDisplay] {
        guard isChapteredFolder else { return [] }

        return chapteredBookmarks.map { bookmark in
            // Get chapter title for this file
            let fileURL = chapteredURL(forStoredPath: bookmark.filePath)
            let chapterTitle = chapteredFileTitles[bookmark.filePath]
                ?? fileURL?.lastPathComponent
                ?? (bookmark.filePath as NSString).lastPathComponent
            return ChapteredBookmarkDisplay(
                filePath: bookmark.filePath,
                time: bookmark.time,
                chapterTitle: chapterTitle
            )
        }.sorted { first, second in
            // Sort by file path first (natural chapter order), then by time
            if first.filePath != second.filePath {
                // Find index in chapteredFiles to maintain chapter order
                let firstIndex = chapteredFiles.firstIndex { chapteredStoredPath(for: $0) == first.filePath } ?? 0
                let secondIndex = chapteredFiles.firstIndex { chapteredStoredPath(for: $0) == second.filePath } ?? 0
                return firstIndex < secondIndex
            }
            return first.time < second.time
        }
    }

    private func seekToChapteredBookmark(_ bookmark: ChapteredBookmarkDisplay) {
        guard let folderURL = chapteredFolderURL else { return }
        guard let targetURL = chapteredURL(forStoredPath: bookmark.filePath) else { return }

        // If we're already on this file, just seek
        if targetURL == currentURL {
            seek(to: bookmark.time)
        } else {
            // Switch to the bookmarked chapter file and seek to position
            switchToChapteredFile(targetURL, in: folderURL, startPosition: bookmark.time)
        }
    }

    private func removeChapteredBookmark(_ bookmark: ChapteredBookmarkDisplay) {
        guard let folderURL = chapteredFolderURL else { return }
        Task {
            guard let service = metadataService else { return }
            do {
                try await service.deleteChapteredBookmark(
                    folderURL: folderURL,
                    filePath: bookmark.filePath,
                    time: bookmark.time
                )
                // Reload bookmarks
                let bookmarks = try await service.getChapteredBookmarks(for: folderURL)
                await MainActor.run {
                    self.chapteredBookmarks = bookmarks
                }
            } catch { }
        }
    }

    private func saveMetadata(overridingBookmarks: [TimeInterval]) async {
        guard let service = metadataService, let player else { return }
        let newMeta = MediaMetadata(
            fileURL: currentURL,
            lastPlayedPosition: player.currentTime,
            duration: player.duration,
            isFavorite: meta?.isFavorite ?? false,
            updatedAt: .now,
            lastPlayedDate: .now,
            bookmarks: overridingBookmarks
        )
        do {
            // This path is an explicit bookmark override. Replace semantics.
            try await service.upsertMetadata(newMeta, replaceBookmarks: true)
            await MainActor.run { meta = newMeta }
        } catch { }
    }

    // MARK: - Folder queue advance
    private func advanceToNextInFolder() {
        guard let next = folderQueue.next(after: currentURL) else { return }
        switchToFile(next)
    }

    private func switchToFile(_ url: URL) {
        // Stop and persist current file state, then switch URL and re-setup
        if let player {
            player.pause()
            Task { await savePosition(from: player) }
        }
        Task { @MainActor in NowPlayingManager.shared.clear() }
        self.player = nil
        self.meta = nil
        self.currentURL = url
        self.forceStartFromBeginning = true
        self.forceEngineForCurrentFile = false
        self.chapters = []
        self.transcriptText = nil
        self.hasTranscriptSidecar = false
        // Next-file advance always starts at 0 (forceStartFromBeginning = true above
        // makes loadMetadata seek to 0 regardless of any preloaded value).
        self.initialResumePosition = 0
        setupPlayer()
        // Auto-play next when advancing due to end-of-file
        self.player?.play()
        self.isPlaying = true
        // Persist zero start for the new file as well
        if let p = self.player { Task { await savePositionOverride(for: url, position: 0, duration: p.duration) } }
    }
    
    private func removeBookmark(_ mark: TimeInterval) {
        // For chaptered folders, use chaptered bookmark system
        if isChapteredFolder, let folderURL = chapteredFolderURL {
            Task {
                guard let service = metadataService else { return }
                do {
                    try await service.deleteChapteredBookmark(
                        folderURL: folderURL,
                        filePath: chapteredStoredPath(for: currentURL),
                        time: mark
                    )
                    // Reload bookmarks
                    let bookmarks = try await service.getChapteredBookmarks(for: folderURL)
                    await MainActor.run {
                        self.chapteredBookmarks = bookmarks
                    }
                } catch { }
            }
            return
        }

        // For normal files, use existing bookmark system
        var bookmarks = meta?.bookmarks ?? []
        bookmarks.removeAll { abs($0 - mark) < 0.5 }
        Task { await saveMetadata(overridingBookmarks: bookmarks) }
    }

    private func clearAllBookmarks() {
        // For chaptered folders, clear all bookmarks for the current file
        if isChapteredFolder, let folderURL = chapteredFolderURL {
            Task {
                guard let service = metadataService else { return }
                // Delete all bookmarks for the current file
                let currentFileBookmarks = chapteredBookmarks.filter { $0.filePath == chapteredStoredPath(for: currentURL) }
                for bookmark in currentFileBookmarks {
                    try? await service.deleteChapteredBookmark(
                        folderURL: folderURL,
                        filePath: chapteredStoredPath(for: currentURL),
                        time: bookmark.time
                    )
                }
                // Reload bookmarks
                let bookmarks = try await service.getChapteredBookmarks(for: folderURL)
                await MainActor.run {
                    self.chapteredBookmarks = bookmarks
                }
            }
            return
        }

        // For normal files, use existing bookmark system
        Task { await saveMetadata(overridingBookmarks: []) }
    }
    
    // MARK: - Seeking
    // Special sentinel value for "file/chapter" seek mode
    private static let seekByFileValue: TimeInterval = -1

    private var seekOptions: [(label: String, seconds: TimeInterval)] {
        var options: [(label: String, seconds: TimeInterval)] = [5, 30, 60, 300, 600, 1800].map { v in
            if v < 60 { return ("\(v) s", TimeInterval(v)) }
            let minutes = v / 60
            return ("\(minutes) min", TimeInterval(v))
        }
        // Add file/chapter option at the end
        let fileLabel = (isChapteredFolder || isChapteredBook)
            ? NSLocalizedString("Capítulo", comment: "chapter seek option")
            : NSLocalizedString("Archivo", comment: "file seek option")
        options.append((fileLabel, Self.seekByFileValue))
        return options
    }

    private var seekOptionIndex: Int {
        seekOptions.firstIndex(where: { abs($0.seconds - seekInterval) < 0.001 }) ?? 1
    }
    
    private var seekBackLabel: String {
        // Handle file/chapter seek mode
        if seekInterval < 0 {
            return (isChapteredFolder || isChapteredBook)
                ? NSLocalizedString("Capítulo anterior", comment: "previous chapter")
                : NSLocalizedString("Archivo anterior", comment: "previous file")
        }
        let sec = Int(seekInterval)
        let back = NSLocalizedString("Retroceder", comment: "seek backward verb")
        let seconds = NSLocalizedString("segundos", comment: "seconds unit")
        let minutes = NSLocalizedString("minutos", comment: "minutes unit")
        if sec < 60 { return "\(back) \(sec) \(seconds)" }
        return sec % 60 == 0 ? "\(back) \(sec/60) \(minutes)" : "\(back) \(sec) \(seconds)"
    }
    private var seekForwardLabel: String {
        // Handle file/chapter seek mode
        if seekInterval < 0 {
            return (isChapteredFolder || isChapteredBook)
                ? NSLocalizedString("Capítulo siguiente", comment: "next chapter")
                : NSLocalizedString("Archivo siguiente", comment: "next file")
        }
        let sec = Int(seekInterval)
        let fwd = NSLocalizedString("Avanzar", comment: "seek forward verb")
        let seconds = NSLocalizedString("segundos", comment: "seconds unit")
        let minutes = NSLocalizedString("minutos", comment: "minutes unit")
        if sec < 60 { return "\(fwd) \(sec) \(seconds)" }
        return sec % 60 == 0 ? "\(fwd) \(sec/60) \(minutes)" : "\(fwd) \(sec) \(seconds)"
    }
    
    private func seek(by delta: TimeInterval) {
        guard let player else { return }

        // Handle file/chapter seek mode
        if delta < 0 && seekInterval < 0 {
            // Seeking backward by file/chapter
            seekByFileNext()
            return
        } else if delta > 0 && seekInterval < 0 {
            // Seeking forward by file/chapter
            seekByFilePrevious()
            return
        }

        let cur = player.currentTime
        let dur = player.duration
        var target = cur + delta
        if target <= 0.01 {
            target = 0
            seek(to: target)
            if isPlaying { player.play() }
            return
        }
        if target >= dur - 0.01 {
            target = dur
            seek(to: target)
            player.pause()

            return
        }
        seek(to: max(0, min(dur, target)))
    }

    /// Seek to previous file/chapter based on content type
    private func seekByFilePrevious() {
        if isChapteredFolder {
            previousChapter()
        } else if isChapteredBook {
            // For files with embedded chapters, go to previous chapter
            seekToPreviousEmbeddedChapter()
        } else {
            // For regular files, go to previous file in folder
            if let prev = folderQueue.previous(before: currentURL) {
                switchToFile(prev)
            } else {
                // No previous file, seek to start
                seek(to: 0)
            }
        }
    }

    /// Seek to next file/chapter based on content type
    private func seekByFileNext() {
        if isChapteredFolder {
            nextChapter()
        } else if isChapteredBook {
            // For files with embedded chapters, go to next chapter
            seekToNextEmbeddedChapter()
        } else {
            // For regular files, go to next file in folder
            advanceToNextInFolder()
        }
    }

    /// Seek to previous embedded chapter within a single file
    private func seekToPreviousEmbeddedChapter() {
        guard !chapters.isEmpty else { return }
        let sortedChapters = chapters.sorted { $0.start < $1.start }

        // If we're more than 3 seconds into a chapter, restart it; otherwise go to previous
        let threshold: TimeInterval = 3.0
        var targetChapter: Chapter?

        for (index, chapter) in sortedChapters.enumerated() {
            if currentPosition >= chapter.start {
                if currentPosition - chapter.start > threshold {
                    // Restart current chapter
                    targetChapter = chapter
                } else if index > 0 {
                    // Go to previous chapter
                    targetChapter = sortedChapters[index - 1]
                } else {
                    // First chapter, restart it
                    targetChapter = chapter
                }
            }
        }

        if let target = targetChapter {
            seek(to: target.start)
        } else {
            seek(to: 0)
        }
    }

    /// Seek to next embedded chapter within a single file
    private func seekToNextEmbeddedChapter() {
        guard !chapters.isEmpty else { return }
        let sortedChapters = chapters.sorted { $0.start < $1.start }

        for chapter in sortedChapters {
            if chapter.start > currentPosition + 0.5 {
                seek(to: chapter.start)
                return
            }
        }
        // No more chapters, seek to end
        seek(to: totalDuration)
    }
    
    private func seek(to time: TimeInterval) {
        guard let player else { return }
        player.seek(to: time)
    }
    
    private func transientAnnounce(_ message: String) {
        withAnimation { transientMessage = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            withAnimation { transientMessage = nil }
        }
        AccessibilityNotification.Announcement(message).post()
    }
    
    // MARK: - Remote / Now Playing helpers
    // Combine-based ticking via .onReceive(tick)
    
    private func remotePlay() {
        guard let player else { return }
        if !isPlaying {
            Haptics.shared.playPulse()
            sleepTimer.resetAndStart()
            player.play(); isPlaying = true
        }
        Task { @MainActor in NowPlayingManager.shared.update(elapsed: player.currentTime, rate: 1) }
    }

    private func remotePause() {
        guard let player else { return }
        if isPlaying {
            Haptics.shared.pauseSoftPulse()
            sleepTimer.pause()
            player.pause(); isPlaying = false
            // Auto-create bookmark on pause if setting is enabled and not a radio stream
            if createBookmarkOnPause && !isRadioStream {
                addBookmark()
            }
            applySeekBackOnPause(player)
        }
        Task { @MainActor in NowPlayingManager.shared.update(elapsed: player.currentTime, rate: 0) }
    }
    
    private func remoteSeek(by delta: TimeInterval) {
        if delta.isFinite {
            Haptics.shared.twist()
            seek(by: delta)
        }
    }
    
    private func remoteSeek(to time: TimeInterval) {
        guard time.isFinite else { return }
        Haptics.shared.twist()
        seek(to: max(0, time))
    }

    private func remoteNextFile() {
        Haptics.shared.twist()
        seekByFileNext()
    }

    private func remotePreviousFile() {
        Haptics.shared.twist()
        seekByFilePrevious()
    }

    // Recreate player if effects flag changes; preserve current position/play state
    private func rebuildPlayerPreservingState() {
        guard let old = player else { return }
        let wasPlaying = isPlaying
        let cur = old.currentTime
        old.pause()
        // Seed the next player with the exact current position so any internal
        // preload logic (e.g., EngineMediaPlayer) starts from here instead of 0.
        self.initialResumePosition = cur
        self.player = nil
        // Recreate and rewire everything using current effects flag
        setupPlayer()
        if let instance = self.player {
            // Ensure speed is applied to the new player too
            instance.setSpeed(playbackSpeed)
            instance.setVolume(Float(storedPlaybackVolume))
            instance.seek(to: cur)
            if wasPlaying { instance.play() }
            Task { @MainActor in NowPlayingManager.shared.update(elapsed: instance.currentTime, rate: wasPlaying ? 1 : 0) }
        }
    }

    // MARK: - Go to time helpers

    private func handleGotoInput(for field: GotoField, value: String) {
        // If user typed/pasted with colons, parse and distribute across fields
        if value.contains(":") {
            let parts = value.split(separator: ":").map { String($0) }
            if parts.count >= 3 {
                // H:M:S
                assignGoto(.hours, with: parts[0])
                assignGoto(.minutes, with: parts[1])
                assignGoto(.seconds, with: parts[2])
            } else if parts.count == 2 {
                if field == .minutes {
                    // M:S when typed in minutes
                    assignGoto(.minutes, with: parts[0])
                    assignGoto(.seconds, with: parts[1])
                } else {
                    // H:M when typed in hours or seconds
                    assignGoto(.hours, with: parts[0])
                    assignGoto(.minutes, with: parts[1])
                    // seconds remains as-is unless it was the original field
                }
                gotoFocusedField = .seconds
                return
            } else if parts.count == 1 {
                // Value like "12:" -> take digits and advance focus
                assignGoto(field, with: parts[0])
                switch field {
                case .hours: gotoFocusedField = .minutes
                case .minutes: gotoFocusedField = .seconds
                case .seconds: gotoFocusedField = .seconds
                }
                return
            }
            // Fallthrough for any other colon case
        }
        assignGoto(field, with: value)
        // Auto-advance when two digits entered (hours->minutes, minutes->seconds)
        if field == .hours {
            let count = gotoHours.filter { $0.isNumber }.count
            if count >= 2 { gotoFocusedField = .minutes }
        } else if field == .minutes {
            let count = gotoMinutes.filter { $0.isNumber }.count
            if count >= 2 { gotoFocusedField = .seconds }
        }
    }

    private func assignGoto(_ field: GotoField, with raw: String) {
        // Keep only digits and clamp length (mm/ss: 2, hh: up to 3)
        let digits = raw.filter { $0.isNumber }
        switch field {
        case .hours:
            let trimmed = String(digits.prefix(3))
            gotoHours = trimmed
        case .minutes:
            let trimmed = String(digits.prefix(2))
            gotoMinutes = trimmed
        case .seconds:
            let trimmed = String(digits.prefix(2))
            gotoSeconds = trimmed
        }
    }

    private func commitGotoTime() {
        // Parse and clamp values (assume empty -> 0) without mutating fields
        let (h, m, s) = parseGotoComponents()
        var target = TimeInterval(h * 3600 + m * 60 + s)
        if totalDuration > 0 {
            if target > totalDuration { target = 0 }
        }
        Haptics.shared.selectionChanged()
        seek(to: target)
        showGotoTime = false
    }

    private func parseGotoComponents() -> (Int, Int, Int) {
        var h = Int(gotoHours.filter { $0.isNumber }) ?? 0
        var m = Int(gotoMinutes.filter { $0.isNumber }) ?? 0
        var s = Int(gotoSeconds.filter { $0.isNumber }) ?? 0
        h = max(0, min(999, h))
        m = max(0, min(59, m))
        s = max(0, min(59, s))
        return (h, m, s)
    }

    // MARK: - Speed helpers

    private func allowedSpeeds(forEngine: Bool) -> [Float] {
        // Both engine and standard paths clamp to the shared supported range
        return [0.5, 1.0, 1.5, 2.0]
    }

    private func closestSpeed(to value: Float, in list: [Float]) -> Float {
        list.min(by: { abs($0 - value) < abs($1 - value) }) ?? 1.0
    }

    // Reset helper removed with the old speed button. The slider sets speed directly.

    // MARK: - Time bar helpers
    private var remainingTime: TimeInterval { max(0, totalDuration - currentPosition) }
    private var currentTimeClamped: TimeInterval { max(0, currentPosition) }

    private var timeDisplayText: String {
        if isRadioStream {
            return "📻 " + NSLocalizedString("Radio por Internet", comment: "internet radio label")
        }
        if isChapteredFolder {
            // Show total remaining time across all files in chaptered folder
            let totalRemaining = calculateChapteredRemainingTime()
            if showRemainingTime {
                return "⏳ " + NSLocalizedString("tiempo restante", comment: "remaining time label") + " " + formatHMSVisual(totalRemaining)
            } else {
                let totalElapsed = calculateChapteredElapsedTime()
                let totalDur = calculateChapteredTotalDuration()
                return "⏱ " + NSLocalizedString("posición actual", comment: "current position label") + " " + formatHMSVisual(totalElapsed) + " / " + formatHMSVisual(totalDur)
            }
        }
        if showRemainingTime {
            return "⏳ " + NSLocalizedString("tiempo restante", comment: "remaining time label") + " " + formatHMSVisual(remainingTime)
        } else {
            return "⏱ " + NSLocalizedString("posición actual", comment: "current position label") + " " + formatHMSVisual(currentTimeClamped) + " / " + formatHMSVisual(totalDuration)
        }
    }

    private var timeDisplayShort: String {
        if isRadioStream {
            return NSLocalizedString("Radio por Internet", comment: "internet radio label")
        }
        if isChapteredFolder {
            let totalRemaining = calculateChapteredRemainingTime()
            if showRemainingTime {
                return "⏳ " + formatHMSVisual(totalRemaining)
            } else {
                let totalElapsed = calculateChapteredElapsedTime()
                let totalDur = calculateChapteredTotalDuration()
                return "⏱ " + formatHMSVisual(totalElapsed) + " / " + formatHMSVisual(totalDur)
            }
        }
        if showRemainingTime {
            return "⏳ " + formatHMSVisual(remainingTime)
        } else {
            return "⏱ " + formatHMSVisual(currentTimeClamped) + " / " + formatHMSVisual(totalDuration)
        }
    }

    private var timeAccessibilityText: String {
        if isRadioStream {
            return "\(currentURL.lastPathComponent) " + NSLocalizedString("Radio por Internet", comment: "internet radio a11y")
        }
        if isChapteredFolder {
            let totalRemaining = calculateChapteredRemainingTime()
            if showRemainingTime {
                return "\(formatHMS(totalRemaining)) " + NSLocalizedString("tiempo restante", comment: "remaining time a11y label")
            } else {
                let totalElapsed = calculateChapteredElapsedTime()
                let totalDur = calculateChapteredTotalDuration()
                return NSLocalizedString("posición actual", comment: "current time a11y label") + " \(formatHMS(totalElapsed)) de \(formatHMS(totalDur))"
            }
        }
        if showRemainingTime {
            return "\(formatHMS(remainingTime)) " + NSLocalizedString("tiempo restante", comment: "remaining time a11y label")
        } else {
            return NSLocalizedString("posición actual", comment: "current time a11y label") + " \(formatHMS(currentTimeClamped)) de \(formatHMS(totalDuration))"
        }
    }

    // MARK: - Chaptered time calculations

    private func calculateChapteredTotalDuration() -> TimeInterval {
        return chapteredTotalDuration
    }

    private func calculateChapteredElapsedTime() -> TimeInterval {
        guard !chapteredFiles.isEmpty else { return currentPosition }

        // Find current file index
        guard let currentIndex = chapteredFiles.firstIndex(of: currentURL) else {
            return currentPosition
        }

        // Sum durations of all previous files plus current position
        var elapsed: TimeInterval = currentPosition

        for i in 0..<currentIndex {
            if let duration = chapteredFileDurations[chapteredFiles[i]] {
                elapsed += duration
            }
        }

        return elapsed
    }

    private func calculateChapteredRemainingTime() -> TimeInterval {
        let totalDur = calculateChapteredTotalDuration()
        let elapsed = calculateChapteredElapsedTime()
        return max(0, totalDur - elapsed)
    }

    @ViewBuilder private var timeInfoBar: some View {
        if player != nil {
            if hSizeClass == .compact {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        if isChapteredBook || isChapteredFolder {
                            Button {
                                Haptics.shared.selectionChanged()
                                showChapters = true
                            } label: {
                                Label(NSLocalizedString("Capítulos", comment: "chapters"), systemImage: "list.bullet")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel(Text(NSLocalizedString("Abrir capítulos", comment: "open chapters")))
                            .accessibilityHint(Text(NSLocalizedString("Lista de capítulos disponibles para saltar", comment: "chapters hint")))
                        }

                        Text(timeDisplayShort)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .onTapGesture {
                                Haptics.shared.selectionChanged()
                                showRemainingTime.toggle()
                            }
                            .accessibilityLabel(timeAccessibilityText)
                            .accessibilityHint(NSLocalizedString("Toque para alternar entre tiempo restante y posición actual", comment: "toggle time hint"))
                            .accessibilityAddTraits(.isButton)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .minimumScaleFactor(0.8)

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "tortoise.fill").accessibilityHidden(true)
                        Slider(
                            value: Binding(
                                get: { storedPlaybackSpeed },
                                set: { newVal in
                                    let newSpeed = Float(newVal)
                                    storedPlaybackSpeed = newVal
                                    playbackSpeed = newSpeed
                                    player?.setSpeed(newSpeed)
                                    AccessibilityNotification.Announcement("velocidad \(String(format: "%.2g", newVal))x").post()
                                }
                            ), in: 0.5...2.0, step: 0.25
                        )
                        .frame(minWidth: 120)
                        .accessibilityLabel(Text(NSLocalizedString("Velocidad", comment: "speed slider label")))
                        .accessibilityHint(Text(NSLocalizedString("Ajustar la velocidad de reproducción", comment: "speed slider hint")))
                        .accessibilityValue(Text("\(String(format: "%.2g", storedPlaybackSpeed))x"))
                        .disabled(isRadioStream)
                        Image(systemName: "hare.fill").accessibilityHidden(true)
                        Text(String(format: "%.2gx", playbackSpeed))
                            .font(.footnote)
                            .monospacedDigit()
                            .frame(minWidth: 32, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                }
            } else {
                HStack(spacing: 12) {
                    if isChapteredBook || isChapteredFolder {
                        Button {
                            Haptics.shared.selectionChanged()
                            showChapters = true
                        } label: {
                            Label(NSLocalizedString("Capítulos", comment: "chapters"), systemImage: "list.bullet")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(Text(NSLocalizedString("Abrir capítulos", comment: "open chapters")))
                        .accessibilityHint(Text(NSLocalizedString("Lista de capítulos disponibles para saltar", comment: "chapters hint")))
                        .layoutPriority(2)
                    }

                    Text(timeDisplayText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .onTapGesture {
                            Haptics.shared.selectionChanged()
                            showRemainingTime.toggle()
                        }
                        .accessibilityLabel(timeAccessibilityText)
                        .accessibilityHint(NSLocalizedString("Toque para alternar entre tiempo restante y posición actual", comment: "toggle time hint"))
                        .accessibilityAddTraits(.isButton)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)

                    HStack(spacing: 8) {
                        Image(systemName: "tortoise.fill").accessibilityHidden(true)
                        Slider(
                            value: Binding(
                                get: { storedPlaybackSpeed },
                                set: { newVal in
                                    let newSpeed = Float(newVal)
                                    storedPlaybackSpeed = newVal
                                    playbackSpeed = newSpeed
                                    
                                    player?.setSpeed(newSpeed)
                                    AccessibilityNotification.Announcement("velocidad \(String(format: "%.2g", newVal))x").post()
                                }
                            ), in: 0.5...2.0, step: 0.25
                        )
                        .frame(minWidth: 180)
                        .accessibilityLabel(Text(NSLocalizedString("Velocidad", comment: "speed slider label")))
                        .accessibilityHint(Text(NSLocalizedString("Ajustar la velocidad de reproducción", comment: "speed slider hint")))
                        .accessibilityValue(Text("\(String(format: "%.2g", storedPlaybackSpeed))x"))
                        .disabled(isRadioStream)
                        Image(systemName: "hare.fill").accessibilityHidden(true)
                        Text(String(format: "%.2gx", playbackSpeed))
                            .font(.footnote)
                            .monospacedDigit()
                            .frame(minWidth: 44, alignment: .trailing)
                            .accessibilityHidden(true)
                    }
                    .layoutPriority(0)

                    Spacer(minLength: 0)
                }
            }
        }
    }

    @ViewBuilder private var volumeBar: some View {
        if player != nil {
            HStack(spacing: 12) {
                Image(systemName: "speaker.fill")
                    .accessibilityHidden(true)
                Slider(
                    
                     value: Binding(
                        get: { storedPlaybackVolume },
                        set: { newVal in
                            storedPlaybackVolume = newVal
                            playbackVolume = Float(newVal)
                            player?.setVolume(playbackVolume)
                            let percent = Int((newVal * 100).rounded())
                            AccessibilityNotification.Announcement("volumen \(percent) %").post()
                        }
                    ), in: 0...1
                )
                .accessibilityLabel(Text(NSLocalizedString("Volumen", comment: "volume slider label")))
                .accessibilityHint(Text(NSLocalizedString("Ajustar el volumen relativo del archivo", comment: "volume slider hint")))
                .accessibilityValue(Text("\(Int((storedPlaybackVolume * 100).rounded())) %"))
                Image(systemName: "speaker.wave.3.fill")
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
        }
    }

    // MARK: - Transcript panel
    @ViewBuilder private var transcriptPanel: some View {
        if showTranscriptIfAvailable, hasTranscriptSidecar, let transcriptText {
            // Compute the current sentence around playback position
            let snippet = transcriptCurrentSentence(from: transcriptText, at: currentPosition, duration: totalDuration)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "captions.bubble")
                    .foregroundStyle(.secondary)
                Text(snippet)
                    .font(.callout)
                    .lineLimit(2)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(NSLocalizedString("Transcripción", comment: "transcription label"))
            .accessibilityValue(snippet)
            .onChange(of: snippet) { _, newSnippet in
                guard !newSnippet.isEmpty, newSnippet != lastAnnouncedTranscript else { return }
                lastAnnouncedTranscript = newSnippet
                if announceTranscriptSpeech {
                    AccessibilityNotification.Announcement(newSnippet).post()
                } else {
                    // Braille-only: update the focused element without speaking.
                    // Setting .screenChanged with nil refreshes the braille display
                    // from the current element's accessibilityValue without reading aloud.
                    AccessibilityNotification.LayoutChanged().post()
                }
            }
        }
    }

    private func refreshTranscript() {
        let tURL = currentURL.deletingPathExtension().appendingPathExtension("transcript")
        let exists = FileManager.default.fileExists(atPath: tURL.path)
        self.hasTranscriptSidecar = exists
        self.lastAnnouncedTranscript = ""
        if exists {
            if let data = try? Data(contentsOf: tURL), let text = String(data: data, encoding: .utf8) {
                self.transcriptText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                computeTranscriptSentenceRanges()
            } else {
                self.transcriptText = nil
                self.hasTranscriptSidecar = false
                self.transcriptSentenceRanges = []
                self.transcriptTotalChars = 0
            }
        } else {
            self.transcriptText = nil
            self.transcriptSentenceRanges = []
            self.transcriptTotalChars = 0
        }
    }

    private func transcriptCurrentSentence(from text: String, at time: TimeInterval, duration: TimeInterval) -> String {
        guard duration > 0, !text.isEmpty else { return text }
        if transcriptSentenceRanges.isEmpty { computeTranscriptSentenceRanges() }
        guard !transcriptSentenceRanges.isEmpty else {
            // Fallback: short proportional slice
            let count = text.count
            let clampedT = max(0, min(duration, time))
            let target = Int(Double(count) * (clampedT / duration))
            let start = max(0, target - 90)
            let end = min(count, start + 180)
            let s = text.index(text.startIndex, offsetBy: start)
            let e = text.index(text.startIndex, offsetBy: end)
            return String(text[s..<e])
        }
        let charPos: Int = {
            let clampedT = max(0, min(duration, time))
            return Int(Double(transcriptTotalChars) * (clampedT / duration))
        }()
        // Find sentence by character offset
        var found: Range<String.Index>? = nil
        for r in transcriptSentenceRanges {
            let startOffset = text.distance(from: text.startIndex, to: r.lowerBound)
            let endOffset = text.distance(from: text.startIndex, to: r.upperBound)
            if charPos >= startOffset && charPos < endOffset {
                found = r; break
            }
        }
        if let r = found {
            return String(text[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Fallback to nearest
        let idx = max(0, min(transcriptSentenceRanges.count - 1, Int(Double(transcriptSentenceRanges.count - 1) * (Double(charPos) / Double(max(1, transcriptTotalChars))))))
        return String(text[transcriptSentenceRanges[idx]]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func computeTranscriptSentenceRanges() {
        guard let text = transcriptText else { transcriptSentenceRanges = []; transcriptTotalChars = 0; return }
        transcriptTotalChars = text.count
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var ranges: [Range<String.Index>] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            // Skip very short segments
            if text.distance(from: range.lowerBound, to: range.upperBound) >= 2 {
                ranges.append(range)
            }
            return true
        }
        if ranges.isEmpty {
            // Naive fallback: split by punctuation
            var last = text.startIndex
            for (i, ch) in text.enumerated() {
                if ch == "." || ch == "!" || ch == "?" {
                    let idx = text.index(text.startIndex, offsetBy: i + 1)
                    if last < idx { ranges.append(last..<idx) }
                    last = idx
                }
            }
            if last < text.endIndex { ranges.append(last..<text.endIndex) }
        }
        transcriptSentenceRanges = ranges
    }

    // Decide whether to use engine or standard player given global toggle and actual effect usage
    private func decidePlayerMode() -> MediaPlayerMode {
        // Prefer standard (AVAudioPlayer/AVPlayer). Switch to engine when effects are enabled
        // or when explicitly forced (e.g., for <0.5x speed support).
        if forceEngineForCurrentFile { return .effects }
        guard effectsEnabled else { return .standard }
        let s = EffectsSettingsStore.load()
        let usingEffects = s.eqEnabled || s.lowCutEnabled || s.reverbEnabled || s.compressorEnabled
        return usingEffects ? .effects : .standard
    }

    // MARK: - Chapters
    // True when the current file exposes any chapters, regardless of extension/format
    private var isChapteredBook: Bool { !chapters.isEmpty }

    /// Recover the server-relative `path` from an AVPlayer asset URL of form
    /// `https://[user:pass@]host/api/media/<percent-encoded-rel>`.
    nonisolated private static func remoteServerPath(from url: URL) -> String? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.user = nil
        comps.password = nil
        let path = comps.url?.path ?? ""
        let prefix = "/api/media/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }

    /// Keep only the chapters that belong to the file being played, rebased onto that
    /// file's own timeline.
    ///
    /// A single-file (`id3`) response carries no `filePath` and needs no filtering. A
    /// multi-file DAISY / chaptered response describes the whole book: every chapter
    /// names the sibling file it lives in, so applying those entries to the asset that
    /// happens to be playing would seek the wrong file. Keep only our own.
    ///
    /// Verified against the server (`GET /api/media/chapters`): a DAISY folder returns
    /// one chapter per file, each with a media-root-relative `filePath` and
    /// `startTime` 0 — i.e. file-scoped, not book-absolute. Asking for a member *file*
    /// returns `type: "id3"` with no chapters at all, which is why nothing misbehaves
    /// today. The rebase below (subtract the first surviving chapter's start) is
    /// therefore a no-op on current server output, and defends the case where a book
    /// puts several SMIL clips in one file with offsets carried from the book start.
    nonisolated private static func ownChapters(from remote: [RemoteChapter], matching serverPath: String) -> [Chapter] {
        let own = remote.filter { chapter in
            guard let filePath = chapter.filePath else { return true }
            return pathsMatch(filePath, serverPath)
        }
        guard own.contains(where: { $0.filePath != nil }) else {
            return own.map { Chapter(start: $0.startTime, title: $0.title) }
        }
        let sorted = own.sorted { $0.startTime < $1.startTime }
        let base = sorted.first?.startTime ?? 0
        return sorted.map { Chapter(start: max(0, $0.startTime - base), title: $0.title) }
    }

    /// Chapter file paths may be relative to the book folder while `serverPath` is
    /// relative to the media root (or vice versa), so accept a suffix match on a
    /// path-component boundary.
    nonisolated private static func pathsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = lhs.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let b = rhs.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if a == b { return true }
        return a.hasSuffix("/" + b) || b.hasSuffix("/" + a)
    }

    private func refreshChapters() {
        let url = currentURL
        // A remote book already carries every chapter of every file, so the current
        // file's chapters are a filter away — no request, and correct for books that
        // put several chapters in one file (fileStartTime is the in-file offset).
        if isRemote, isChapteredFolder, !remoteBookChapters.isEmpty {
            let path = chapteredStoredPath(for: url)
            chapters = remoteBookChapters
                .filter { $0.filePath == path }
                .map { Chapter(start: $0.fileStartTime ?? 0, title: $0.title) }
                .sorted { $0.start < $1.start }
            return
        }
        // Remote audiobooks: fetch chapters via the server's parser instead of reading
        // bytes locally (ID3Chapters.extract uses FileHandle and cannot work over HTTP).
        if isRemote, let client = remoteAPIClient {
            Task.detached(priority: .userInitiated) {
                guard let serverPath = Self.remoteServerPath(from: url) else { return }
                do {
                    let response = try await client.chapters(path: serverPath)
                    let mapped = Self.ownChapters(from: response.chapters, matching: serverPath)
                    await MainActor.run {
                        if self.currentURL == url {
                            self.chapters = mapped.sorted { $0.start < $1.start }
                        }
                    }
                } catch {
                    await MainActor.run {
                        if self.currentURL == url { self.chapters = [] }
                    }
                }
            }
            return
        }
        Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: url)
            // Debug: available locales
            if let locales = try? await asset.load(.availableChapterLocales) {
                let codes = locales.map { $0.identifier }.joined(separator: ", ")
                print("[Chapters] availableChapterLocales for \(url.lastPathComponent): [\(codes)]")
            } else {
                print("[Chapters] availableChapterLocales load failed for \(url.lastPathComponent)")
            }

            var groups: [AVTimedMetadataGroup] = []
            var source = "preferred"
            do {
                let preferred = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)
                groups = preferred
                if groups.isEmpty {
                    // Fallback to undetermined language tag often used in audiobooks
                    let und = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ["und"])
                    groups = und
                    source = "und"
                }
                if groups.isEmpty {
                    // Some m4b files tag the chapter text track with a non-matching language
                    // (e.g. "mis" for Miscellaneous). bestMatchingPreferredLanguages won't fall
                    // back to those automatically, so pass whatever the asset actually advertises.
                    if let actual = try? await asset.load(.availableChapterLocales), !actual.isEmpty {
                        let ids = actual.map { $0.identifier }
                        let matched = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: ids)
                        if !matched.isEmpty {
                            groups = matched
                            source = "available(\(ids.joined(separator: ",")))"
                        }
                    }
                }
                if groups.isEmpty {
                    // Last resort: ask with no preferences
                    let any = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: [])
                    groups = any
                    source = "any"
                }
            } catch {
                await MainActor.run {
                    if self.currentURL == url { self.chapters = [] }
                }
                return
            }
            // Legacy fallback: use older API if async groups are still empty
            if groups.isEmpty {
                if let legacy = try? await asset.loadChapterMetadataGroups(withTitleLocale: Locale(identifier: "und"), containingItemsWithCommonKeys: [.commonKeyTitle]), !legacy.isEmpty {
                    groups = legacy; source = "legacy"
                }
            }
            if groups.isEmpty {
                // Deep debug: scan metadata formats for any chapter-like items
                if let formats = try? await asset.load(.availableMetadataFormats) {
                    print("[Chapters] availableMetadataFormats: \(formats)")
                    for fmt in formats {
                        if let items = try? await asset.loadMetadata(for: fmt), !items.isEmpty {
                            print("[Chapters][fmt=\(fmt.rawValue)] count=\(items.count)")
                            for (idx, it) in items.enumerated() {
                                let s = (try? await it.load(.stringValue)) ?? nil
                                let label = s ?? "<no-string>"
                                print("[Chapters][fmt=\(fmt.rawValue)][\(idx)] value=\(label)")
                            }
                            let qt = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.quickTimeUserDataKeyChapter, keySpace: .quickTimeUserData)
                            if !qt.isEmpty { print("[Chapters] quickTimeUserDataKeyChapter found: \(qt.count)") }
                        }
                    }
                }
            }
            print("[Chapters] groups=\(groups.count) source=\(source) for \(url.lastPathComponent)")
            var list: [Chapter] = []
            list.reserveCapacity(groups.count)
            for g in groups {
                let start = CMTimeGetSeconds(g.timeRange.start)
                var title: String? = nil
                if let titleItem = AVMetadataItem.metadataItems(from: g.items, withKey: AVMetadataKey.commonKeyTitle, keySpace: .common).first {
                    do {
                        let t: String? = try await titleItem.load(.stringValue)
                        title = t
                    } catch { }
                }
                if title == nil || title?.isEmpty == true {
                    for item in g.items {
                        do {
                            if let s: String = try await item.load(.stringValue), !s.isEmpty {
                                title = s
                                break
                            }
                        } catch { }
                    }
                }
                print("[Chapters] chapter start=\(String(format: "%.3f", start)) title=\(title ?? "<none>")")
                list.append(Chapter(start: start, title: title))
            }
            // If still empty and MP3, try ID3v2 CHAP parsing
            if list.isEmpty, url.pathExtension.lowercased() == "mp3" {
                let id3 = ID3Chapters.extract(from: url)
                if !id3.isEmpty {
                    print("[Chapters] ID3 CHAP found: \(id3.count)")
                    list = id3.map { Chapter(start: $0.start, title: $0.title) }
                }
            }
            await MainActor.run {
                if self.currentURL == url {
                    self.chapters = list.sorted { $0.start < $1.start }
                }
            }
        }
    }
}

// MARK: - Sleep Timer Button

private struct SleepTimerButton: View {
    @ObservedObject var sleepTimer: SleepTimerService
    let isPlaying: Bool

    var body: some View {
        // When timer is active, single tap disables it
        // When timer is inactive, show menu to configure
        if sleepTimer.isActive {
            Button {
                sleepTimer.isEnabled = false
                sleepTimer.stopTimer()
                announceTimerDisabled()
            } label: {
                buttonLabel
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityValue(sleepTimer.formattedRemainingAccessibility)
            .accessibilityHint(NSLocalizedString("Toca para desactivar el temporizador", comment: "tap to disable timer"))
        } else {
            Menu {
                ForEach(SleepTimerService.durations, id: \.self) { seconds in
                    Button {
                        sleepTimer.selectedDurationSeconds = seconds
                        sleepTimer.isEnabled = true
                        // Start timer immediately if already playing
                        if isPlaying {
                            sleepTimer.resetAndStart()
                        }
                        announceTimerEnabled(seconds: seconds)
                    } label: {
                        HStack {
                            Text(durationLabel(seconds))
                            if sleepTimer.selectedDurationSeconds == seconds {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                buttonLabel
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabelText)
            .accessibilityHint(NSLocalizedString("Abrir menú de temporizador de sueño", comment: "sleep timer menu hint"))
        }
    }

    private var buttonLabel: some View {
        HStack(spacing: 6) {
            Image(systemName: sleepTimer.isActive ? "moon.fill" : "moon")
                .foregroundStyle(sleepTimer.isActive ? .orange : .primary)

            if sleepTimer.isActive && sleepTimer.remainingSeconds > 0 {
                Text(sleepTimer.formattedRemaining)
                    .monospacedDigit()
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(sleepTimer.isActive ? Color.orange.opacity(0.15) : Color.clear)
        )
    }

    /// Formats duration for display (handles both seconds and minutes)
    private func durationLabel(_ totalSeconds: Int) -> String {
        if totalSeconds < 60 {
            return String(format: NSLocalizedString("%d seg", comment: "seconds format"), totalSeconds)
        } else if totalSeconds < 3600 {
            return String(format: NSLocalizedString("%d min", comment: "minutes format"), totalSeconds / 60)
        } else {
            return String(format: NSLocalizedString("%d hora", comment: "hour format"), totalSeconds / 3600)
        }
    }

    private var accessibilityLabelText: String {
        if sleepTimer.isActive {
            return NSLocalizedString("Temporizador de sueño", comment: "sleep timer")
        } else {
            return NSLocalizedString("Temporizador de sueño desactivado", comment: "sleep timer off")
        }
    }

    private func announceTimerEnabled(seconds: Int) {
        Haptics.shared.confirm()
        let duration = durationLabel(seconds)
        let message = String(format: NSLocalizedString("Temporizador de sueño activado, %@", comment: "timer enabled announcement"), duration)
        AccessibilityNotification.Announcement(message).post()
    }

    private func announceTimerDisabled() {
        Haptics.shared.pauseSoftPulse()
        AccessibilityNotification.Announcement(NSLocalizedString("Temporizador de sueño desactivado", comment: "timer disabled announcement")).post()
    }
}

#Preview {
    FilePlaybackView(fileURL: URL(fileURLWithPath: "/tmp/example.mp3"))
}
