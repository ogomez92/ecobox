import SwiftUI

extension MediaExplorer {
    enum SortOption: String, CaseIterable {
        case name = "Name A-Z"
        case duration = "Duration"
        case recentlyPlayed = "Recently Played"
    }

    @MainActor
    @Observable
    class ViewModel {
        private let fs = FileSystemService()
        private let fileManager: FileManager = .default
        private let metadataService: SwiftDataMetadataService? = try? SwiftDataMetadataService()

        let rootURL: URL
        var currentURL: URL
        var items: [FileSystemEntry] = []
        var allItems: [FileSystemEntry] = []
        var errorMessage: String?
        var usedBytes: Int64 = 0
        var freeBytes: Int64 = 0
        var searchText: String = ""
        /// True from the moment a search term changes until the recursive walk for it
        /// has answered — lets the view say "searching" instead of "no results".
        private(set) var isSearching = false
        /// Matches of the last completed recursive walk, and the words it was run for.
        /// `searchResultsWords` is nil'd when the library changes so the walk re-runs.
        private var searchResults: [FileSystemEntry]?
        private var searchResultsWords: [String]?
        @ObservationIgnored private var searchTask: Task<Void, Never>?
        var metadataCache: [URL: MediaMetadata] = [:]

        /// When each path (file *or* folder) was last opened, keyed by absolute
        /// standardized path — the value behind the "recently played" sort. Built by
        /// `loadLastPlayed()` from every source that knows about plays: per-file
        /// metadata, chaptered-book and TTS-book metadata, and the Recents log
        /// (which also covers radio). Nil until first needed.
        private var lastPlayedByPath: [String: Date]?
        private var lastPlayedLoadInFlight = false

        // Use AppStorage to persist sort option across folder navigation
        @ObservationIgnored
        @AppStorage("sortOption") private var sortOptionRawValue: String = SortOption.name.rawValue

        var sortOption: SortOption {
            get { SortOption(rawValue: sortOptionRawValue) ?? .name }
            set { sortOptionRawValue = newValue.rawValue }
        }

        init(rootURL: URL, initialURL: URL? = nil) {
            self.rootURL = rootURL
            self.currentURL = initialURL ?? rootURL
        }

        func load() {
            do {
                errorMessage = nil
                allItems = try fs.listDirectory(at: currentURL)
                // Files may have come or gone: keep showing the old matches, but redo the walk.
                searchResultsWords = nil
                usedBytes = try fs.directorySizeBytes(at: rootURL)
                freeBytes = Self.queryFreeBytes(at: rootURL)

                // Apply initial sort before loading metadata
                applyFiltersAndSort()

                // A play elsewhere (the player screen we just came back from) changes
                // the "recently played" order, so the map is rebuilt on every load.
                lastPlayedByPath = nil

                Task {
                    await loadMetadata()
                    // Re-sort after metadata is loaded (important for duration/recently played sorting)
                    applyFiltersAndSort()
                }
            } catch {
                items = []
                allItems = []
                errorMessage = error.localizedDescription
                usedBytes = 0
                freeBytes = 0
            }
        }

        /// The search term as lowercased, accent-folded words; empty = not searching.
        /// A name matches when it contains every word.
        private var searchWords: [String] {
            Self.fold(searchText).split(whereSeparator: \.isWhitespace).map(String.init)
        }

        /// Whether the list is showing search results rather than the folder's contents.
        var isSearchActive: Bool { !searchWords.isEmpty }

        private static func fold(_ s: String) -> String {
            s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        }

        private static func matches(_ entry: FileSystemEntry, _ words: [String]) -> Bool {
            let name = fold(entry.name)
            return words.allSatisfy { name.contains($0) }
        }

        func applyFiltersAndSort() {
            let words = searchWords
            if words.isEmpty {
                searchTask?.cancel()
                searchTask = nil
                searchResults = nil
                searchResultsWords = nil
                isSearching = false
                items = sortItems(allItems)
            } else if let results = searchResults, searchResultsWords == words {
                // Same term (a re-sort, or metadata landed): nothing new to look for.
                items = sortItems(results)
            } else {
                // Answer at once from what is already in memory — this folder plus the
                // previous matches — then walk the sub-folders once typing settles. The
                // walk and the metadata it loads used to run on every keystroke, and a
                // slow one for an older term could land last and replace the list.
                var seen = Set<URL>()
                let pool = (allItems + (searchResults ?? [])).filter { seen.insert($0.url).inserted }
                items = sortItems(pool.filter { Self.matches($0, words) })
                scheduleSearch(words: words)
            }

            // "Recently played" needs the last-played map; build it once per load and
            // re-sort when it lands.
            if sortOption == .recentlyPlayed, lastPlayedByPath == nil, !lastPlayedLoadInFlight {
                lastPlayedLoadInFlight = true
                Task {
                    await loadLastPlayed()
                    lastPlayedLoadInFlight = false
                    applyFiltersAndSort()
                }
            }
        }

        private func scheduleSearch(words: [String]) {
            searchTask?.cancel()
            isSearching = true
            searchTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { return }
                var results: [FileSystemEntry] = []
                self.searchInDirectory(self.currentURL, searchWords: words, results: &results)
                self.searchResults = results
                self.searchResultsWords = words
                self.isSearching = false
                self.items = self.sortItems(results)
                // Durations / last-played of matches in sub-folders, for the sort.
                await self.loadMetadataForEntries(results)
                guard !Task.isCancelled, self.searchResultsWords == words else { return }
                self.items = self.sortItems(results)
            }
        }

        // MARK: - Last played

        /// Build `lastPlayedByPath` from every table that knows about plays, keeping
        /// the newest date per path — the local twin of the server's `lastPlayed.ts`.
        private func loadLastPlayed() async {
            var map: [String: Date] = [:]
            func bump(_ path: String, _ date: Date?) {
                guard let date else { return }
                if let existing = map[path], existing >= date { return }
                map[path] = date
            }
            if let service = metadataService {
                for meta in (try? await service.fetchAllMetadata()) ?? [] {
                    bump(meta.fileURL.standardizedFileURL.path, meta.lastPlayedDate)
                }
                for book in (try? await service.fetchAllChapteredMetadata()) ?? [] {
                    bump(book.folderPath, book.updatedAt)
                }
                for book in (try? await service.fetchAllBookMetadata()) ?? [] {
                    bump(book.folderPath, book.updatedAt)
                }
            }
            for (path, date) in RecentFilesStore.shared.accessDatesByAbsolutePath() {
                bump(path, date)
            }
            lastPlayedByPath = map
        }

        /// When `entry` was last opened: its own row, or — for a directory — the newest
        /// thing played anywhere inside it. Browsing is never recorded, but the folder
        /// you were last in is the one you last played from, which is what "recent"
        /// means to someone looking for where they left off.
        func lastPlayed(for entry: FileSystemEntry) -> Date? {
            guard let map = lastPlayedByPath else {
                return metadataCache[entry.url]?.lastPlayedDate
            }
            let path = entry.url.standardizedFileURL.path
            var best = map[path]
            if entry.isDirectory {
                let prefix = path.hasSuffix("/") ? path : path + "/"
                for (candidate, date) in map where candidate.hasPrefix(prefix) {
                    if best == nil || date > best! { best = date }
                }
            }
            return best
        }

        private func searchInDirectory(_ directory: URL, searchWords: [String], results: inout [FileSystemEntry]) {
            guard let items = try? fs.listDirectory(at: directory) else { return }

            for entry in items {
                if Self.matches(entry, searchWords) {
                    results.append(entry)
                }

                // Recursively search in subdirectories, but treat book folders as opaque
                // units (like DAISY/chaptered) so their internal book.md/book.chunks.json
                // never surface as search results. `kind` is already classified by
                // listDirectory, so this costs no extra disk hit.
                if entry.isDirectory && entry.kind != .bookFolder {
                    searchInDirectory(entry.url, searchWords: searchWords, results: &results)
                }
            }
        }

        private func sortItems(_ items: [FileSystemEntry]) -> [FileSystemEntry] {
            func byName(_ a: FileSystemEntry, _ b: FileSystemEntry) -> Bool {
                a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
            func dirsFirstThenName(_ a: FileSystemEntry, _ b: FileSystemEntry) -> Bool {
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return byName(a, b)
            }

            switch sortOption {
            case .recentlyPlayed:
                // One timeline for folders and files: a folder is as recent as the newest
                // thing played inside it, so the season you were in the middle of sits
                // next to the file you played after it. Never-played entries go last
                // regardless, then directories first, then name.
                let dated = Dictionary(uniqueKeysWithValues: items.map { ($0.url, lastPlayed(for: $0)) })
                return items.sorted { a, b in
                    switch (dated[a.url] ?? nil, dated[b.url] ?? nil) {
                    case let (da?, db?):
                        if da != db { return da > db }
                        return dirsFirstThenName(a, b)
                    case (.some, .none): return true
                    case (.none, .some): return false
                    case (.none, .none): return dirsFirstThenName(a, b)
                    }
                }
            case .name:
                return items.sorted(by: dirsFirstThenName)
            case .duration:
                return items.sorted { a, b in
                    if a.isDirectory != b.isDirectory { return a.isDirectory }
                    if a.isDirectory { return byName(a, b) }
                    let aDuration = metadataCache[a.url]?.duration ?? 0
                    let bDuration = metadataCache[b.url]?.duration ?? 0
                    // Longest first; equal durations fall back to name.
                    if aDuration != bDuration { return aDuration > bDuration }
                    return byName(a, b)
                }
            }
        }

        private func loadMetadata() async {
            await loadMetadataForEntries(allItems)
        }

        private func loadMetadataForEntries(_ entries: [FileSystemEntry]) async {
            guard let service = metadataService else { return }

            for entry in entries where !entry.isDirectory && isAudio(entry.url) {
                // A superseded search stops paying for durations nobody will see.
                if Task.isCancelled { return }
                // Skip if already cached
                if metadataCache[entry.url] != nil { continue }

                if let meta = try? await service.getMetadata(for: entry.url) {
                    metadataCache[entry.url] = meta
                } else {
                    // If no metadata exists, try to extract duration from the audio file
                    // This ensures duration sorting works even for unplayed files
                    if let duration = try? await AVAudioService().getDuration(for: entry.url) {
                        let baseline = MediaMetadata(
                            fileURL: entry.url,
                            lastPlayedPosition: 0,
                            duration: duration,
                            isFavorite: false,
                            updatedAt: .now,
                            lastPlayedDate: nil
                        )
                        metadataCache[entry.url] = baseline
                        // Optionally save to database for future use
                        try? await service.upsertMetadata(baseline)
                    }
                }
            }
        }

        private static func queryFreeBytes(at url: URL) -> Int64 {
            // Prefer volumeAvailableCapacityForImportantUsage
            if let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
               let cap = values.volumeAvailableCapacityForImportantUsage {
                return Int64(cap)
            }
            // Fallback to file system attributes
            if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: url.path),
               let free = attrs[.systemFreeSize] as? NSNumber {
                return free.int64Value
            }
            return 0
        }

        func delete(_ entry: FileSystemEntry) async {
            do {
                if entry.isDirectory {
                    // Check if this is a chaptered folder and delete its metadata
                    if ChapteredFolder.isChaptered(entry.url) {
                        try await metadataService?.deleteChapteredMetadata(for: entry.url)
                    }
                    // Book folder: drop its reading-position metadata.
                    if BookFolder.isBookFolder(entry.url) {
                        try await metadataService?.deleteBookMetadata(for: entry.url)
                    }

                    // remove metadata for any audio files in the directory tree
                    if let enumerator = fileManager.enumerator(
                        at: entry.url,
                        includingPropertiesForKeys: [.isDirectoryKey],
                        options: [.skipsHiddenFiles]
                    ) {
                        while let next = enumerator.nextObject() as? URL {
                            if isAudio(next) {
                                try await metadataService?.deleteMetadata(for: next)
                                // Also remove any transcript sidecar for this audio file
                                let tURL = next.deletingPathExtension().appendingPathExtension("transcript")
                                if fileManager.fileExists(atPath: tURL.path) {
                                    try? fileManager.removeItem(at: tURL)
                                }
                            }
                        }
                    }
                    try fileManager.removeItem(at: entry.url)
                } else {
                    if isAudio(entry.url) {
                        try await metadataService?.deleteMetadata(for: entry.url)
                        // Remove transcript sidecar if present
                        let tURL = entry.url.deletingPathExtension().appendingPathExtension("transcript")
                        if fileManager.fileExists(atPath: tURL.path) {
                            try? fileManager.removeItem(at: tURL)
                        }
                    }
                    try fileManager.removeItem(at: entry.url)
                }
                self.load()
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }

        private func isAudio(_ url: URL) -> Bool {
            let ext = url.pathExtension.lowercased()
            switch ext {
            case "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac": return true
            default: return false
            }
        }
    }
}
