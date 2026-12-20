import Foundation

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
