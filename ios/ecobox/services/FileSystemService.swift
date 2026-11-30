import Foundation

struct FileSystemService {
    private let fileManager: FileManager = .default

    var containerRoot: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    func listDirectory(at url: URL) throws -> [FileSystemEntry] {
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey]
        let contents = try fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsPackageDescendants]
        )

        let visible = contents.filter { item in
            // Hide hidden files unless the root itself is hidden (not expected)
            let values = try? item.resourceValues(forKeys: resourceKeys)
            // Hide internal transcript sidecar files from the list
            let isTranscript = item.pathExtension.lowercased() == "transcript"
            return (values?.isHidden ?? false) == false && !isTranscript
        }

        let entries: [FileSystemEntry] = visible.compactMap { item in
            let isDir = (try? item.resourceValues(forKeys: resourceKeys).isDirectory) ?? false
            return FileSystemEntry(url: item, isDirectory: isDir)
        }

        // Sort: directories first, then by localized name
        return entries.sorted { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory && !b.isDirectory }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    func directorySizeBytes(at url: URL) throws -> Int64 {
        var total: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isHiddenKey]
        guard let enumerator = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) else { return 0 }

        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }
            if values.isRegularFile == true {
                let size = (values.totalFileAllocatedSize ?? values.fileAllocatedSize) ?? 0
                total += Int64(size)
            }
        }
        return total
    }
}

// MARK: - Folder playback queue helper
/// Determines the next/previous playable file within the same folder.
/// Ordering matches the FileSystemService (localized, by name).
struct FolderPlaybackQueue {
    private let fs = FileSystemService()

    /// Supported audio file extensions (lowercased)
    private static let audioExtensions: Set<String> = [
        "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac"
    ]

    /// Returns the next audio URL in the same directory as `current`,
    /// according to the directory ordering. If none, returns nil.
    func next(after current: URL) -> URL? {
        guard let list = try? fs.listDirectory(at: current.deletingLastPathComponent()) else { return nil }
        let files = list.filter { !$0.isDirectory && Self.isAudio($0.url) }
        guard let idx = files.firstIndex(where: { $0.url.path == current.path }) else { return nil }
        let nextIdx = files.index(after: idx)
        return nextIdx < files.endIndex ? files[nextIdx].url : nil
    }

    /// Returns the previous audio URL in the same directory as `current`,
    /// according to the directory ordering. If none, returns nil.
    func previous(before current: URL) -> URL? {
        guard let list = try? fs.listDirectory(at: current.deletingLastPathComponent()) else { return nil }
        let files = list.filter { !$0.isDirectory && Self.isAudio($0.url) }
        guard let idx = files.firstIndex(where: { $0.url.path == current.path }), idx > files.startIndex else { return nil }
        let prevIdx = files.index(before: idx)
        return files[prevIdx].url
    }

    private static func isAudio(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return audioExtensions.contains(ext)
    }
}
