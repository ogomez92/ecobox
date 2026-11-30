import Foundation
import CryptoKit
import Observation

nonisolated enum ICloudBackupError: LocalizedError, Sendable {
    case iCloudUnavailable
    case backupInProgress
    case noBackupFound
    case downloadTimeout
    case missingCloudFile(String)
    case metadataServiceUnavailable

    var errorDescription: String? {
        switch self {
        case .iCloudUnavailable:
            return NSLocalizedString("No se puede conectar con iCloud. Comprueba que has iniciado sesión en Ajustes > iCloud y que tienes conexión a internet.", comment: "icloud unavailable error")
        case .backupInProgress:
            return NSLocalizedString("Espera a que termine la operación actual.", comment: "backup in progress error")
        case .noBackupFound:
            return NSLocalizedString("No hay ninguna copia de seguridad en iCloud. Crea una primero desde otro dispositivo o desde esta misma app.", comment: "no backup found error")
        case .downloadTimeout:
            return NSLocalizedString("La descarga desde iCloud está tardando demasiado. Comprueba tu conexión a internet e inténtalo de nuevo.", comment: "download timeout error")
        case .missingCloudFile(let name):
            return String(format: NSLocalizedString("No se encontró el archivo «%@» en iCloud. Es posible que la copia de seguridad esté incompleta.", comment: "missing cloud file error"), name)
        case .metadataServiceUnavailable:
            return NSLocalizedString("No se pudo acceder a los datos de la app. Cierra y vuelve a abrir la app e inténtalo de nuevo.", comment: "metadata service unavailable error")
        }
    }
}

nonisolated struct BackupManifest: Codable, Sendable {
    let version: Int
    let createdAt: Date
    var entries: [Entry]

    nonisolated struct Entry: Codable, Sendable {
        /// Relative path from Documents root (e.g. "folder/file.mp3")
        let relativePath: String
        /// SHA-256 hash of file contents, used as filename in backup
        let contentHash: String
        /// Original file extension
        let fileExtension: String
    }
}

/// JSON-serializable metadata for backup
nonisolated struct MetadataBackup: Codable, Sendable {
    var fileMetadata: [FileMetadataEntry]
    var chapteredMetadata: [ChapteredMetadataEntry]
    /// Book (TTS) reading positions. Optional so older backups (without this key) still decode.
    var bookMetadata: [BookMetadataEntry]?

    nonisolated struct BookMetadataEntry: Codable, Sendable {
        let relativeFolderPath: String
        let currentChunkIndex: Int
        let totalChunks: Int
        let isFavorite: Bool
        let updatedAt: Date
        var bookmarks: [BookBookmarkBackup]?
    }

    nonisolated struct BookBookmarkBackup: Codable, Sendable {
        let chunkIndex: Int
        let label: String?
    }

    nonisolated struct FileMetadataEntry: Codable, Sendable {
        let relativePath: String
        let lastPlayedPosition: Double
        let duration: Double?
        let isFavorite: Bool
        let updatedAt: Date
        let lastPlayedDate: Date?
        let bookmarks: [Double]
    }

    nonisolated struct ChapteredMetadataEntry: Codable, Sendable {
        let relativeFolderPath: String
        let relativeCurrentFilePath: String
        let currentFilePosition: Double
        let totalDuration: Double
        let updatedAt: Date
        let bookmarks: [ChapteredBookmark]
    }

    nonisolated struct ChapteredBookmark: Codable, Sendable {
        let relativeFilePath: String
        let time: Double
    }
}

enum BackupOperation: Sendable {
    case backup
    case restore
    case delete
}

@Observable
final class ICloudBackupService {
    static let shared = ICloudBackupService()

    private let containerID = "iCloud.com.oriolgomez.ecobox"
    private let metadataService: SwiftDataMetadataService?

    var isWorking = false
    var activeOperation: BackupOperation?
    var progress: String = ""
    var progressFraction: Double = 0
    var lastBackupDate: Date?
    var pendingUploads: Int = 0

    private init() {
        self.metadataService = try? SwiftDataMetadataService()
    }

    /// The Documents directory is the app's own sandbox — everything in it is user
    /// content the app put there (audio, DAISY books, `.CHAPTERED` folders, `.radio`
    /// pointers, `.transcript` sidecars). A backup mirrors it wholesale rather than
    /// filtering by file type: an earlier audio-only allow-list silently dropped every
    /// non-audio companion and broke DAISY / radio / transcript restore. The only things
    /// we skip are transient / OS junk that should never round-trip.
    private nonisolated let backupExcludedNames: Set<String> = [
        ".DS_Store",   // Finder junk
        ".temp_zips",  // legacy web-server temp dir (also wiped on launch)
    ]

    private nonisolated var documentsDirectory: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Returns the iCloud container Documents URL, or nil if unavailable.
    /// Must be called off main thread.
    private nonisolated func containerURL() -> URL? {
        let fm = FileManager.default
        guard let base = fm.url(forUbiquityContainerIdentifier: containerID) else {
            print("[iCloudBackup] ubiquity container unavailable for \(containerID)")
            return nil
        }
        print("[iCloudBackup] ubiquity container: \(base.path)")
        let docs = base.appendingPathComponent("Documents", isDirectory: true)
        if !fm.fileExists(atPath: docs.path) {
            try? fm.createDirectory(at: docs, withIntermediateDirectories: true)
        }
        return docs
    }

    /// Strips the documents directory prefix from an absolute path, returning a relative path.
    private nonisolated func relativePath(from absolutePath: String) -> String? {
        let docsPath = documentsDirectory.standardizedFileURL.path
        let prefix = docsPath.hasSuffix("/") ? docsPath : docsPath + "/"
        guard absolutePath.hasPrefix(prefix) else { return nil }
        return String(absolutePath.dropFirst(prefix.count))
    }

    /// Converts a relative path back to an absolute path under the documents directory.
    private nonisolated func absolutePath(from relativePath: String) -> String {
        let docsPath = documentsDirectory.standardizedFileURL.path
        return (docsPath as NSString).appendingPathComponent(relativePath)
    }

    // MARK: - Backup

    func backup() async throws {
        guard !isWorking else { throw ICloudBackupError.backupInProgress }

        print("[iCloudBackup] starting backup")
        isWorking = true
        activeOperation = .backup
        progress = NSLocalizedString("Preparando…", comment: "backup preparing")
        progressFraction = 0
        defer {
            isWorking = false
            activeOperation = nil
        }

        // Get container URL off main thread
        let cloud = try await Task.detached { [self] in
            guard let url = self.containerURL() else { throw ICloudBackupError.iCloudUnavailable }
            return url
        }.value
        print("[iCloudBackup] cloud dir: \(cloud.path)")

        let backupDir = cloud.appendingPathComponent("backup", isDirectory: true)
        let audioDir = backupDir.appendingPathComponent("audio", isDirectory: true)
        let manifestURL = backupDir.appendingPathComponent("manifest.json")

        // Ensure directories exist (off main thread)
        try await Task.detached {
            let fm = FileManager.default
            try fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
        }.value

        // Collect all local files to back up: audio + DAISY/.CHAPTERED/radio/transcript companions (off main thread)
        let localFiles = await Task.detached { [self] in
            self.collectBackupFiles(in: self.documentsDirectory)
        }.value

        print("[iCloudBackup] found \(localFiles.count) files to back up")
        guard !localFiles.isEmpty else {
            progress = NSLocalizedString("No se encontraron archivos de audio.", comment: "no files to backup")
            return
        }

        // Load existing manifest to know what's already backed up (off main thread)
        let existingHashes = await Task.detached { [self] in
            self.loadExistingHashes(from: manifestURL)
        }.value

        var manifest = BackupManifest(version: 1, createdAt: .now, entries: [])
        var uploaded = 0
        var skipped = 0

        for (index, fileURL) in localFiles.enumerated() {
            try Task.checkCancellation()

            guard let relPath = relativePath(from: fileURL.standardizedFileURL.path) else { continue }
            let ext = fileURL.pathExtension.lowercased()

            progress = NSLocalizedString("Calculando hash…", comment: "computing hash") + " \(fileURL.lastPathComponent)"
            let hash = try await computeHash(of: fileURL)

            let destFilename = "\(hash).\(ext)"
            let destURL = audioDir.appendingPathComponent(destFilename)

            manifest.entries.append(BackupManifest.Entry(
                relativePath: relPath,
                contentHash: hash,
                fileExtension: ext
            ))

            // Skip if this hash already exists in iCloud
            let fileExists = await Task.detached {
                FileManager.default.fileExists(atPath: destURL.path)
            }.value

            if existingHashes.contains(hash) && fileExists {
                skipped += 1
                print("[iCloudBackup] skip (already exists): \(fileURL.lastPathComponent)")
            } else {
                progress = NSLocalizedString("Subiendo", comment: "uploading") + " \(fileURL.lastPathComponent)"
                print("[iCloudBackup] uploading: \(fileURL.lastPathComponent) -> \(destURL.path)")
                try await Task.detached {
                    try self.coordinatedCopy(from: fileURL, to: destURL)
                }.value
                print("[iCloudBackup] uploaded OK: \(fileURL.lastPathComponent)")
                uploaded += 1
            }

            progressFraction = Double(index + 1) / Double(localFiles.count)
        }

        // Write manifest (always overwrite with current state)
        progress = NSLocalizedString("Guardando índice…", comment: "saving manifest")
        let manifestEncoder = JSONEncoder()
        manifestEncoder.dateEncodingStrategy = .iso8601
        let data = try manifestEncoder.encode(manifest)
        try await Task.detached {
            try self.coordinatedWrite(data, to: manifestURL)
        }.value

        // Clean up orphaned audio files in iCloud that are no longer in the manifest
        let validFilenames = Set(manifest.entries.map { "\($0.contentHash).\($0.fileExtension)" })
        await Task.detached {
            self.cleanupOrphans(in: audioDir, validFilenames: validFilenames)
        }.value

        // Backup metadata
        progress = NSLocalizedString("Guardando progreso de escucha…", comment: "backing up metadata")
        try await backupMetadata(to: backupDir)

        lastBackupDate = manifest.createdAt

        // Check how many files are still uploading to iCloud
        let pending = await Task.detached {
            self.countPendingUploads(in: audioDir)
        }.value
        pendingUploads = pending
        print("[iCloudBackup] backup done. uploaded=\(uploaded) skipped=\(skipped) pendingSync=\(pending)")

        if pending > 0 {
            progress = String(
                format: NSLocalizedString("Copia completada. %d archivos nuevos, %d ya estaban al día. iCloud está sincronizando %d archivos en segundo plano.", comment: "backup complete with pending"),
                uploaded, skipped, pending
            )
        } else {
            progress = String(
                format: NSLocalizedString("Copia completada. %d archivos nuevos, %d ya estaban al día.", comment: "backup complete"),
                uploaded, skipped
            )
        }
    }

    // MARK: - Restore

    func restore() async throws {
        guard !isWorking else { throw ICloudBackupError.backupInProgress }

        print("[iCloudBackup] starting restore")
        isWorking = true
        activeOperation = .restore
        progress = NSLocalizedString("Conectando con iCloud…", comment: "reading backup")
        progressFraction = 0
        defer {
            isWorking = false
            activeOperation = nil
        }

        let cloud = try await Task.detached { [self] in
            guard let url = self.containerURL() else { throw ICloudBackupError.iCloudUnavailable }
            return url
        }.value
        print("[iCloudBackup] restore cloud dir: \(cloud.path)")

        let backupDir = cloud.appendingPathComponent("backup", isDirectory: true)
        let manifestURL = backupDir.appendingPathComponent("manifest.json")
        let audioDir = backupDir.appendingPathComponent("audio", isDirectory: true)

        let manifestExists = await Task.detached {
            FileManager.default.fileExists(atPath: manifestURL.path)
        }.value
        print("[iCloudBackup] manifest exists: \(manifestExists) at \(manifestURL.path)")
        guard manifestExists else {
            throw ICloudBackupError.noBackupFound
        }

        // Read manifest (off main thread)
        let manifestData = try await Task.detached {
            try self.coordinatedRead(from: manifestURL)
        }.value
        print("[iCloudBackup] manifest read OK, \(manifestData.count) bytes")
        let manifestDecoder = JSONDecoder()
        manifestDecoder.dateDecodingStrategy = .iso8601
        let manifest = try manifestDecoder.decode(BackupManifest.self, from: manifestData)
        print("[iCloudBackup] manifest decoded: \(manifest.entries.count) entries")

        guard !manifest.entries.isEmpty else {
            progress = NSLocalizedString("La copia de seguridad no contiene archivos.", comment: "backup empty")
            return
        }

        var restored = 0
        var skipped = 0

        for (index, entry) in manifest.entries.enumerated() {
            try Task.checkCancellation()

            let localPath = absolutePath(from: entry.relativePath)
            let localURL = URL(fileURLWithPath: localPath)

            // Skip if file already exists locally with same hash
            let localExists = await Task.detached {
                FileManager.default.fileExists(atPath: localPath)
            }.value
            if localExists {
                let localHash = try? await computeHash(of: localURL)
                if localHash == entry.contentHash {
                    skipped += 1
                    progressFraction = Double(index + 1) / Double(manifest.entries.count)
                    continue
                }
            }

            let sourceFilename = "\(entry.contentHash).\(entry.fileExtension)"
            let sourceURL = audioDir.appendingPathComponent(sourceFilename)

            // Verify source file exists in iCloud
            let sourceExists = await Task.detached {
                let fm = FileManager.default
                return fm.fileExists(atPath: sourceURL.path) || fm.fileExists(atPath: self.placeholderPath(for: sourceURL))
            }.value
            print("[iCloudBackup] restore entry: \(entry.relativePath), source exists: \(sourceExists), path: \(sourceURL.path)")
            guard sourceExists else {
                print("[iCloudBackup] MISSING cloud file: \(sourceURL.path)")
                throw ICloudBackupError.missingCloudFile(entry.relativePath)
            }

            // Ensure the file is downloaded from iCloud
            let displayName = URL(fileURLWithPath: entry.relativePath).lastPathComponent
            progress = NSLocalizedString("Descargando", comment: "downloading") + " \(displayName)"
            try await ensureDownloaded(sourceURL)
            print("[iCloudBackup] downloaded: \(displayName)")

            // Create parent directories and copy (off main thread)
            progress = NSLocalizedString("Restaurando", comment: "restoring") + " \(displayName)"
            try await Task.detached {
                let fm = FileManager.default
                let parentDir = localURL.deletingLastPathComponent()
                if !fm.fileExists(atPath: parentDir.path) {
                    try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                }
                if fm.fileExists(atPath: localURL.path) {
                    try fm.removeItem(at: localURL)
                }
                try self.coordinatedCopy(from: sourceURL, to: localURL)
            }.value
            print("[iCloudBackup] restored OK: \(displayName)")
            restored += 1

            progressFraction = Double(index + 1) / Double(manifest.entries.count)
        }

        // Restore metadata
        progress = NSLocalizedString("Restaurando progreso de escucha…", comment: "restoring metadata")
        try await restoreMetadata(from: backupDir)

        progress = String(
            format: NSLocalizedString("Restauración completada. %d archivos recuperados, %d ya estaban al día.", comment: "restore complete"),
            restored, skipped
        )
    }

    // MARK: - Delete

    func deleteBackup() async throws {
        guard !isWorking else { throw ICloudBackupError.backupInProgress }

        print("[iCloudBackup] starting delete")
        isWorking = true
        activeOperation = .delete
        progress = NSLocalizedString("Eliminando copia de seguridad…", comment: "deleting backup")
        progressFraction = 0
        defer {
            isWorking = false
            activeOperation = nil
        }

        let cloud = try await Task.detached { [self] in
            guard let url = self.containerURL() else { throw ICloudBackupError.iCloudUnavailable }
            return url
        }.value

        let backupDir = cloud.appendingPathComponent("backup", isDirectory: true)

        try await Task.detached {
            let fm = FileManager.default
            if fm.fileExists(atPath: backupDir.path) {
                try fm.removeItem(at: backupDir)
            }
        }.value

        lastBackupDate = nil
        pendingUploads = 0
        progress = NSLocalizedString("Copia de seguridad eliminada de iCloud.", comment: "backup deleted")
        print("[iCloudBackup] backup deleted")
    }

    // MARK: - Info

    /// Loads the last backup date asynchronously, updating the published property.
    func refreshLastBackupDate() async {
        let date = await Task.detached { [self] () -> Date? in
            guard let cloud = self.containerURL() else { return nil }
            let manifestURL = cloud
                .appendingPathComponent("backup", isDirectory: true)
                .appendingPathComponent("manifest.json")
            let fm = FileManager.default
            guard fm.fileExists(atPath: manifestURL.path),
                  let data = try? self.coordinatedRead(from: manifestURL) else {
                return nil
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let manifest = try? decoder.decode(BackupManifest.self, from: data) else {
                return nil
            }
            return manifest.createdAt
        }.value
        lastBackupDate = date
    }

    // MARK: - Upload monitoring

    /// Counts files in the backup audio directory that haven't been uploaded to iCloud yet.
    private nonisolated func countPendingUploads(in audioDir: URL) -> Int {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: audioDir, includingPropertiesForKeys: [.ubiquitousItemIsUploadedKey], options: [.skipsHiddenFiles]) else {
            return 0
        }
        var pending = 0
        for url in contents {
            let values = try? url.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey])
            if values?.ubiquitousItemIsUploaded != true {
                pending += 1
            }
        }
        return pending
    }

    /// Re-checks pending upload count from the ubiquity container.
    func refreshPendingUploads() async {
        let pending = await Task.detached { [self] () -> Int in
            guard let cloud = self.containerURL() else { return 0 }
            let audioDir = cloud
                .appendingPathComponent("backup", isDirectory: true)
                .appendingPathComponent("audio", isDirectory: true)
            return self.countPendingUploads(in: audioDir)
        }.value
        pendingUploads = pending
    }

    /// Polls upload status every few seconds until all files are uploaded or timeout.
    /// Call after backup completes to give live sync feedback.
    func monitorUploadProgress() async {
        guard let cloud = await Task.detached(operation: { self.containerURL() }).value else { return }
        let audioDir = cloud
            .appendingPathComponent("backup", isDirectory: true)
            .appendingPathComponent("audio", isDirectory: true)

        // Poll for up to 10 minutes
        let deadline = Date().addingTimeInterval(600)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 3_000_000_000) // 3s

            let pending = await Task.detached {
                self.countPendingUploads(in: audioDir)
            }.value
            pendingUploads = pending

            if pending == 0 {
                print("[iCloudBackup] all files synced to iCloud")
                return
            }
            print("[iCloudBackup] still syncing: \(pending) files pending")
        }
        print("[iCloudBackup] upload monitor timed out, \(pendingUploads) files still pending")
    }

    // MARK: - Metadata backup/restore

    private func backupMetadata(to backupDir: URL) async throws {
        guard let metadataService else { throw ICloudBackupError.metadataServiceUnavailable }

        // Fetch all file metadata
        let allMeta = try await metadataService.fetchAllMetadata()
        let fileEntries: [MetadataBackup.FileMetadataEntry] = allMeta.compactMap { meta in
            guard let relative = relativePath(from: meta.fileURL.standardizedFileURL.path) else { return nil }
            return MetadataBackup.FileMetadataEntry(
                relativePath: relative,
                lastPlayedPosition: meta.lastPlayedPosition,
                duration: meta.duration,
                isFavorite: meta.isFavorite,
                updatedAt: meta.updatedAt,
                lastPlayedDate: meta.lastPlayedDate,
                bookmarks: meta.bookmarks
            )
        }

        // Fetch all chaptered metadata
        let allChaptered = try await metadataService.fetchAllChapteredMetadata()
        let chapteredEntries: [MetadataBackup.ChapteredMetadataEntry] = allChaptered.compactMap { cm in
            guard let relFolder = relativePath(from: cm.folderPath) else { return nil }
            let relCurrentFile = relativePath(from: cm.currentFilePath) ?? cm.currentFilePath
            let bookmarks = cm.bookmarks.map { bm in
                MetadataBackup.ChapteredBookmark(
                    relativeFilePath: relativePath(from: bm.filePath) ?? bm.filePath,
                    time: bm.time
                )
            }
            return MetadataBackup.ChapteredMetadataEntry(
                relativeFolderPath: relFolder,
                relativeCurrentFilePath: relCurrentFile,
                currentFilePosition: cm.currentFilePosition,
                totalDuration: cm.totalDuration,
                updatedAt: cm.updatedAt,
                bookmarks: bookmarks
            )
        }

        // Fetch all book (TTS) reading positions
        let allBooks = try await metadataService.fetchAllBookMetadata()
        let bookEntries: [MetadataBackup.BookMetadataEntry] = allBooks.compactMap { bm in
            guard let relFolder = relativePath(from: bm.folderPath) else { return nil }
            return MetadataBackup.BookMetadataEntry(
                relativeFolderPath: relFolder,
                currentChunkIndex: bm.currentChunkIndex,
                totalChunks: bm.totalChunks,
                isFavorite: bm.isFavorite,
                updatedAt: bm.updatedAt,
                bookmarks: bm.bookmarks.map { MetadataBackup.BookBookmarkBackup(chunkIndex: $0.chunkIndex, label: $0.label) }
            )
        }

        let backup = MetadataBackup(fileMetadata: fileEntries, chapteredMetadata: chapteredEntries, bookMetadata: bookEntries)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(backup)
        let metadataURL = backupDir.appendingPathComponent("metadata.json")
        try await Task.detached {
            try self.coordinatedWrite(data, to: metadataURL)
        }.value
    }

    private func restoreMetadata(from backupDir: URL) async throws {
        guard let metadataService else { throw ICloudBackupError.metadataServiceUnavailable }

        let metadataURL = backupDir.appendingPathComponent("metadata.json")
        let exists = await Task.detached {
            FileManager.default.fileExists(atPath: metadataURL.path)
        }.value
        guard exists else { return }

        try await ensureDownloaded(metadataURL)
        let data = try await Task.detached {
            try self.coordinatedRead(from: metadataURL)
        }.value
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let backup = try decoder.decode(MetadataBackup.self, from: data)

        // Restore file metadata
        for entry in backup.fileMetadata {
            let absPath = absolutePath(from: entry.relativePath)
            let fileURL = URL(fileURLWithPath: absPath)

            // Only restore metadata for files that actually exist locally
            let fileExists = await Task.detached {
                FileManager.default.fileExists(atPath: absPath)
            }.value
            guard fileExists else { continue }

            // Check if local metadata is newer (don't overwrite more recent data)
            if let existing = try? await metadataService.getMetadata(for: fileURL) {
                if existing.updatedAt > entry.updatedAt {
                    continue
                }
            }

            let meta = MediaMetadata(
                fileURL: fileURL,
                lastPlayedPosition: entry.lastPlayedPosition,
                duration: entry.duration,
                isFavorite: entry.isFavorite,
                updatedAt: entry.updatedAt,
                lastPlayedDate: entry.lastPlayedDate,
                bookmarks: entry.bookmarks
            )
            try await metadataService.upsertMetadata(meta, replaceBookmarks: true)
        }

        // Restore chaptered metadata
        for entry in backup.chapteredMetadata {
            let absFolderPath = absolutePath(from: entry.relativeFolderPath)
            let folderURL = URL(fileURLWithPath: absFolderPath, isDirectory: true)

            // Only restore if folder exists
            let folderExists = await Task.detached {
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: absFolderPath, isDirectory: &isDir) && isDir.boolValue
            }.value
            guard folderExists else { continue }

            // Check if local chaptered metadata is newer
            if let existing = try? await metadataService.getChapteredMetadata(for: folderURL) {
                if existing.updatedAt > entry.updatedAt {
                    continue
                }
            }

            let absCurrentFilePath = absolutePath(from: entry.relativeCurrentFilePath)
            try await metadataService.upsertChapteredMetadata(
                folderURL: folderURL,
                currentFilePath: absCurrentFilePath,
                currentFilePosition: entry.currentFilePosition,
                totalDuration: entry.totalDuration
            )

            // Restore chaptered bookmarks (addChapteredBookmark already deduplicates within 0.5s)
            for bm in entry.bookmarks {
                let absBookmarkFilePath = absolutePath(from: bm.relativeFilePath)
                try await metadataService.addChapteredBookmark(
                    folderURL: folderURL,
                    filePath: absBookmarkFilePath,
                    time: bm.time
                )
            }
        }

        // Restore book (TTS) reading positions. The book folder itself is restored as
        // ordinary files above; here we only re-seed the saved chunk index. We don't
        // clobber a position that already exists locally (the user may be mid-read).
        for entry in backup.bookMetadata ?? [] {
            let absFolderPath = absolutePath(from: entry.relativeFolderPath)
            let folderURL = URL(fileURLWithPath: absFolderPath, isDirectory: true)
            let folderExists = await Task.detached {
                var isDir: ObjCBool = false
                return FileManager.default.fileExists(atPath: absFolderPath, isDirectory: &isDir) && isDir.boolValue
            }.value
            guard folderExists else { continue }
            let localPosition = ((try? await metadataService.getBookPosition(for: folderURL)) ?? nil)
            if localPosition != nil {
                // Position already present locally — still merge in any bookmarks we have.
                for bm in entry.bookmarks ?? [] {
                    try await metadataService.addBookBookmark(folderURL: folderURL, chunkIndex: bm.chunkIndex, label: bm.label)
                }
                continue
            }
            try await metadataService.upsertBookPosition(
                folderURL: folderURL,
                currentChunkIndex: entry.currentChunkIndex,
                totalChunks: entry.totalChunks
            )
            for bm in entry.bookmarks ?? [] {
                try await metadataService.addBookBookmark(folderURL: folderURL, chunkIndex: bm.chunkIndex, label: bm.label)
            }
        }
    }

    // MARK: - Hashing

    private nonisolated func computeHash(of url: URL) async throws -> String {
        try await Task.detached {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }

            var hasher = SHA256()
            let bufferSize = 256 * 1024 // 256KB chunks
            while true {
                let chunk = try handle.read(upToCount: bufferSize)
                guard let chunk, !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }

            let digest = hasher.finalize()
            return digest.compactMap { String(format: "%02x", $0) }.joined()
        }.value
    }

    // MARK: - File helpers (nonisolated — safe to call from any context)

    /// Collect every file under Documents to back up — the whole sandbox, minus the
    /// transient junk in `backupExcludedNames`. `.skipsHiddenFiles` is deliberately NOT
    /// set: the `.CHAPTERED` marker (and other dot-files DAISY playback relies on) are
    /// hidden and must round-trip.
    private nonisolated func collectBackupFiles(in directory: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsPackageDescendants]
        ) else { return [] }

        var files: [URL] = []
        for case let url as URL in enumerator {
            if backupExcludedNames.contains(url.lastPathComponent) {
                // Don't descend into excluded directories (e.g. legacy .temp_zips)
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    enumerator.skipDescendants()
                }
                continue
            }
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if !isDir {
                files.append(url)
            }
        }
        return files
    }

    private nonisolated func coordinatedCopy(from src: URL, to dst: URL) throws {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var copyError: Error?

        coordinator.coordinate(readingItemAt: src, options: [], writingItemAt: dst, options: .forReplacing, error: &error) { readURL, writeURL in
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: writeURL.path) {
                    try fm.removeItem(at: writeURL)
                }
                try fm.copyItem(at: readURL, to: writeURL)
            } catch {
                copyError = error
            }
        }

        if let error { throw error }
        if let copyError { throw copyError }
    }

    private nonisolated func coordinatedWrite(_ data: Data, to url: URL) throws {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var writeError: Error?

        coordinator.coordinate(writingItemAt: url, options: .forReplacing, error: &error) { writeURL in
            do {
                try data.write(to: writeURL, options: .atomic)
            } catch {
                writeError = error
            }
        }

        if let error { throw error }
        if let writeError { throw writeError }
    }

    private nonisolated func coordinatedRead(from url: URL) throws -> Data {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var readData: Data?
        var readError: Error?

        coordinator.coordinate(readingItemAt: url, options: [], error: &error) { readURL in
            do {
                readData = try Data(contentsOf: readURL)
            } catch {
                readError = error
            }
        }

        if let error { throw error }
        if let readError { throw readError }
        return readData ?? Data()
    }

    private nonisolated func loadExistingHashes(from manifestURL: URL) -> Set<String> {
        let fm = FileManager.default
        guard fm.fileExists(atPath: manifestURL.path),
              let data = try? coordinatedRead(from: manifestURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(BackupManifest.self, from: data) else {
            return []
        }
        return Set(manifest.entries.map(\.contentHash))
    }

    /// Ensure a file in the ubiquity container is actually downloaded locally.
    private nonisolated func ensureDownloaded(_ url: URL) async throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) || fm.fileExists(atPath: placeholderPath(for: url)) else {
            return
        }

        // Check if it's a placeholder (.icloud file)
        let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        if let status = values?.ubiquitousItemDownloadingStatus, status == .current {
            return // Already downloaded
        }

        try fm.startDownloadingUbiquitousItem(at: url)

        // Poll for download completion (up to 5 minutes for large files)
        let deadline = Date().addingTimeInterval(300)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 500_000_000) // 0.5s
            let vals = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if vals?.ubiquitousItemDownloadingStatus == .current {
                return
            }
        }

        throw ICloudBackupError.downloadTimeout
    }

    /// Path for the .icloud placeholder file
    private nonisolated func placeholderPath(for url: URL) -> String {
        let dir = url.deletingLastPathComponent().path
        let name = ".\(url.lastPathComponent).icloud"
        return (dir as NSString).appendingPathComponent(name)
    }

    /// Remove audio files in iCloud that are no longer referenced by the manifest.
    private nonisolated func cleanupOrphans(in audioDir: URL, validFilenames: Set<String>) {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(atPath: audioDir.path) else { return }
        for filename in contents {
            if !validFilenames.contains(filename) {
                try? fm.removeItem(at: audioDir.appendingPathComponent(filename))
            }
        }
    }
}
