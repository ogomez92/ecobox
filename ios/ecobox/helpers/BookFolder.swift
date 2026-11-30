import Foundation

/// Utilities for working with converted **book folders** — the TTS counterpart of
/// `ChapteredFolder`. A book folder is a directory containing a `.BOOK` marker plus
/// `book.md` and `book.chunks.json`, produced by `BookImportService` (local) or the
/// server's `bookConvert.ts` (remote). It is read aloud by `BookReaderViewModel`.
nonisolated enum BookFolder {
    /// Marker file written into a converted-book folder (JSON `BookMarker`).
    static let markerFileName = ".BOOK"
    static let chunksFileName = "book.chunks.json"
    static let markdownFileName = "book.md"

    /// True when the directory carries the `.BOOK` marker.
    static func isBookFolder(_ folderURL: URL) -> Bool {
        guard isDirectory(folderURL) else { return false }
        return FileManager.default.fileExists(atPath: folderURL.appendingPathComponent(markerFileName).path)
    }

    /// Read and parse the `.BOOK` marker, or nil if absent/unreadable.
    static func readMarker(_ folderURL: URL) -> BookMarker? {
        let url = folderURL.appendingPathComponent(markerFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BookMarker.self, from: data)
    }

    /// `verified` flag from the marker; defaults to true if the marker is legacy/unparsable.
    static func isVerified(_ folderURL: URL) -> Bool {
        readMarker(folderURL)?.verified ?? true
    }

    /// Read & decode the chunk list (`{ title, locale, chunks }`).
    static func loadContent(_ folderURL: URL) throws -> BookContent {
        let url = folderURL.appendingPathComponent(chunksFileName)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(BookContent.self, from: data)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}
