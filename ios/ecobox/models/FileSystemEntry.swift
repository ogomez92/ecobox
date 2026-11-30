import Foundation

public struct FileSystemEntry: Identifiable, Hashable {
    /// How a row should be rendered. Classified **once** when the directory is
    /// listed, so the explorer's row builders never re-stat the file system on
    /// every SwiftUI re-evaluation. The classifiers (`BookFolder.isBookFolder`,
    /// `ChapteredFolder.isChaptered`) hit disk — `isChaptered` in particular can
    /// enumerate the whole directory looking for DAISY markers — so doing this
    /// per visible row, per scroll frame, made large folders crawl.
    public enum Kind: Hashable {
        case folder        // plain directory
        case bookFolder    // directory carrying a `.BOOK` marker (TTS book)
        case chaptered     // `.CHAPTERED` folder or DAISY book
        case radio         // `.radio` stream file
        case rawBook       // unconverted `.epub` / `.docx` / `.txt` / `.pdf`
        case file          // plain audio / other file
    }

    public let url: URL
    public let isDirectory: Bool
    public let kind: Kind

    public var id: URL { url }
    public var name: String { url.lastPathComponent }

    public init(url: URL, isDirectory: Bool, kind: Kind? = nil) {
        self.url = url
        self.isDirectory = isDirectory
        self.kind = kind ?? Self.classify(url: url, isDirectory: isDirectory)
    }

    /// Resolve the render `Kind` by inspecting the file system. Call this once at
    /// list time, not per row render. Precedence matches the old inline checks:
    /// book folder before chaptered; radio before raw book.
    static func classify(url: URL, isDirectory: Bool) -> Kind {
        if isDirectory {
            if BookFolder.isBookFolder(url) { return .bookFolder }
            if ChapteredFolder.isChaptered(url) { return .chaptered }
            return .folder
        }
        if url.pathExtension.lowercased() == "radio" { return .radio }
        if BookChunker.isBookExtension(url.lastPathComponent) { return .rawBook }
        return .file
    }
}
