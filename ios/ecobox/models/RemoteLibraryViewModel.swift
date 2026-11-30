import SwiftUI

@MainActor
@Observable
final class RemoteLibraryViewModel {
    let client: RemoteAPIClient
    var entries: [RemoteFileEntry] = []
    var filtered: [RemoteFileEntry] = []
    var currentPath: String = ""
    var searchText: String = ""
    var sortOption: MediaExplorer.SortOption
    var errorMessage: String?
    var isLoading: Bool = false

    /// True from the moment the search term changes until the recursive `/api/search`
    /// for it has answered (or failed) — it covers the debounce too, so the view never
    /// claims "no results" for a search that hasn't actually run yet.
    var isSearching: Bool = false
    /// Real match count of the last search (the server caps `results`), nil when not searching.
    var searchTotal: Int?
    /// Results of the last completed recursive search, replacing the local name filter.
    private var searchResults: [RemoteFileEntry]?
    /// The term `searchResults` answers; anything else on screen is a local stand-in.
    private var searchResultsTerm: String?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    @ObservationIgnored
    @AppStorage("sortOption") private var sortOptionRawValue: String = MediaExplorer.SortOption.name.rawValue

    init(client: RemoteAPIClient, currentPath: String = "") {
        self.client = client
        self.currentPath = currentPath
        self.sortOption = MediaExplorer.SortOption(rawValue: UserDefaults.standard.string(forKey: "sortOption") ?? "")
            ?? .name
    }

    /// Crumbs derived from the current path, e.g. "a/b/c" → [(a, "a"), (b, "a/b"), (c, "a/b/c")].
    var breadcrumbs: [(name: String, path: String)] {
        guard !currentPath.isEmpty else { return [] }
        var crumbs: [(String, String)] = []
        var acc = ""
        for component in currentPath.split(separator: "/") {
            acc = acc.isEmpty ? String(component) : acc + "/" + String(component)
            crumbs.append((String(component), acc))
        }
        return crumbs
    }

    /// Whether the list currently shows search results (local filter or server results).
    var isShowingSearch: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        errorMessage = nil
        do {
            let listing = try await client.list(path: currentPath)
            entries = listing.files
            // The server's contents may have changed: redo any search in progress.
            searchResultsTerm = nil
            applyFilter()
            // Reflect the server's view of unlock state so the UI stays in sync
            // (e.g. cookie expired/cleared elsewhere → server returns unlocked: false).
            if listing.unlocked == true {
                RemoteServerStore.shared.markUnlocked()
            } else if listing.unlocked == false {
                RemoteServerStore.shared.markLocked()
            }
        } catch let err as RemoteAPIError {
            entries = []
            filtered = []
            errorMessage = err.errorDescription ?? String(describing: err)
        } catch {
            entries = []
            filtered = []
            errorMessage = error.localizedDescription
        }
    }

    func delete(_ entry: RemoteFileEntry) async {
        do {
            try await client.delete(path: entry.path)
            entries.removeAll { $0.path == entry.path }
            searchResults?.removeAll { $0.path == entry.path }
            applyFilter()
            // Storage footer will be stale after a delete — refresh it.
            await RemoteServerStore.shared.refreshStorage(using: client)
        } catch let err as RemoteAPIError {
            errorMessage = err.errorDescription ?? String(describing: err)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Toggle server-side protection on an entry (requires the session to be unlocked).
    func toggleProtection(_ entry: RemoteFileEntry) async {
        do {
            _ = try await client.toggleProtection(path: entry.path)
            await load()
        } catch let err as RemoteAPIError {
            errorMessage = err.errorDescription ?? String(describing: err)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Same folding as the server's `foldForSearch`: case- and accent-insensitive.
    private static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// Re-derive `filtered` from the search text and sort. Typing filters what is
    /// already in memory at once, and — like the web app's Ctrl+F dialog — also asks
    /// the server for a recursive search below this folder; when that answers, its
    /// results (which include sub-folders) replace the local filter.
    func applyFilter() {
        let term = Self.fold(searchText.trimmingCharacters(in: .whitespacesAndNewlines))
        if term.isEmpty {
            searchTask?.cancel()
            searchTask = nil
            searchResults = nil
            searchResultsTerm = nil
            searchTotal = nil
            isSearching = false
            filtered = sortEntries(entries)
            return
        }
        if let results = searchResults, searchResultsTerm == term {
            // Same term (a re-sort, a delete, a reload): the server's answer stands.
            filtered = sortEntries(results)
            return
        }
        // The term changed. The previous term's results are not an answer to this one
        // (they used to stay on screen unfiltered, and for good if the request failed),
        // so narrow this folder plus those old matches by name until the server replies.
        var seen = Set<String>()
        let pool = (entries + (searchResults ?? [])).filter { seen.insert($0.path).inserted }
        filtered = sortEntries(pool.filter { Self.fold($0.name).contains(term) })
        searchTotal = nil
        scheduleSearch(term: term)
    }

    private func scheduleSearch(term: String) {
        searchTask?.cancel()
        isSearching = true
        let path = currentPath
        searchTask = Task { [weak self] in
            // Debounce: wait for the user to stop typing before hitting the server.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            // A cancelled task leaves the flag to whoever superseded it.
            defer { if !Task.isCancelled { self.isSearching = false } }
            do {
                let response = try await self.client.search(path: path, query: term)
                guard !Task.isCancelled else { return }
                // `/api/search` rows carry no duration / last-played / protection; this
                // folder's own listing does, so prefer its copy for the sort and badges.
                let known = Dictionary(self.entries.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                let results = response.results.map { known[$0.path] ?? $0 }
                self.searchResults = results
                self.searchResultsTerm = term
                self.searchTotal = response.total
                self.filtered = self.sortEntries(results)
            } catch {
                // The local name filter already on screen is the fallback.
            }
        }
    }

    func setSortOption(_ option: MediaExplorer.SortOption) {
        sortOption = option
        sortOptionRawValue = option.rawValue
        applyFilter()
    }

    /// Order entries. Directories come first, then the chosen field — except for
    /// "recently played", where a folder is as recent as the newest thing played
    /// inside it (the server computes `lastPlayedAt` that way), so folders and files
    /// interleave on one timeline. Never-played entries sort last, then by name.
    private func sortEntries(_ items: [RemoteFileEntry]) -> [RemoteFileEntry] {
        func byName(_ a: RemoteFileEntry, _ b: RemoteFileEntry) -> Bool {
            a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        func dirsFirstThenName(_ a: RemoteFileEntry, _ b: RemoteFileEntry) -> Bool {
            if a.isDirectory != b.isDirectory { return a.isDirectory }
            return byName(a, b)
        }

        switch sortOption {
        case .recentlyPlayed:
            return items.sorted { a, b in
                switch (a.lastPlayedDate, b.lastPlayedDate) {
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
                let ad = a.duration ?? 0
                let bd = b.duration ?? 0
                if ad != bd { return ad > bd }
                return byName(a, b)
            }
        }
    }
}
