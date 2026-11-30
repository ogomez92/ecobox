import Foundation

/// One spoken unit of a converted book — a single sentence, or a heading line.
///
/// Mirrors the web app's `Chunk` (`src/lib/types/index.ts`) exactly so that
/// `book.chunks.json` round-trips between the iOS converter and the SvelteKit
/// server: a book converted on the phone can be uploaded and read on the web, and
/// vice versa. The JSON keys (`i`, `text`, `para`, `type`) must not change.
public nonisolated struct Chunk: Codable, Hashable, Identifiable, Sendable {
    /// Global, stable, zero-based index across the whole book (the position key).
    public let i: Int
    /// Plain spoken text (markdown stripped).
    public let text: String
    /// Source block index (heading or paragraph) — used for paragraph jumps and result labels.
    public let para: Int
    public let type: ChunkType

    public var id: Int { i }

    public init(i: Int, text: String, para: Int, type: ChunkType) {
        self.i = i
        self.text = text
        self.para = para
        self.type = type
    }
}

public nonisolated enum ChunkType: String, Codable, Sendable {
    case heading
    case paragraph
}

/// Payload stored in `book.chunks.json` (and returned by `GET /api/books/content`).
public nonisolated struct BookContent: Codable, Sendable {
    public let title: String
    public let locale: String
    public let chunks: [Chunk]

    public init(title: String, locale: String, chunks: [Chunk]) {
        self.title = title
        self.locale = locale
        self.chunks = chunks
    }
}

/// A bookmark within a book — a saved chunk (sentence) index with an optional label.
/// The chunk index is the position key (the TTS analogue of an audio bookmark's time).
public nonisolated struct BookBookmark: Codable, Hashable, Sendable, Identifiable {
    public let chunkIndex: Int
    public let label: String?

    public var id: Int { chunkIndex }

    public init(chunkIndex: Int, label: String? = nil) {
        self.chunkIndex = chunkIndex
        self.label = label
    }
}

/// Contents of the `.BOOK` marker file (JSON). Mirrors the server's `BookMarker`.
public nonisolated struct BookMarker: Codable, Sendable {
    public var verified: Bool
    public var sourceWords: Int
    public var mdWords: Int
    public var totalChunks: Int
    public var locale: String
    /// ISO-8601 timestamp string (kept as a string to match the server's `convertedAt`).
    public var convertedAt: String

    public init(verified: Bool, sourceWords: Int, mdWords: Int, totalChunks: Int, locale: String, convertedAt: String) {
        self.verified = verified
        self.sourceWords = sourceWords
        self.mdWords = mdWords
        self.totalChunks = totalChunks
        self.locale = locale
        self.convertedAt = convertedAt
    }
}
