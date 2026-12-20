import Foundation
import AVFoundation
import Observation
import SwiftUI

/// The TTS counterpart of the audio `FilePlaybackView` — a self-contained reader for a
/// converted book, the iOS port of the web app's `reader.svelte.ts`.
///
/// Engine is `AVSpeechSynthesizer`, not an `AVPlayer`. Position is a chunk (sentence)
/// index, not seconds; "seek" means speak a different sentence. The whole chunk list is
/// loaded once and play/pause/seek/find are in-memory. Unlike the web (Web Speech, no
/// background), this drives the lock screen via `NowPlayingManager` and keeps playing in
/// the background through the app's shared `.playback` audio session.
///
/// Quirks mirrored from the web reader:
///  - rate/voice cannot be retuned on a live utterance → re-speak the current sentence;
///  - "pause" = stop + remember index (a clean, index-stable pause);
///  - utterance identity guards against stale delegate callbacks.
@MainActor
@Observable
final class BookReaderViewModel: NSObject {
    /// UserDefaults key for the device-local chosen voice (voices differ per device).
    private static let voiceKey = "ecobox-tts-voice"
    /// UserDefaults key for the global default reading rate (shared with the slider).
    private static let rateKey = "ttsRate"
    private static let savePositionThrottle: TimeInterval = 5
    /// UserDefaults key for the "rewind on pause" setting (a `PauseRewind` raw value).
    nonisolated static let seekBackOnPauseKey = "bookSeekBackOnPause"

    /// How far a pause moves the position back, so resuming replays some context.
    /// The audio player's twin setting is in seconds; a book's position is a sentence.
    nonisolated enum PauseRewind: String, Sendable {
        case off, sentence, paragraph
    }

    // MARK: - Observable state
    private(set) var title = ""
    private(set) var locale = "en"
    private(set) var chunks: [Chunk] = []
    private(set) var currentChunkIndex = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    /// The word range currently being spoken within `currentChunk` (for highlight). nil when idle.
    private(set) var spokenRange: NSRange?

    var rate: Float = 1.0
    var voiceIdentifier: String?
    private(set) var voices: [AVSpeechSynthesisVoice] = []
    private(set) var bookmarks: [BookBookmark] = []

    // MARK: - Private
    private let provider: BookReadingProvider
    private let synthesizer = AVSpeechSynthesizer()
    /// The book utterance currently scheduled — identity guards delegate callbacks so
    /// preview/stale utterances never advance the position.
    private var bookUtterance: AVSpeechUtterance?
    private var lastSaveTime: Date?
    private var positionSavedForNavigation = false
    private var rateRestartTask: Task<Void, Never>?
    private var hasConfiguredNowPlaying = false
    private var sessionObserver: AudioSessionObserver?
    /// Set when a phone call / Siri / alarm cut the reading off, so it picks up again
    /// once the system says it may.
    private var resumeAfterInterruption = false

    init(provider: BookReadingProvider) {
        self.provider = provider
        super.init()
        self.rate = Self.clampRate(Float(UserDefaults.standard.double(forKey: Self.rateKey)))
        if UserDefaults.standard.object(forKey: Self.rateKey) == nil { self.rate = 1.0 }
        self.synthesizer.delegate = self
        // AVSpeechSynthesizer does none of this on its own: it neither reports an
        // interruption nor stops when the headphones are pulled out.
        self.sessionObserver = AudioSessionObserver(
            onInterruptionBegan: { [weak self] in
                guard let self, self.isPlaying else { return }
                self.haltSpeech()
                self.resumeAfterInterruption = true
            },
            onInterruptionEnded: { [weak self] shouldResume in
                guard let self else { return }
                let resume = self.resumeAfterInterruption && shouldResume
                self.resumeAfterInterruption = false
                if resume { self.play() }
            },
            onOutputDeviceLost: { [weak self] in
                guard let self else { return }
                self.resumeAfterInterruption = false
                if self.isPlaying { self.haltSpeech() }
            }
        )
    }

    // MARK: - Derived
    var totalChunks: Int { chunks.count }
    var currentChunk: Chunk? { chunks.indices.contains(currentChunkIndex) ? chunks[currentChunkIndex] : nil }
    var progress: Double {
        guard !chunks.isEmpty else { return 0 }
        return Double(currentChunkIndex + 1) / Double(chunks.count)
    }
    /// The nearest preceding heading — used as the "chapter title" readout.
    var currentHeading: String {
        guard !chunks.isEmpty else { return "" }
        var i = min(currentChunkIndex, chunks.count - 1)
        while i >= 0 {
            if chunks[i].type == .heading { return chunks[i].text }
            i -= 1
        }
        return ""
    }

    // MARK: - Loading

    func load() async {
        positionSavedForNavigation = false
        isLoading = true
        errorMessage = nil
        currentChunkIndex = 0
        isPlaying = false
        rate = Self.clampRate(Float(UserDefaults.standard.object(forKey: Self.rateKey) == nil ? 1.0 : UserDefaults.standard.double(forKey: Self.rateKey)))

        do {
            let content = try await provider.loadContent()
            title = content.title
            locale = content.locale.isEmpty ? "en" : content.locale
            chunks = content.chunks
            await provider.recordRecentAccess()
        } catch {
            errorMessage = NSLocalizedString("No se pudo cargar el libro", comment: "book load failed")
            isLoading = false
            return
        }

        // Restore saved position.
        let saved = await provider.loadPosition()
        if saved >= 0, saved < chunks.count { currentChunkIndex = saved }

        bookmarks = await provider.loadBookmarks()
        resolveVoices()
        isLoading = false
        configureNowPlaying()
        updateNowPlaying()
    }

    /// Populate the device voice list and resolve the saved/default voice for this locale.
    private func resolveVoices() {
        voices = AVSpeechSynthesisVoice.speechVoices()
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
        let saved = UserDefaults.standard.string(forKey: Self.voiceKey)
        if let saved, voices.contains(where: { $0.identifier == saved }) {
            voiceIdentifier = saved
        } else if voiceIdentifier == nil || !voices.contains(where: { $0.identifier == voiceIdentifier }) {
            let base = locale.lowercased()
            voiceIdentifier =
                voices.first(where: { $0.language.lowercased().hasPrefix(base) })?.identifier
                ?? voices.first(where: { $0.language.lowercased().hasPrefix(String(base.prefix(2))) })?.identifier
                ?? AVSpeechSynthesisVoice(language: nil)?.identifier
                ?? voices.first?.identifier
        }
    }

    // MARK: - Playback

    /// Speak the current chunk; the delegate chains to the next on natural completion.
    private func speakCurrent() {
        guard chunks.indices.contains(currentChunkIndex) else { isPlaying = false; return }
        activateAudioSession()
        synthesizer.stopSpeaking(at: .immediate) // clears any queued/preview utterance

        let chunk = chunks[currentChunkIndex]
        let utterance = AVSpeechUtterance(string: chunk.text)
        if let id = voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: locale)
        }
        utterance.rate = Self.utteranceRate(forUserRate: rate)

        bookUtterance = utterance
        isPlaying = true
        spokenRange = nil
        synthesizer.speak(utterance)
        updateNowPlaying()
    }

    func play() {
        guard !chunks.isEmpty else { return }
        errorMessage = nil
        resumeAfterInterruption = false
        #if os(watchOS)
        // Long-form audio on the watch has to wait for an output (the system may put up
        // its headphone picker), so speech starts once the session is really active.
        Task {
            if await WatchAudioSession.activate() { speakCurrent() }
        }
        #else
        speakCurrent()
        #endif
    }

    /// Stop speaking and keep the index. Shared by the user's pause and by the system
    /// cutting playback off (interruption, headphones removed).
    private func haltSpeech() {
        isPlaying = false
        bookUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        spokenRange = nil
        updateNowPlaying()
        savePosition()
    }

    /// Pause = stop + keep the index (index-stable; AVSpeech can't retune a live utterance anyway).
    func pause() {
        resumeAfterInterruption = false
        let wasPlaying = isPlaying
        // Auto-create a bookmark at the current sentence if the setting is enabled —
        // before the rewind below, so it marks where the user actually stopped.
        if UserDefaults.standard.bool(forKey: "createBookmarkOnPause") {
            addBookmarkAtCurrentIfNeeded()
        }
        // Only a pause that really stopped the reading rewinds; a second pause command
        // (lock screen, headset) must not walk further back each time.
        if wasPlaying { currentChunkIndex = indexAfterPauseRewind() }
        haltSpeech() // saves the (rewound) position
    }

    /// Where the "rewind on pause" setting leaves the position. Resuming always
    /// re-speaks the current sentence from its start, so "one sentence" means the one
    /// before it; "one paragraph" is the start of this paragraph, or of the previous
    /// one when the pause landed on a paragraph's first sentence.
    private func indexAfterPauseRewind() -> Int {
        let raw = UserDefaults.standard.string(forKey: Self.seekBackOnPauseKey) ?? ""
        guard let cur = currentChunk else { return currentChunkIndex }
        switch PauseRewind(rawValue: raw) ?? .off {
        case .off:
            return currentChunkIndex
        case .sentence:
            return max(0, currentChunkIndex - 1)
        case .paragraph:
            if let first = chunks.first(where: { $0.para == cur.para }), first.i < currentChunkIndex {
                return first.i
            }
            if let prev = chunks.last(where: { $0.para < cur.para }),
               let first = chunks.first(where: { $0.para == prev.para }) {
                return first.i
            }
            return 0
        }
    }

    func togglePlayPause() { isPlaying ? pause() : play() }

    /// Move to a chunk; resume reading from there if we were playing.
    func seekToChunk(_ index: Int, resume: Bool? = nil) {
        guard !chunks.isEmpty else { return }
        let shouldResume = resume ?? isPlaying
        currentChunkIndex = max(0, min(index, chunks.count - 1))
        if shouldResume {
            speakCurrent()
        } else {
            bookUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
            isPlaying = false
            spokenRange = nil
        }
        updateNowPlaying()
        savePosition()
    }

    func next() { seekToChunk(currentChunkIndex + 1) }
    func prev() { seekToChunk(currentChunkIndex - 1) }

    func nextParagraph() {
        guard let cur = currentChunk else { return }
        if let target = chunks.first(where: { $0.para > cur.para }) { seekToChunk(target.i) }
    }

    func prevParagraph() {
        guard let cur = currentChunk else { return }
        let firstOfCurrent = chunks.first(where: { $0.para == cur.para })
        // If we're past the first sentence of this paragraph, jump to its start first.
        if let first = firstOfCurrent, currentChunkIndex > first.i {
            seekToChunk(first.i)
            return
        }
        if let prev = chunks.last(where: { $0.para < cur.para }),
           let first = chunks.first(where: { $0.para == prev.para }) {
            seekToChunk(first.i)
        } else {
            seekToChunk(0)
        }
    }

    /// Jump to the next heading chunk (lands on the title itself).
    func nextHeading() {
        for i in (currentChunkIndex + 1)..<chunks.count where chunks[i].type == .heading {
            seekToChunk(i); return
        }
    }

    /// Jump to a heading. If inside a section, go to that heading first; if already on it,
    /// go to the previous one (chapter-style).
    func prevHeading() {
        guard !chunks.isEmpty else { return }
        var curHeading = -1
        var i = min(currentChunkIndex, chunks.count - 1)
        while i >= 0 { if chunks[i].type == .heading { curHeading = i; break }; i -= 1 }
        if curHeading >= 0, curHeading < currentChunkIndex { seekToChunk(curHeading); return }
        let from = (curHeading >= 0 ? curHeading : currentChunkIndex) - 1
        var j = from
        while j >= 0 { if chunks[j].type == .heading { seekToChunk(j); return }; j -= 1 }
        seekToChunk(0)
    }

    // MARK: - Rate & voice

    func setRate(_ newRate: Float) {
        rate = Self.clampRate(newRate)
        UserDefaults.standard.set(Double(rate), forKey: Self.rateKey)
        // Debounce (the slider fires rapidly), then re-speak so the new rate is audible.
        rateRestartTask?.cancel()
        rateRestartTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.isPlaying { self.speakCurrent() } else { self.previewVoice() }
        }
    }

    func setVoice(_ identifier: String) {
        voiceIdentifier = identifier
        UserDefaults.standard.set(identifier, forKey: Self.voiceKey)
        if isPlaying { speakCurrent() } else { previewVoice() }
    }

    /// Distinct voice languages (BCP-47), sorted — used by the voice-selector language picker.
    var availableLanguages: [String] {
        Array(Set(voices.map { $0.language })).sorted()
    }

    /// Preview an arbitrary voice at the current rate, without changing the selection or
    /// play state. Used by the voice selector's swipe/rotor "preview" action.
    func preview(voiceIdentifier identifier: String) {
        activateAudioSession()
        bookUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: NSLocalizedString("Esta es la voz seleccionada.", comment: "voice preview sample"))
        if let voice = AVSpeechSynthesisVoice(identifier: identifier) { utterance.voice = voice }
        utterance.rate = Self.utteranceRate(forUserRate: rate)
        synthesizer.speak(utterance)
    }

    /// Speak a fixed preview sentence at the chosen voice + rate (does not read the book,
    /// move position, or change play state). Not tracked as `bookUtterance`, so its
    /// completion never advances the reader.
    private func previewVoice() {
        activateAudioSession()
        bookUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: NSLocalizedString("Esta es la voz seleccionada.", comment: "voice preview sample"))
        if let id = voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            utterance.voice = voice
        }
        utterance.rate = Self.utteranceRate(forUserRate: rate)
        synthesizer.speak(utterance)
    }

    // MARK: - Find in book

    func find(_ query: String) -> (results: [Chunk], total: Int) {
        let q = Self.fold(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !q.isEmpty else { return ([], 0) }
        let matches = chunks.filter { Self.fold($0.text).contains(q) }
        return (Array(matches.prefix(100)), matches.count)
    }

    /// Case- and accent-insensitive folding for find/highlight.
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    // MARK: - Bookmarks

    var isCurrentChunkBookmarked: Bool {
        bookmarks.contains { $0.chunkIndex == currentChunkIndex }
    }

    /// Bookmark the current sentence, or remove it if it's already bookmarked.
    func toggleBookmarkAtCurrent() {
        let index = currentChunkIndex
        if bookmarks.contains(where: { $0.chunkIndex == index }) {
            bookmarks.removeAll { $0.chunkIndex == index }
            Task { await provider.deleteBookmark(chunkIndex: index); await reloadBookmarks() }
            AccessibilityNotification.Announcement(NSLocalizedString("Marcador eliminado", comment: "bookmark removed")).post()
        } else {
            bookmarks.append(BookBookmark(chunkIndex: index, label: nil))
            bookmarks.sort { $0.chunkIndex < $1.chunkIndex }
            Task { await provider.addBookmark(chunkIndex: index, label: nil); await reloadBookmarks() }
            AccessibilityNotification.Announcement(NSLocalizedString("Marcador añadido", comment: "bookmark added")).post()
        }
    }

    /// Add a bookmark at the current sentence unless one is already there (used by
    /// the "create bookmark on pause" setting — never toggles an existing one off).
    func addBookmarkAtCurrentIfNeeded() {
        let index = currentChunkIndex
        guard !bookmarks.contains(where: { $0.chunkIndex == index }) else { return }
        bookmarks.append(BookBookmark(chunkIndex: index, label: nil))
        bookmarks.sort { $0.chunkIndex < $1.chunkIndex }
        Task { await provider.addBookmark(chunkIndex: index, label: nil); await reloadBookmarks() }
        AccessibilityNotification.Announcement(NSLocalizedString("Marcador añadido", comment: "bookmark added")).post()
    }

    func removeBookmark(_ bookmark: BookBookmark) {
        bookmarks.removeAll { $0.chunkIndex == bookmark.chunkIndex }
        Task { await provider.deleteBookmark(chunkIndex: bookmark.chunkIndex); await reloadBookmarks() }
    }

    /// Text preview for a bookmark row — its label, else the bookmarked sentence.
    func previewText(for bookmark: BookBookmark) -> String {
        if let label = bookmark.label, !label.isEmpty { return label }
        if chunks.indices.contains(bookmark.chunkIndex) { return chunks[bookmark.chunkIndex].text }
        return ""
    }

    private func reloadBookmarks() async {
        bookmarks = await provider.loadBookmarks()
    }

    // MARK: - Position persistence

    func savePosition() {
        guard !positionSavedForNavigation else { return }
        let index = currentChunkIndex
        let total = chunks.count
        Task { await provider.savePosition(chunkIndex: index, totalChunks: total) }
    }

    private func throttledSavePosition() {
        guard !positionSavedForNavigation else { return }
        let now = Date()
        if let last = lastSaveTime, now.timeIntervalSince(last) < Self.savePositionThrottle { return }
        lastSaveTime = now
        savePosition()
    }

    /// Call from the view's onDisappear: stop speech, clear the lock screen, and flush position.
    func teardown() {
        let wasSaved = positionSavedForNavigation
        let index = currentChunkIndex
        let total = chunks.count
        positionSavedForNavigation = true
        resumeAfterInterruption = false
        bookUtterance = nil
        synthesizer.stopSpeaking(at: .immediate)
        isPlaying = false
        rateRestartTask?.cancel()
        NowPlayingManager.shared.clear()
        if !wasSaved {
            Task { await provider.savePosition(chunkIndex: index, totalChunks: total) }
        }
    }

    // MARK: - Now Playing / lock screen

    private func configureNowPlaying() {
        hasConfiguredNowPlaying = true
        NowPlayingManager.shared.configureBook(
            title: title,
            currentHeading: currentHeading,
            totalChunks: chunks.count,
            onPlay: { [weak self] in self?.play() },
            onPause: { [weak self] in self?.pause() },
            onNextChunk: { [weak self] in self?.next() },
            onPrevChunk: { [weak self] in self?.prev() },
            onNextHeading: { [weak self] in self?.nextHeading() },
            onPrevHeading: { [weak self] in self?.prevHeading() },
            onSeekToChunk: { [weak self] idx in self?.seekToChunk(idx) }
        )
    }

    private func updateNowPlaying() {
        guard hasConfiguredNowPlaying else { return }
        NowPlayingManager.shared.updateBook(
            chunkIndex: currentChunkIndex,
            currentHeading: currentHeading,
            isPlaying: isPlaying
        )
    }

    private func activateAudioSession() {
        #if !os(watchOS) // activated asynchronously in `play()`
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
    }

    // MARK: - Rate mapping

    static func clampRate(_ r: Float) -> Float {
        guard r.isFinite, r > 0 else { return 1.0 }
        return min(2.0, max(0.5, r))
    }

    /// Map the user-facing rate (0.5…2.0, 1.0 = normal) onto AVSpeechUtterance's rate scale,
    /// where `Default` ≈ normal speaking speed. Clamped to the platform min/max.
    static func utteranceRate(forUserRate userRate: Float) -> Float {
        let mapped = AVSpeechUtteranceDefaultSpeechRate * userRate
        return min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, mapped))
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension BookReaderViewModel: AVSpeechSynthesizerDelegate {
    // `AVSpeechUtterance` is not Sendable, so we pass a Sendable `ObjectIdentifier`
    // across the hop to MainActor and re-derive identity there (ignores preview/stale).
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.bookUtterance, ObjectIdentifier(current) == id else { return }
            if self.currentChunkIndex < self.chunks.count - 1 {
                self.currentChunkIndex += 1
                self.throttledSavePosition()
                self.speakCurrent()
            } else {
                self.isPlaying = false
                self.bookUtterance = nil
                self.spokenRange = nil
                self.updateNowPlaying()
                self.savePosition()
            }
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, let current = self.bookUtterance, ObjectIdentifier(current) == id else { return }
            self.spokenRange = characterRange
        }
    }
}
