import Foundation
import ZIPFoundation

enum FileImportError: Error {
    case failedToCreateDestination
    case failedToOpenStream
}

struct FileImportService: @unchecked Sendable {
    nonisolated(unsafe) let fileManager: FileManager = .default
    private let metadataService: SwiftDataMetadataService?
    private let audioService: AudioService

    var documentsDirectory: URL {
        fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    init(metadataService: SwiftDataMetadataService? = nil, audioService: AudioService = AVAudioService()) {
        if let metadataService {
            self.metadataService = metadataService
        } else {
            self.metadataService = try? SwiftDataMetadataService()
        }
        self.audioService = audioService
    }

    func importItems(_ urls: [URL], destinationRoot: URL? = nil) async throws {
        for url in urls {
            try await importItem(url, destinationRoot: destinationRoot)
        }
    }

    struct Progress: Sendable {
        let total: Int
        let completed: Int
        let currentFileName: String?

        var fraction: Double {
            guard total > 0 else { return 0 }
            return Double(completed) / Double(total)
        }
    }

    /// Progress/cancellation-enabled import for multiple items.
    /// - Parameters:
    ///   - urls: Files or directories to import.
    ///   - destinationRoot: Optional destination folder; defaults to app Documents.
    ///   - onProgress: Callback invoked from a background context; callers must hop to MainActor for UI updates.
    func importItems(
        _ urls: [URL],
        destinationRoot: URL? = nil,
        onProgress: @escaping @Sendable (Progress) -> Void
    ) async throws {
        // Track all created files/folders for cleanup on cancellation
        var createdItems: [URL] = []

        do {
            try await performImport(urls, destinationRoot: destinationRoot, onProgress: onProgress, createdItems: &createdItems)
        } catch is CancellationError {
            // Clean up all files created during this import session
            await cleanupCreatedItems(createdItems)
            throw CancellationError()
        } catch {
            // For other errors, also clean up
            await cleanupCreatedItems(createdItems)
            throw error
        }
    }

    private func cleanupCreatedItems(_ items: [URL]) async {
        for item in items.reversed() {  // Delete in reverse order (files before directories)
            try? fileManager.removeItem(at: item)
        }
    }

    private func performImport(
        _ urls: [URL],
        destinationRoot: URL? = nil,
        onProgress: @escaping @Sendable (Progress) -> Void,
        createdItems: inout [URL]
    ) async throws {
        // Manage security-scoped access for all provided URLs
        let scoped: [(URL, Bool)] = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        defer {
            for (u, ok) in scoped where ok { u.stopAccessingSecurityScopedResource() }
        }

        let destRoot = destinationRoot ?? documentsDirectory

        // Plan files to copy (preserving relative paths for directories).
        struct Planned: Sendable { let src: URL; let baseDest: URL; let isAudio: Bool }
        var planned: [Planned] = []

        for url in urls {
            try Task.checkCancellation()
            var isDirectory: ObjCBool = false
            fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
            if isDirectory.boolValue || url.hasDirectoryPath {
                let rootName = url.lastPathComponent
                let destBase = destRoot.appendingPathComponent(rootName, isDirectory: true)
                try fileManager.createDirectory(at: destBase, withIntermediateDirectories: true)
                createdItems.append(destBase)  // Track created directory

                guard let enumerator = fileManager.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles, .producesRelativePathURLs]
                ) else { continue }

                while let next = enumerator.nextObject() as? URL {
                    await Task.yield()  // Allow runtime to switch tasks
                    let resourceValues = try next.resourceValues(forKeys: [.isDirectoryKey])
                    let isDir = resourceValues.isDirectory ?? false
                    if isDir {
                        // Pre-create directories to maintain structure.
                        let relPath = next.relativePath
                        let subDir = destBase.appendingPathComponent(relPath, isDirectory: true)
                        try fileManager.createDirectory(at: subDir, withIntermediateDirectories: true)
                    } else if isZipFile(next) {
                        // Handle zip files found inside directories: extract them
                        let relPath = next.relativePath
                        let zipName = next.deletingPathExtension().lastPathComponent
                        let parentPath = (relPath as NSString).deletingLastPathComponent
                        let extractFolder = destBase.appendingPathComponent(parentPath, isDirectory: true).appendingPathComponent(zipName, isDirectory: true)
                        let finalFolder = uniqueDestination(for: extractFolder)

                        try fileManager.createDirectory(at: finalFolder, withIntermediateDirectories: true)
                        try await extractZipArchiveAsync(at: next, to: finalFolder)

                        // Process metadata for extracted audio files
                        if let extractEnumerator = fileManager.enumerator(
                            at: finalFolder,
                            includingPropertiesForKeys: [.isDirectoryKey],
                            options: [.skipsHiddenFiles]
                        ) {
                            while let extractedFile = extractEnumerator.nextObject() as? URL {
                                await Task.yield()  // Allow runtime to switch tasks
                                let extractedValues = try extractedFile.resourceValues(forKeys: [.isDirectoryKey])
                                let extractedIsDir = extractedValues.isDirectory ?? false
                                if !extractedIsDir && isAudio(extractedFile) {
                                    await maybeStoreInitialMetadata(for: extractedFile)
                                }
                            }
                        }
                    } else {
                        let relPath = next.relativePath
                        let baseDest = destBase.appendingPathComponent(relPath, isDirectory: false)
                        planned.append(Planned(src: next, baseDest: baseDest, isAudio: isAudio(next)))
                    }
                }
            } else if isZipFile(url) {
                // Handle zip files: extract to destination
                let zipName = url.deletingPathExtension().lastPathComponent
                let extractFolder = destRoot.appendingPathComponent(zipName, isDirectory: true)
                let finalFolder = uniqueDestination(for: extractFolder)

                try fileManager.createDirectory(at: finalFolder, withIntermediateDirectories: true)
                createdItems.append(finalFolder)  // Track created folder from zip

                // Extract zip file using our custom extractor
                try await extractZipArchiveAsync(at: url, to: finalFolder)

                // Process metadata for extracted audio files (already in final location)
                if let enumerator = fileManager.enumerator(
                    at: finalFolder,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) {
                    while let extractedFile = enumerator.nextObject() as? URL {
                        await Task.yield()  // Allow runtime to switch tasks
                        let resourceValues = try extractedFile.resourceValues(forKeys: [.isDirectoryKey])
                        let isDir = resourceValues.isDirectory ?? false
                        if !isDir && isAudio(extractedFile) {
                            await maybeStoreInitialMetadata(for: extractedFile)
                        }
                    }
                }

                // Delete zip only if from app's temporary location (Inbox or tmp)
                if isTemporaryLocation(url) {
                    try? fileManager.removeItem(at: url)
                }
            } else {
                let baseDest = destRoot.appendingPathComponent(url.lastPathComponent, isDirectory: false)
                planned.append(Planned(src: url, baseDest: baseDest, isAudio: isAudio(url)))
            }
        }

        var completed = 0

        for item in planned {
            try Task.checkCancellation()
            await Task.yield()  // Allow runtime to switch tasks

            // Report which file is about to be processed
            onProgress(Progress(total: planned.count, completed: completed, currentFileName: item.src.lastPathComponent))

            let finalURL = uniqueDestination(for: item.baseDest)

            do {
                try await streamCopyAsync(from: item.src, to: finalURL)
                // success
                completed += 1

                // Track standalone files (not in a directory we're already tracking)
                if finalURL.deletingLastPathComponent() == destRoot {
                    createdItems.append(finalURL)
                }

                onProgress(Progress(total: planned.count, completed: completed, currentFileName: nil))
                if item.isAudio {
                    await maybeStoreInitialMetadata(for: finalURL)
                }
            } catch is CancellationError {
                // Remove partial or just-finished file if any
                if fileManager.fileExists(atPath: finalURL.path) {
                    try? fileManager.removeItem(at: finalURL)
                }
                throw CancellationError()
            } catch {
                // For any other error, propagate after resetting progress state
                throw error
            }
        }
    }

    func importItem(_ url: URL, destinationRoot: URL? = nil) async throws {
        let securityScoped = url.startAccessingSecurityScopedResource()
        defer { if securityScoped { url.stopAccessingSecurityScopedResource() } }

        var isDirectory: ObjCBool = false
        fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)

        let destRoot = destinationRoot ?? documentsDirectory

        if isDirectory.boolValue || url.hasDirectoryPath {
            try await importDirectory(at: url, destinationRoot: destRoot)
        } else if isZipFile(url) {
            // Handle zip files: extract to folder with zip name, then delete zip
            try await importZipFile(url, destinationRoot: destRoot)
        } else {
            // For single files, only import audio, book (epub/docx/pdf/txt) and .radio files
            if !isAudio(url) && !BookChunker.isBookExtension(url.lastPathComponent)
                && url.pathExtension.lowercased() != "radio" {
                return
            }

            let dest = destRoot.appendingPathComponent(url.lastPathComponent)
            let finalURL = uniqueDestination(for: dest)
            try streamCopy(from: url, to: finalURL)
            await maybeStoreInitialMetadata(for: finalURL)
        }
    }

    private func importDirectory(at rootURL: URL, destinationRoot: URL) async throws {
        let destRoot = destinationRoot.appendingPathComponent(rootURL.lastPathComponent, isDirectory: true)
        try fileManager.createDirectory(at: destRoot, withIntermediateDirectories: true)

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .producesRelativePathURLs]
        ) else { return }

        while let next = enumerator.nextObject() as? URL {
            await Task.yield()  // Allow runtime to switch tasks
            let resourceValues = try next.resourceValues(forKeys: [.isDirectoryKey])
            let isDir = resourceValues.isDirectory ?? false

            let relPath = next.relativePath // because of .producesRelativePathURLs
            let destURL = destRoot.appendingPathComponent(relPath, isDirectory: isDir)

            if isDir {
                try fileManager.createDirectory(at: destURL, withIntermediateDirectories: true)
            } else if isZipFile(next) {
                // Handle zip files found inside directories: extract them
                let zipName = next.deletingPathExtension().lastPathComponent
                let parentPath = (relPath as NSString).deletingLastPathComponent
                let extractFolder = destRoot.appendingPathComponent(parentPath, isDirectory: true).appendingPathComponent(zipName, isDirectory: true)
                let finalFolder = uniqueDestination(for: extractFolder)

                try fileManager.createDirectory(at: finalFolder, withIntermediateDirectories: true)
                try await extractZipArchiveAsync(at: next, to: finalFolder)

                // Process metadata for extracted audio files
                if let extractEnumerator = fileManager.enumerator(
                    at: finalFolder,
                    includingPropertiesForKeys: [.isDirectoryKey],
                    options: [.skipsHiddenFiles]
                ) {
                    while let extractedFile = extractEnumerator.nextObject() as? URL {
                        await Task.yield()  // Allow runtime to switch tasks
                        let extractedValues = try extractedFile.resourceValues(forKeys: [.isDirectoryKey])
                        let extractedIsDir = extractedValues.isDirectory ?? false
                        if !extractedIsDir && isAudio(extractedFile) {
                            await maybeStoreInitialMetadata(for: extractedFile)
                        }
                    }
                }
            } else {
                // Import all files when importing directories (including DAISY .xml/.html files)
                let finalURL = uniqueDestination(for: destURL)
                try streamCopy(from: next, to: finalURL)
                // Only store metadata for audio files
                if isAudio(finalURL) {
                    await maybeStoreInitialMetadata(for: finalURL)
                }
            }
        }
    }

    private func uniqueDestination(for url: URL) -> URL {
        // If file exists, append numeric suffix to avoid overwriting
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var idx = 1
        while true {
            let candidateName = ext.isEmpty ? "\(base) (\(idx))" : "\(base) (\(idx)).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            idx += 1
        }
    }

    private func streamCopy(
        from src: URL,
        to dst: URL,
        bufferSize: Int = 64 * 1024,
        shouldCancel: () -> Bool = { false }
    ) throws {
        // Ensure parent directory exists
        try fileManager.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fileManager.createFile(atPath: dst.path, contents: nil) else {
            throw FileImportError.failedToCreateDestination
        }

        let inHandle = try FileHandle(forReadingFrom: src)
        let outHandle = try FileHandle(forWritingTo: dst)
        defer {
            try? inHandle.close()
            try? outHandle.close()
        }

        while true {
            if shouldCancel() { break }
            let data = try inHandle.read(upToCount: bufferSize)
            guard let data, !data.isEmpty else { break }
            try outHandle.write(contentsOf: data)
        }

        try outHandle.synchronize()

        if shouldCancel() {
            // Delete partially written file and signal cancellation
            try? fileManager.removeItem(at: dst)
            throw CancellationError()
        }
    }

    /// Async version that runs on background queue to avoid blocking main thread
    private func streamCopyAsync(
        from src: URL,
        to dst: URL,
        bufferSize: Int = 64 * 1024
    ) async throws {
        // Use Task to enable cancellation checking
        try await Task {
            // Run on background thread
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        // Ensure parent directory exists
                        try self.fileManager.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        guard self.fileManager.createFile(atPath: dst.path, contents: nil) else {
                            throw FileImportError.failedToCreateDestination
                        }

                        let inHandle = try FileHandle(forReadingFrom: src)
                        let outHandle = try FileHandle(forWritingTo: dst)
                        defer {
                            try? inHandle.close()
                            try? outHandle.close()
                        }

                        while true {
                            let data = try inHandle.read(upToCount: bufferSize)
                            guard let data, !data.isEmpty else { break }
                            try outHandle.write(contentsOf: data)
                        }

                        try outHandle.synchronize()
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }.value
    }

    // MARK: - Metadata helpers
    private func isAudio(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac":
            return true
        default:
            return false
        }
    }

    private func isZipFile(_ url: URL) -> Bool {
        return url.pathExtension.lowercased() == "zip"
    }

    /// Check if URL is in a temporary location (Inbox or tmp) that should be cleaned up after import
    private func isTemporaryLocation(_ url: URL) -> Bool {
        let path = url.path
        // App's Inbox folder (where document picker copies files)
        if path.contains("/Inbox/") { return true }
        // System tmp directory
        if path.hasPrefix(NSTemporaryDirectory()) { return true }
        // App Group incoming folder (from share extension)
        if path.contains("/Incoming/") { return true }
        return false
    }

    private func importZipFile(_ url: URL, destinationRoot: URL) async throws {
        // Create folder with zip file name (without extension)
        let zipName = url.deletingPathExtension().lastPathComponent
        let extractFolder = destinationRoot.appendingPathComponent(zipName, isDirectory: true)
        let finalFolder = uniqueDestination(for: extractFolder)

        try fileManager.createDirectory(at: finalFolder, withIntermediateDirectories: true)

        // Use NSFileCoordinator for secure access and extract
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let coordinator = NSFileCoordinator(filePresenter: nil)
            coordinator.coordinate(readingItemAt: url, options: [], error: nil) { readURL in
                do {
                    // Use the native unzipping by copying the coordinated file
                    try self.extractZipArchive(at: readURL, to: finalFolder)
                    continuation.resume()
                } catch {
                    try? self.fileManager.removeItem(at: finalFolder)
                    continuation.resume(throwing: error)
                }
            }
        }

        // Process extracted files for metadata
        try await processExtractedFiles(in: finalFolder)

        // Delete the original zip file only if from app's temporary location
        if isTemporaryLocation(url) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func extractZipArchive(at sourceURL: URL, to destinationURL: URL) throws {
        // Use ZIPFoundation for proper ZIP extraction with all compression methods
        try fileManager.unzipItem(at: sourceURL, to: destinationURL)
        collapseWrapperFolder(in: destinationURL)
    }

    /// Most audiobook zips ("Title.zip") hold a single top-level "Title/" folder. Extracting
    /// into a folder named after the zip then yields "Title/Title/<files>": an outer folder
    /// with nothing in it but another folder. Hoist the inner folder's contents up so the
    /// files land directly in `folder`. Also drops the `__MACOSX` resource-fork junk.
    private func collapseWrapperFolder(in folder: URL) {
        let junk: Set<String> = ["__MACOSX", ".DS_Store"]
        // Loop so "Title/Title/Title/<files>" collapses too; bounded for safety.
        for _ in 0..<8 {
            guard let all = try? fileManager.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey]
            ) else { return }
            for url in all where junk.contains(url.lastPathComponent) {
                try? fileManager.removeItem(at: url)
            }
            let contents = all.filter { !junk.contains($0.lastPathComponent) }
            guard contents.count == 1, let inner = contents.first,
                  (try? inner.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            else { return }

            // Rename first so a child with the same name as the wrapper can't collide.
            let staging = folder.appendingPathComponent(".unwrap-\(UUID().uuidString)", isDirectory: true)
            do {
                try fileManager.moveItem(at: inner, to: staging)
                for child in try fileManager.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil) {
                    try fileManager.moveItem(at: child, to: folder.appendingPathComponent(child.lastPathComponent))
                }
                try fileManager.removeItem(at: staging)
            } catch {
                // Leave whatever is left reachable under its original name rather than hidden.
                if fileManager.fileExists(atPath: staging.path) {
                    try? fileManager.moveItem(at: staging, to: inner)
                }
                return
            }
        }
    }

    /// Async version that runs on background queue with file coordination for iCloud support
    private func extractZipArchiveAsync(at sourceURL: URL, to destinationURL: URL) async throws {
        // Use NSFileCoordinator for proper iCloud file access
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinatorError: NSError?
            coordinator.coordinate(readingItemAt: sourceURL, options: [], error: &coordinatorError) { readURL in
                DispatchQueue.global(qos: .userInitiated).async {
                    do {
                        // ZIPFoundation handles all compression methods including DEFLATE
                        try self.fileManager.unzipItem(at: readURL, to: destinationURL)
                        self.collapseWrapperFolder(in: destinationURL)
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            if let error = coordinatorError {
                continuation.resume(throwing: error)
            }
        }
    }

    private func processExtractedFiles(in folder: URL) async throws {
        guard let enumerator = fileManager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        while let fileURL = enumerator.nextObject() as? URL {
            await Task.yield()  // Allow runtime to switch tasks
            let resourceValues = try fileURL.resourceValues(forKeys: [.isDirectoryKey])
            let isDir = resourceValues.isDirectory ?? false

            if !isDir && isAudio(fileURL) {
                await maybeStoreInitialMetadata(for: fileURL)
            }
        }
    }

    private func maybeStoreInitialMetadata(for url: URL) async {
        guard isAudio(url), let metadataService else { return }
        do {
            let duration = try await audioService.getDuration(for: url)
            let meta = MediaMetadata(fileURL: url, lastPlayedPosition: 0, duration: duration, isFavorite: false, updatedAt: .now)
            try await metadataService.upsertMetadata(meta)
        } catch {
            #if DEBUG
            print("Failed to store initial metadata for", url.lastPathComponent, error.localizedDescription)
            #endif
        }
    }
}
