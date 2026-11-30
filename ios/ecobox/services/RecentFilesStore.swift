import Foundation
import Observation

/// What a recently-opened path *is*, which decides both its icon and where it opens.
///
/// The raw values are the server's `RecentKind` strings (`src/lib/types/index.ts` in
/// the web app), so the same enum decodes `GET /api/recent` for the remote library
/// and is what `POST /api/recent` is fed when the iOS player records a remote play.
nonisolated enum RecentKind: String, Codable, Sendable, Hashable {
    case file
    case radio
    case chaptered
    case daisy
    case book
    case rawbook
    case folder

    /// Classify a local path the way the explorer would render it.
    @MainActor
    static func classify(url: URL, isDirectory: Bool) -> RecentKind {
        switch FileSystemEntry.classify(url: url, isDirectory: isDirectory) {
        case .folder: return .folder
        case .bookFolder: return .book
        case .chaptered: return ChapteredFolder.isDaisyBook(url) ? .daisy : .chaptered
        case .radio: return .radio
        case .rawBook: return .rawbook
        case .file: return .file
        }
    }

    /// Whether the kind opens in the audio player (as opposed to the reader or the browser).
    var opensInPlayer: Bool {
        switch self {
        case .file, .radio, .chaptered, .daisy: return true
        case .book, .rawbook, .folder: return false
        }
    }

    var systemImage: String {
        switch self {
        case .file: return "waveform"
        case .radio: return "dot.radiowaves.left.and.right"
        case .chaptered, .daisy: return "books.vertical"
        case .book: return "book.fill"
        case .rawbook: return "book.closed"
        case .folder: return "folder"
        }
    }

    /// Short type label for the row's accessibility text.
    var localizedLabel: String {
        switch self {
        case .file: return NSLocalizedString("Archivo de audio", comment: "recent kind: audio file")
        case .radio: return NSLocalizedString("Radio por Internet", comment: "internet radio label")
        case .chaptered: return NSLocalizedString("Libro por capítulos", comment: "chaptered book")
        case .daisy: return NSLocalizedString("Libro DAISY", comment: "recent kind: DAISY book")
        case .book: return NSLocalizedString("Libro", comment: "book")
        case .rawbook: return NSLocalizedString("Libro sin convertir", comment: "unconverted book")
        case .folder: return NSLocalizedString("Carpeta", comment: "folder")
        }
    }
}

/// One row of the local "recently opened" log. `relativePath` is relative to the
/// Documents folder (never absolute: the app's sandbox container path changes
/// between app updates, which would orphan every entry).
nonisolated struct RecentRecord: Codable, Sendable, Hashable, Identifiable {
    var relativePath: String
    var name: String
    var kind: RecentKind
    var accessedAt: Date

    var id: String { relativePath }
}

/// A recent entry resolved against the file system *now*: where it opens, and
/// whether the original path still exists. Mirrors the server's `RecentEntry.target`.
struct ResolvedRecentEntry: Identifiable, Hashable {
    let record: RecentRecord
    /// Whether `record.relativePath` itself still exists.
    let exists: Bool
    /// Nearest existing path (the original when `exists`), as an absolute URL.
    let targetURL: URL
    /// Kind of the target as it is on disk right now.
    let targetKind: RecentKind
    /// Display name of the target; empty when the target is the library root.
    let targetName: String

    var id: String { record.id }
}

/// The "recently opened" log behind the local Recents screen — the iOS twin of the
/// web app's `recent_files` table (`src/server/services/recentFiles.ts`).
///
/// Only playable / readable units are recorded (an audio file, a radio station, a
/// DAISY or `.CHAPTERED` folder, a converted book) — browsing a folder is not,
/// since the list answers "what was I listening to", not "where have I tapped".
/// Re-opening a path moves it to the top instead of adding a duplicate.
///
/// Rows are deliberately kept when the file disappears: `resolved()` falls back
/// to the nearest ancestor folder that still exists, so an entry never dead-ends.
///
/// Persisted as JSON in Library/Application Support — outside Documents so it
/// never shows up in the Files app or the web server's listing.
@MainActor
@Observable
final class RecentFilesStore {
    static let shared = RecentFilesStore()

    /// Cap on retained rows; the oldest fall off automatically.
    static let maxRecords = 100

    /// Newest first.
    private(set) var records: [RecentRecord] = []

    private let rootURL: URL
    private let fileURL: URL

    init(rootURL: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0],
         storageDirectory: URL? = nil) {
        self.rootURL = rootURL.standardizedFileURL
        let dir = storageDirectory
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("ecobox", isDirectory: true)
        self.fileURL = dir.appendingPathComponent("recent.json")
        load()
    }

    // MARK: - Recording

    /// Record that `url` was opened. Best-effort by design — the caller is a player
    /// or reader that must not fail because bookkeeping did.
    func record(url: URL, kind: RecentKind) {
        guard let rel = relativePath(for: url), !rel.isEmpty else { return }
        let name = (rel as NSString).lastPathComponent
        records.removeAll { $0.relativePath == rel }
        records.insert(RecentRecord(relativePath: rel, name: name, kind: kind, accessedAt: .now), at: 0)
        if records.count > Self.maxRecords {
            records.removeLast(records.count - Self.maxRecords)
        }
        save()
    }

    /// Drop one entry (swipe-to-remove in the Recents list).
    func remove(_ record: RecentRecord) {
        records.removeAll { $0.relativePath == record.relativePath }
        save()
    }

    func removeAll() {
        records = []
        save()
    }

    /// When `url` was last opened according to this log, or nil if never.
    func lastAccessed(url: URL) -> Date? {
        guard let rel = relativePath(for: url) else { return nil }
        return records.first { $0.relativePath == rel }?.accessedAt
    }

    /// Last-access dates keyed by *absolute* standardized path, for the explorer's
    /// "recently played" sort (merged there with the SwiftData timestamps).
    func accessDatesByAbsolutePath() -> [String: Date] {
        var map: [String: Date] = [:]
        for record in records {
            map[absoluteURL(for: record.relativePath).path] = record.accessedAt
        }
        return map
    }

    // MARK: - Resolution

    /// Every record resolved to a target that exists, newest first.
    ///
    /// Deleting `Show/Season 01/ep08.mp3` makes its entry open `Show/Season 01`;
    /// deleting that folder too makes it open `Show`; and with nothing left it
    /// opens the library root. The walk terminates at the root, which always
    /// exists, so the result is total.
    func resolved() -> [ResolvedRecentEntry] {
        records.map { resolve($0) }
    }

    func resolve(_ record: RecentRecord) -> ResolvedRecentEntry {
        var components = record.relativePath.split(separator: "/").map(String.init)
        var isOriginal = true
        let fm = FileManager.default
        while true {
            let rel = components.joined(separator: "/")
            let url = absoluteURL(for: rel)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                let kind: RecentKind = rel.isEmpty
                    ? .folder
                    : RecentKind.classify(url: url, isDirectory: isDir.boolValue)
                return ResolvedRecentEntry(
                    record: record,
                    exists: isOriginal,
                    targetURL: url,
                    targetKind: kind,
                    targetName: rel.isEmpty ? "" : (rel as NSString).lastPathComponent
                )
            }
            if components.isEmpty { break }
            components.removeLast()
            isOriginal = false
        }
        // The root itself was unreadable — home is still a valid place to land.
        return ResolvedRecentEntry(record: record, exists: false, targetURL: rootURL, targetKind: .folder, targetName: "")
    }

    // MARK: - Paths

    /// Parent folder of a record, relative to the root; empty for a top-level entry.
    static func parentPath(of relativePath: String) -> String {
        var parts = relativePath.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return "" }
        parts.removeLast()
        return parts.joined(separator: "/")
    }

    func absoluteURL(for relativePath: String) -> URL {
        guard !relativePath.isEmpty else { return rootURL }
        return rootURL.appendingPathComponent(relativePath)
    }

    /// `url` relative to the library root, or nil when it lives outside it.
    func relativePath(for url: URL) -> String? {
        let candidates = [
            (url.standardizedFileURL.path, rootURL.path),
            (url.standardizedFileURL.resolvingSymlinksInPath().path, rootURL.resolvingSymlinksInPath().path)
        ]
        for (path, root) in candidates {
            if path == root { return "" }
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if path.hasPrefix(prefix) {
                return String(path.dropFirst(prefix.count))
            }
        }
        return nil
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([RecentRecord].self, from: data) {
            records = decoded.sorted { $0.accessedAt > $1.accessedAt }
        }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(records) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // Best-effort: the list simply lasts for this launch.
        }
    }
}

/// Relative-time label shared by the Recents rows ("hace 3 min", "ayer"), falling
/// back to a short date past a week — the web app's `formatRelativeTime`.
nonisolated func formatRelativeAccessTime(_ date: Date, now: Date = .now) -> String {
    let diff = now.timeIntervalSince(date)
    if abs(diff) >= 7 * 24 * 3600 {
        return date.formatted(date: .abbreviated, time: .omitted)
    }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    formatter.dateTimeStyle = .named
    return formatter.localizedString(for: date, relativeTo: now)
}
