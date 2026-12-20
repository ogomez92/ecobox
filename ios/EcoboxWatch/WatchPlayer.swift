import AVFoundation
import Observation
import SwiftUI

/// The one thing playing on the watch. Unlike the iPhone's player it outlives its screen:
/// lowering the wrist or going back to the library keeps the audio running.
///
/// Positions go through the same server endpoints as the iPhone app, at the same moments
/// (play, pause, seek, leaving the app) plus every 30 seconds while playing, because the
/// system may end a watch app at any time.
@Observable
final class WatchPlayer {
    static let shared = WatchPlayer()

    enum Source: Hashable, Codable {
        case remoteFile(path: String)
        /// A DAISY book or `.CHAPTERED` folder: several files, one position.
        case remoteBook(path: String)
        /// A converted text book, read aloud.
        case textBook(path: String)
        case phoneFile(path: String)

        var isRemote: Bool {
            if case .phoneFile = self { return false }
            return true
        }
    }

    struct Track: Hashable {
        var path: String
        var url: URL
        var duration: TimeInterval
    }

    struct Chapter: Identifiable, Hashable {
        var id: Int
        var title: String
        var track: Int
        var start: TimeInterval
    }

    struct Mark: Identifiable, Hashable {
        var track: Int
        var time: TimeInterval
        var id: String { "\(track)-\(time)" }
    }

    /// Everything `open` learns about an item before any audio is loaded.
    private struct Loaded {
        var title: String
        var tracks: [Track]
        var trackIndex = 0
        var position: TimeInterval = 0
        var chapters: [Chapter] = []
        var marks: [Mark] = []
        var isFavorite = false
    }

    /// A position on its way to the server.
    private struct Unsaved {
        var track: Track
        var position: TimeInterval
        var duration: TimeInterval
        var bookDuration: TimeInterval
        var isFavorite: Bool
    }

    // MARK: - State

    private(set) var source: Source?
    private(set) var title = ""
    private(set) var isLoading = false
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var errorMessage: String?
    private(set) var tracks: [Track] = []
    private(set) var trackIndex = 0
    private(set) var chapters: [Chapter] = []
    private(set) var marks: [Mark] = []
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var speed: Float = 1
    /// What the skip buttons jump by, chosen in the player and remembered. Headphone and
    /// Now Playing buttons follow the iPhone's "remote buttons" setting instead.
    var skipInterval: TimeInterval {
        didSet { UserDefaults.standard.set(skipInterval, forKey: Self.skipKey) }
    }
    /// Set instead of `player` while a text book is open.
    private(set) var reader: BookReaderViewModel?

    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    static let skipIntervals: [TimeInterval] = [1, 3, 5, 10, 15, 30, 60, 300, 600, 1800]
    private static let speedKey = "playbackSpeed"
    private static let skipKey = "watchSkipInterval"
    private static let autosaveInterval: TimeInterval = 30

    @ObservationIgnored private var player: AVPlayerMediaPlayer?
    @ObservationIgnored private var isFavorite = false
    @ObservationIgnored private var openID = 0
    /// Where a freshly opened track should be. Until the stream gets there, this is the
    /// position, so nothing saves the 0 the player reports while it is still loading.
    @ObservationIgnored private var pendingStart: TimeInterval?
    @ObservationIgnored private var ticksSinceStart = 0
    @ObservationIgnored private var lastAutosave = Date.distantPast
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var unsaved: [Source: Unsaved] = [:]
    @ObservationIgnored private var saver: Task<Void, Never>?

    private init() {
        let saved = UserDefaults.standard.float(forKey: Self.speedKey)
        speed = saved > 0 ? saved : 1
        let skip = UserDefaults.standard.double(forKey: Self.skipKey)
        skipInterval = Self.skipIntervals.contains(skip) ? skip : 30
    }

    // MARK: - Derived

    var canBookmark: Bool { player != nil && (source?.isRemote ?? false) }

    private var bookDuration: TimeInterval { tracks.reduce(0) { $0 + $1.duration } }

    var currentChapter: Chapter? {
        chapters.last { $0.track < trackIndex || ($0.track == trackIndex && $0.start <= position + 0.5) }
    }

    // MARK: - Opening

    /// Open an item and start it. Opening what is already open leaves it alone.
    func open(_ source: Source, title: String) async {
        if source == self.source, errorMessage == nil { return }
        close()
        openID += 1
        let id = openID
        self.source = source
        self.title = title
        isLoading = true
        defer { if id == openID { isLoading = false } }

        do {
            if case .textBook(let path) = source {
                let reader = BookReaderViewModel(provider: RemoteBookReadingService(client: try client(), path: path))
                await reader.load()
                guard id == openID else { return }
                if let message = reader.errorMessage {
                    errorMessage = message
                } else {
                    self.reader = reader
                    reader.play()
                }
                return
            }

            let loaded = try await load(source, title: title)
            guard id == openID else { return }
            self.title = loaded.title
            tracks = loaded.tracks
            chapters = loaded.chapters
            marks = loaded.marks
            isFavorite = loaded.isFavorite
            start(track: loaded.trackIndex, at: loaded.position)
            await play()
        } catch {
            guard id == openID else { return }
            errorMessage = error.localizedDescription
        }
    }

    private func client() throws -> RemoteAPIClient {
        guard let client = PhoneLink.shared.client else { throw RemoteAPIError.unauthorized }
        return client
    }

    private func load(_ source: Source, title: String) async throws -> Loaded {
        switch source {
        case .remoteFile(let path):
            let client = try client()
            guard let url = RemoteServerStore.shared.authedMediaURL(for: path) else { throw RemoteAPIError.notFound }
            async let chapters = try? client.chapters(path: path)
            async let bookmarks = try? client.getBookmarks(path: path)
            // Not optional: playing on after a failed read would overwrite the real
            // position with one near zero.
            let saved = try await client.getMetadata(path: path)
            Task { try? await client.recordRecent(path: path) }
            var loaded = Loaded(title: title, tracks: [Track(path: path, url: url, duration: saved?.duration ?? 0)])
            loaded.position = saved?.lastPlayedPosition ?? 0
            loaded.isFavorite = saved?.isFavorite ?? false
            loaded.chapters = (await chapters)?.chapters.sorted { $0.startTime < $1.startTime }.enumerated().map {
                Chapter(id: $0.offset, title: $0.element.title, track: 0, start: $0.element.startTime)
            } ?? []
            loaded.marks = (await bookmarks ?? []).map { Mark(track: 0, time: $0.time) }.sorted { $0.time < $1.time }
            return loaded

        case .remoteBook(let path):
            let client = try client()
            let book = try await client.chapteredBook(path: path)
            Task { try? await client.recordRecent(path: path) }
            let tracks = (book.files ?? []).compactMap { file in
                RemoteServerStore.shared.authedMediaURL(for: file.path).map {
                    Track(path: file.path, url: $0, duration: file.duration)
                }
            }
            guard !tracks.isEmpty else { throw RemoteAPIError.notFound }
            let indexes = Dictionary(tracks.enumerated().map { ($0.element.path, $0.offset) }, uniquingKeysWith: { a, _ in a })
            var loaded = Loaded(title: book.title ?? title, tracks: tracks)
            if let current = book.metadata?.currentFilePath, let index = indexes[current] {
                loaded.trackIndex = index
                loaded.position = book.metadata?.currentFilePosition ?? 0
            }
            loaded.chapters = (book.chapters ?? []).compactMap { chapter -> (String, Int, TimeInterval)? in
                guard let track = chapter.filePath.flatMap({ indexes[$0] }) else { return nil }
                return (chapter.title, track, chapter.fileStartTime ?? 0)
            }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            .enumerated().map { Chapter(id: $0.offset, title: $0.element.0, track: $0.element.1, start: $0.element.2) }
            if loaded.chapters.isEmpty {
                loaded.chapters = tracks.enumerated().map {
                    Chapter(id: $0.offset, title: ($0.element.path as NSString).lastPathComponent, track: $0.offset, start: 0)
                }
            }
            loaded.marks = (book.bookmarks ?? []).compactMap { mark in
                indexes[mark.filePath].map { Mark(track: $0, time: mark.time) }
            }
            .sorted { ($0.track, $0.time) < ($1.track, $1.time) }
            return loaded

        case .phoneFile(let path):
            guard let item = await PhoneLibrary.shared.latest(path) else { throw RemoteAPIError.notFound }
            var loaded = Loaded(title: item.name, tracks: [Track(path: path, url: item.url, duration: item.duration ?? 0)])
            loaded.position = item.position
            loaded.chapters = await Self.embeddedChapters(in: item.url)
            return loaded

        case .textBook:
            throw RemoteAPIError.unsupported // handled by `open`
        }
    }

    private static func embeddedChapters(in url: URL) async -> [Chapter] {
        if url.pathExtension.lowercased() == "mp3" {
            let found = await Task.detached { ID3Chapters.extract(from: url).map { ($0.start, $0.title) } }.value
            return found.enumerated().map {
                Chapter(id: $0.offset, title: $0.element.1 ?? fallbackTitle($0.offset), track: 0, start: $0.element.0)
            }
        }
        let asset = AVURLAsset(url: url)
        let languages = Locale.preferredLanguages + ["und"]
        let groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages)) ?? []
        var chapters: [Chapter] = []
        for (index, group) in groups.enumerated() {
            let item = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = try? await item?.load(.stringValue)
            chapters.append(Chapter(id: index, title: title ?? fallbackTitle(index), track: 0,
                                    start: group.timeRange.start.seconds))
        }
        return chapters
    }

    private static func fallbackTitle(_ index: Int) -> String {
        String(format: NSLocalizedString("Capítulo %d", comment: "numbered chapter"), index + 1)
    }

    /// Stop and forget the current item, saving where it was.
    func close() {
        openID += 1
        savePosition()
        ticker?.cancel()
        ticker = nil
        detachPlayer()
        reader?.teardown()
        reader = nil
        NowPlayingManager.shared.clear()
        source = nil
        title = ""
        errorMessage = nil
        isLoading = false
        isPlaying = false
        isBuffering = false
        tracks = []
        trackIndex = 0
        chapters = []
        marks = []
        position = 0
        duration = 0
        pendingStart = nil
    }

    func close(ifPlaying source: Source) {
        if self.source == source { close() }
    }

    func closeIfRemote() {
        if source?.isRemote == true { close() }
    }

    // MARK: - Tracks

    private func detachPlayer() {
        player?.onPlay = nil
        player?.onPause = nil
        player?.onSeek = nil
        player?.onFinished = nil
        player?.pause()
        player = nil
    }

    private func start(track index: Int, at time: TimeInterval) {
        detachPlayer()
        let track = tracks[index]
        trackIndex = index
        position = time
        duration = track.duration
        pendingStart = time > 0 ? time : nil
        ticksSinceStart = 0

        let item = MediaItem(filePath: track.url, speed: speed, currentPosition: time)
        let player = AVPlayerMediaPlayer(media: item, kind: track.url.isFileURL ? .audiobookLocal : .audiobookRemote)
        player.onPlay = { [weak self] in self?.playbackChanged(playing: true) }
        player.onPause = { [weak self] in self?.playbackChanged(playing: false) }
        player.onSeek = { [weak self] _ in self?.savePosition() }
        player.onFinished = { [weak self] in self?.trackFinished() }
        self.player = player
        configureNowPlaying()
    }

    private func move(to track: Int, at time: TimeInterval) {
        if track == trackIndex {
            seek(to: time)
            return
        }
        guard tracks.indices.contains(track) else { return }
        let wasPlaying = isPlaying
        start(track: track, at: time)
        if wasPlaying { player?.play() } else { savePosition() }
    }

    private func playbackChanged(playing: Bool) {
        isPlaying = playing
        refreshTime()
        if playing {
            errorMessage = nil
            startTicking()
        } else {
            ticker?.cancel()
            ticker = nil
            isBuffering = false
            if player?.failure != nil {
                errorMessage = NSLocalizedString("Contenido no compatible o no disponible.", comment: "unsupported media")
            }
        }
        updateNowPlaying()
        savePosition()
    }

    private func trackFinished() {
        if trackIndex + 1 < tracks.count {
            start(track: trackIndex + 1, at: 0)
            player?.play()
            return
        }
        isPlaying = false
        ticker?.cancel()
        ticker = nil
        // A finished file starts over next time; a finished book stays at its end. Both as
        // on the iPhone.
        if tracks.count == 1 {
            seek(to: 0)
        } else {
            position = duration
            savePosition()
        }
        updateNowPlaying()
    }

    // MARK: - Time

    private func startTicking() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    private func tick() {
        refreshTime()
        if let player, player.failure != nil {
            player.pause()
            return
        }
        updateNowPlaying()
        if pendingStart == nil, Date().timeIntervalSince(lastAutosave) >= Self.autosaveInterval { savePosition() }
    }

    private func refreshTime() {
        guard let player else { return }
        isBuffering = isPlaying && !player.isPlaying
        if player.duration > 0 {
            duration = player.duration
            tracks[trackIndex].duration = player.duration
        }
        let time = player.currentTime
        guard time.isFinite else { return }
        if let target = pendingStart {
            if abs(time - target) < 5 {
                pendingStart = nil
            } else {
                if player.isPlaying { ticksSinceStart += 1 }
                // The seek made before the stream was ready got lost: repeat it, then
                // accept whatever the player does.
                if ticksSinceStart == 2 { player.seek(to: target) }
                if ticksSinceStart > 8 { pendingStart = nil }
                return
            }
        }
        position = time
    }

    // MARK: - Controls

    func togglePlayPause() {
        if let reader {
            reader.togglePlayPause()
        } else if isPlaying {
            pause()
        } else {
            Task { await play() }
        }
    }

    func play() async {
        guard let player else { return }
        guard await WatchAudioSession.activate() else {
            errorMessage = NSLocalizedString("No hay ninguna salida de audio. Conecta unos auriculares y vuelve a intentarlo.", comment: "watch: no audio route chosen")
            return
        }
        // The item may have been closed or replaced while the output picker was up.
        guard player === self.player else { return }
        errorMessage = nil
        player.play()
    }

    func pause() {
        guard let player else { return }
        player.pause()
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "createBookmarkOnPause") { addBookmark() }
        let rewind = defaults.double(forKey: "seekBackOnPause")
        if rewind > 0 { seek(to: position - rewind) }
    }

    func seek(to time: TimeInterval) {
        guard let player else { return }
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        pendingStart = nil
        position = min(max(0, time), upper)
        player.seek(to: position)
        updateNowPlaying()
    }

    /// Skip by seconds, running over into the neighbouring files of a book.
    func skip(_ delta: TimeInterval) {
        let target = position + delta
        if target < 0, trackIndex > 0 {
            let previous = tracks[trackIndex - 1].duration
            move(to: trackIndex - 1, at: max(0, previous + target))
        } else if duration > 0, target >= duration, trackIndex + 1 < tracks.count {
            move(to: trackIndex + 1, at: target - duration)
        } else {
            seek(to: target)
        }
    }

    func go(to chapter: Chapter) { move(to: chapter.track, at: chapter.start) }
    func go(to mark: Mark) { move(to: mark.track, at: mark.time) }

    func nextChapter() {
        let next = chapters.first { $0.track > trackIndex || ($0.track == trackIndex && $0.start > position + 0.5) }
        if let next { go(to: next) }
    }

    /// Back to the start of this chapter, or to the one before when already near its start.
    func previousChapter() {
        guard let current = currentChapter, let index = chapters.firstIndex(of: current) else {
            seek(to: 0)
            return
        }
        let isNearStart = current.track == trackIndex && position - current.start <= 3
        go(to: isNearStart && index > 0 ? chapters[index - 1] : current)
    }

    func setSpeed(_ newSpeed: Float) {
        speed = newSpeed
        UserDefaults.standard.set(newSpeed, forKey: Self.speedKey)
        player?.setSpeed(newSpeed)
        updateNowPlaying()
    }

    // MARK: - Bookmarks

    func addBookmark() {
        guard canBookmark, let source, let client = PhoneLink.shared.client else { return }
        let mark = Mark(track: trackIndex, time: position)
        let track = tracks[trackIndex]
        Task {
            do {
                if case .remoteBook(let folder) = source {
                    try await client.addChapteredBookmark(folderPath: folder, filePath: track.path, time: mark.time)
                } else {
                    try await client.addBookmark(path: track.path, time: mark.time)
                }
                if source == self.source {
                    marks.append(mark)
                    marks.sort { ($0.track, $0.time) < ($1.track, $1.time) }
                }
                announce(NSLocalizedString("Marcador añadido", comment: "bookmark added"))
            } catch {
                announce(error.localizedDescription)
            }
        }
    }

    func delete(_ mark: Mark) {
        guard let source, let client = PhoneLink.shared.client, tracks.indices.contains(mark.track) else { return }
        let track = tracks[mark.track]
        marks.removeAll { $0 == mark }
        Task {
            do {
                if case .remoteBook(let folder) = source {
                    try await client.deleteChapteredBookmark(folderPath: folder, filePath: track.path, time: mark.time)
                } else {
                    try await client.deleteBookmark(path: track.path, time: mark.time)
                }
            } catch {
                if source == self.source { marks.append(mark) }
                announce(error.localizedDescription)
            }
        }
    }

    private func announce(_ message: String) {
        AccessibilityNotification.Announcement(message).post()
    }

    // MARK: - Saving

    func savePosition() {
        if let reader {
            reader.savePosition()
            return
        }
        guard let source, player != nil else { return }
        lastAutosave = Date()
        if case .phoneFile(let path) = source {
            PhoneLibrary.shared.save(path, position: position, duration: duration > 0 ? duration : nil)
            return
        }
        unsaved[source] = Unsaved(track: tracks[trackIndex], position: position, duration: duration,
                                  bookDuration: bookDuration, isFavorite: isFavorite)
        retryUnsavedPositions()
    }

    /// Send whatever has not reached the server yet, newest position per item, one request
    /// at a time so they cannot overtake each other. What fails waits for the next save.
    func retryUnsavedPositions() {
        guard saver == nil, !unsaved.isEmpty, let client = PhoneLink.shared.client else { return }
        let task = Task {
            while let (source, entry) = unsaved.first {
                unsaved[source] = nil
                do {
                    try await Self.send(entry, for: source, to: client)
                } catch {
                    if unsaved[source] == nil { unsaved[source] = entry }
                    break
                }
            }
            saver = nil
        }
        saver = task
        Self.keepAlive(until: task)
    }

    private static func send(_ entry: Unsaved, for source: Source, to client: RemoteAPIClient) async throws {
        if case .remoteBook(let folder) = source {
            try await client.putChapteredMetadata(folderPath: folder, currentFilePath: entry.track.path,
                                                  currentFilePosition: entry.position,
                                                  totalDuration: entry.bookDuration > 0 ? entry.bookDuration : nil)
        } else {
            try await client.putMetadata(path: entry.track.path, position: entry.position,
                                         duration: entry.duration > 0 ? entry.duration : nil,
                                         isFavorite: entry.isFavorite)
        }
    }

    /// A pause from the headphones often comes with the app in the background, where the
    /// system suspends it as soon as the audio stops. Hold it off until the save is out.
    nonisolated private static func keepAlive(until task: Task<Void, Never>) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "save-position") { expired in
            guard !expired else { return }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await task.value
                done.signal()
            }
            _ = done.wait(timeout: .now() + 20)
        }
    }

    // MARK: - Now Playing

    private func configureNowPlaying() {
        NowPlayingManager.shared.clear()
        NowPlayingManager.shared.configure(
            fileURL: tracks[trackIndex].url,
            title: title,
            duration: duration,
            onPlay: { [weak self] in Task { await self?.play() } },
            onPause: { [weak self] in self?.pause() },
            onSeekBy: { [weak self] in self?.skip($0) },
            onSeekTo: { [weak self] in self?.seek(to: $0) },
            onNextFile: { [weak self] in self?.nextChapter() },
            onPreviousFile: { [weak self] in self?.previousChapter() }
        )
    }

    private func updateNowPlaying() {
        NowPlayingManager.shared.update(elapsed: position, rate: isPlaying ? speed : 0, duration: duration)
    }
}
