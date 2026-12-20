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
