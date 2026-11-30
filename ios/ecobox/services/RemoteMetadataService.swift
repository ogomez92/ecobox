import Foundation

/// MetadataServiceProvider implementation that talks to an Ecobox server over HTTP.
///
/// Single-file methods translate the player's asset URL (which has the form
/// `https://[user:pass@]host/api/media/<percent-encoded-rel-path>`) back to the server's
/// relative path, and call the corresponding REST endpoint.
///
/// Per-file bookmarks (markers) round-trip through `/api/bookmarks`; multi-file books (DAISY,
/// `.CHAPTERED` folders) use `/api/chaptered/*`, which stores a bookmark as a file plus an
/// offset in it — a bare time is ambiguous across a book's files.
final actor RemoteMetadataService: MetadataServiceProvider {
    private let client: RemoteAPIClient
    private let mediaPathPrefix: String

    /// - Parameters:
    ///   - client: an authenticated client against the same server.
    ///   - mediaPathPrefix: the URL path prefix that media URLs share, e.g. `"/api/media/"`.
    init(client: RemoteAPIClient, mediaPathPrefix: String = "/api/media/") {
        self.client = client
        self.mediaPathPrefix = mediaPathPrefix
    }

    // MARK: - Path translation

    /// Recover the server-relative `path` from an AVPlayer asset URL.
    /// Returns nil if the URL doesn't appear to be a `/api/media/...` URL on this server.
    private func serverPath(from url: URL) -> String? {
        // Strip any userinfo before pattern-matching
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.user = nil
        comps.password = nil
        guard let cleaned = comps.url else { return nil }

        let path = cleaned.path
        guard path.hasPrefix(mediaPathPrefix) else { return nil }
        let rel = String(path.dropFirst(mediaPathPrefix.count))
        // URLComponents.path is already percent-decoded, so return as-is.
        return rel
    }

    // MARK: - Single-file metadata

    func getMetadata(for url: URL) async throws -> MediaMetadata? {
        guard let path = serverPath(from: url) else { return nil }
        let server = try await client.getMetadata(path: path)
        let bookmarks = (try? await client.getBookmarks(path: path)) ?? []
        let bookmarkTimes = bookmarks.map { TimeInterval($0.time) }.sorted()
        guard let server else {
            if bookmarkTimes.isEmpty { return nil }
            return MediaMetadata(
                id: UUID(),
                fileURL: url,
                lastPlayedPosition: 0,
                duration: nil,
                isFavorite: false,
                updatedAt: .now,
                lastPlayedDate: nil,
                bookmarks: bookmarkTimes
            )
        }
        // Server always returns a record (defaults to zeros if missing); treat zero-position +
        // nil duration + nil lastPlayedDate + no bookmarks as "no metadata yet" so the caller's
        // existing "fall back to AVURLAsset duration" branch fires.
        let pos = server.lastPlayedPosition ?? 0
        let dur = server.duration
        let last = server.lastPlayedDate
        if pos == 0 && dur == nil && last == nil && bookmarkTimes.isEmpty {
            return nil
        }
        return MediaMetadata(
            id: UUID(),
            fileURL: url,
            lastPlayedPosition: pos,
            duration: dur,
            isFavorite: server.isFavorite ?? false,
            updatedAt: last ?? .now,
            lastPlayedDate: last,
            bookmarks: bookmarkTimes
        )
    }

    func upsertMetadata(_ metadata: MediaMetadata) async throws {
        guard let path = serverPath(from: metadata.fileURL) else {
            throw RemoteAPIError.unsupported
        }
        try await client.putMetadata(
            path: path,
            position: metadata.lastPlayedPosition,
            duration: metadata.duration,
            isFavorite: metadata.isFavorite
        )
    }

    func upsertMetadata(_ metadata: MediaMetadata, replaceBookmarks: Bool) async throws {
        try await upsertMetadata(metadata)
        guard replaceBookmarks, let path = serverPath(from: metadata.fileURL) else { return }

        // Diff incoming bookmark times against the server's current set so we only POST
        // additions and DELETE removals — bookmark rows have stable IDs we want to preserve.
        let existing = (try? await client.getBookmarks(path: path)) ?? []
        let incoming = metadata.bookmarks.map { TimeInterval($0) }
        let epsilon: TimeInterval = 0.5

        for remote in existing where !incoming.contains(where: { abs($0 - TimeInterval(remote.time)) < epsilon }) {
            try? await client.deleteBookmark(id: remote.id)
        }
        for time in incoming where !existing.contains(where: { abs(TimeInterval($0.time) - time) < epsilon }) {
            _ = try? await client.addBookmark(path: path, time: Double(time), label: nil)
        }
    }

    func deleteMetadata(for url: URL) async throws {
        // Not exposed by the server's metadata endpoint; v1 doesn't need it.
        throw RemoteAPIError.unsupported
    }

    // MARK: - Chaptered (DAISY books and .CHAPTERED folders)

    /// Chaptered paths are server-relative, exactly as `/api/chaptered/*` expects
    /// them: the folder comes in as its `/api/media/<folder>` URL, and the member
    /// files are stored the way the server named them in the book manifest.

    func getChapteredMetadata(for folderURL: URL) async throws
        -> (currentFilePath: String, currentFilePosition: TimeInterval, totalDuration: TimeInterval, updatedAt: Date)? {
        guard let folderPath = serverPath(from: folderURL) else { return nil }
        let saved = try await client.chapteredMetadata(path: folderPath)
        guard let currentFilePath = saved.currentFilePath else { return nil }
        return (currentFilePath,
                saved.currentFilePosition ?? 0,
                saved.totalDuration ?? 0,
                // The endpoint doesn't timestamp its rows; callers only compare
                // freshness against local state, which is absent when remote.
                .now)
    }

    func upsertChapteredMetadata(folderURL: URL,
                                 currentFilePath: String,
                                 currentFilePosition: TimeInterval,
                                 totalDuration: TimeInterval) async throws {
        guard let folderPath = serverPath(from: folderURL) else { throw RemoteAPIError.notFound }
        try await client.putChapteredMetadata(folderPath: folderPath,
                                              currentFilePath: currentFilePath,
                                              currentFilePosition: currentFilePosition,
                                              totalDuration: totalDuration > 0 ? totalDuration : nil)
    }

    func deleteChapteredMetadata(for folderURL: URL) async throws {
        // No delete endpoint; the row is harmless and gets overwritten on next play.
        throw RemoteAPIError.unsupported
    }

    func getChapteredBookmarks(for folderURL: URL) async throws -> [(filePath: String, time: TimeInterval)] {
        guard let folderPath = serverPath(from: folderURL) else { return [] }
        return try await client.chapteredBookmarks(path: folderPath)
            .map { (filePath: $0.filePath, time: TimeInterval($0.time)) }
    }

    func addChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws {
        guard let folderPath = serverPath(from: folderURL) else { throw RemoteAPIError.notFound }
        try await client.addChapteredBookmark(folderPath: folderPath,
                                              filePath: filePath,
                                              time: Double(time),
                                              label: nil)
    }

    func deleteChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws {
        guard let folderPath = serverPath(from: folderURL) else { throw RemoteAPIError.notFound }
        try await client.deleteChapteredBookmark(folderPath: folderPath,
                                                 filePath: filePath,
                                                 time: Double(time))
    }
}
