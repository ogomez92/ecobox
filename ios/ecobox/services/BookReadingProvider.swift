import Foundation

/// Protocol over the book operations `BookReaderViewModel` performs, so the reader is
/// agnostic to where the book lives. Mirrors the `MetadataServiceProvider` seam: one
/// SwiftData-backed local implementation, one HTTP-backed remote implementation.
public protocol BookReadingProvider: Sendable {
    /// The chunk list + title + locale (`book.chunks.json` locally, `/api/books/content` remote).
    func loadContent() async throws -> BookContent
    /// Saved reading position as a chunk index (0 if none).
    func loadPosition() async -> Int
    /// Persist the current chunk index (best-effort; never throws to the caller).
    func savePosition(chunkIndex: Int, totalChunks: Int) async

    /// Bookmarks for this book (chunk-indexed). Best-effort; empty on failure.
    func loadBookmarks() async -> [BookBookmark]
    func addBookmark(chunkIndex: Int, label: String?) async
    func deleteBookmark(chunkIndex: Int) async

    /// Log that the book was opened, for the Recents list (local store or server log).
    /// Best-effort; never throws to the caller.
    func recordRecentAccess() async
}

/// Local books: read the folder's `book.chunks.json`; persist position in SwiftData.
public struct LocalBookReadingService: BookReadingProvider {
    let folderURL: URL
    let metadata: SwiftDataMetadataService?

    public init(folderURL: URL, metadata: SwiftDataMetadataService?) {
        self.folderURL = folderURL
        self.metadata = metadata
    }

    public func loadContent() async throws -> BookContent {
        let url = folderURL
        // Decode off the calling actor so a large chunk list never hitches the UI.
        return try await Task.detached(priority: .userInitiated) {
            try BookFolder.loadContent(url)
        }.value
    }

    public func loadPosition() async -> Int {
        guard let metadata else { return 0 }
        return ((try? await metadata.getBookPosition(for: folderURL)) ?? nil)?.currentChunkIndex ?? 0
    }

    public func savePosition(chunkIndex: Int, totalChunks: Int) async {
        try? await metadata?.upsertBookPosition(folderURL: folderURL, currentChunkIndex: chunkIndex, totalChunks: totalChunks)
    }

    public func loadBookmarks() async -> [BookBookmark] {
        guard let metadata else { return [] }
        let raw = (try? await metadata.getBookBookmarks(for: folderURL)) ?? []
        return raw.map { BookBookmark(chunkIndex: $0.chunkIndex, label: $0.label) }
    }

    public func addBookmark(chunkIndex: Int, label: String?) async {
        try? await metadata?.addBookBookmark(folderURL: folderURL, chunkIndex: chunkIndex, label: label)
    }

    public func deleteBookmark(chunkIndex: Int) async {
        try? await metadata?.deleteBookBookmark(folderURL: folderURL, chunkIndex: chunkIndex)
    }

    public func recordRecentAccess() async {
        let url = folderURL
        await MainActor.run { RecentFilesStore.shared.record(url: url, kind: .book) }
    }
}

/// Remote books: fetch chunks + position over the server's `/api/books/*` endpoints.
/// Internal (not `public`) because it references the internal `RemoteAPIClient`.
struct RemoteBookReadingService: BookReadingProvider {
    let client: RemoteAPIClient
    /// Server-relative path of the book folder.
    let path: String

    init(client: RemoteAPIClient, path: String) {
        self.client = client
        self.path = path
    }

    func loadContent() async throws -> BookContent {
        try await client.bookContent(path: path)
    }

    func loadPosition() async -> Int {
        (try? await client.bookMetadata(path: path))?.currentChunkIndex ?? 0
    }

    func savePosition(chunkIndex: Int, totalChunks: Int) async {
        try? await client.putBookMetadata(path: path, currentChunkIndex: chunkIndex, totalChunks: totalChunks)
    }

    func loadBookmarks() async -> [BookBookmark] {
        (try? await client.bookBookmarks(path: path)) ?? []
    }

    func addBookmark(chunkIndex: Int, label: String?) async {
        _ = try? await client.addBookBookmark(path: path, chunkIndex: chunkIndex, label: label)
    }

    func deleteBookmark(chunkIndex: Int) async {
        try? await client.deleteBookBookmark(path: path, chunkIndex: chunkIndex)
    }

    func recordRecentAccess() async {
        try? await client.recordRecent(path: path, kind: .book)
    }
}
