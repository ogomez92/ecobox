import Foundation
import SwiftData

@Model
final class BookmarkEntity {
    var time: Double

    init(time: Double) {
        self.time = time
    }
}

@Model
final class ChapteredBookmarkEntity {
    var filePath: String
    var time: Double

    init(filePath: String, time: Double) {
        self.filePath = filePath
        self.time = time
    }
}

@Model
final class MetadataEntity {
    @Attribute(.unique)
    var path: String
    var id: UUID
    var lastPlayedPosition: Double
    var duration: Double?
    var isFavorite: Bool
    var updatedAt: Date
    var lastPlayedDate: Date?
    var bookmarks: [BookmarkEntity]

    init(
        id: UUID,
        path: String,
        lastPlayedPosition: Double,
        duration: Double?,
        isFavorite: Bool,
        updatedAt: Date,
        lastPlayedDate: Date? = nil,
        bookmarks: [BookmarkEntity] = []
    ) {
        self.id = id
        self.path = path
        self.lastPlayedPosition = lastPlayedPosition
        self.duration = duration
        self.isFavorite = isFavorite
        self.updatedAt = updatedAt
        self.lastPlayedDate = lastPlayedDate
        self.bookmarks = bookmarks
    }
}

@Model
final class BookBookmarkEntity {
    var chunkIndex: Int
    var label: String?

    init(chunkIndex: Int, label: String? = nil) {
        self.chunkIndex = chunkIndex
        self.label = label
    }
}

@Model
final class BookMetadataEntity {
    @Attribute(.unique)
    var folderPath: String
    var currentChunkIndex: Int
    var totalChunks: Int
    var isFavorite: Bool
    var updatedAt: Date
    var bookmarks: [BookBookmarkEntity]

    init(
        folderPath: String,
        currentChunkIndex: Int,
        totalChunks: Int,
        isFavorite: Bool = false,
        updatedAt: Date = .now,
        bookmarks: [BookBookmarkEntity] = []
    ) {
        self.folderPath = folderPath
        self.currentChunkIndex = currentChunkIndex
        self.totalChunks = totalChunks
        self.isFavorite = isFavorite
        self.updatedAt = updatedAt
        self.bookmarks = bookmarks
    }
}

@Model
final class ChapteredMetadataEntity {
    @Attribute(.unique)
    var folderPath: String
    var id: UUID
    var currentFilePath: String
    var currentFilePosition: Double
    var totalDuration: Double
    var updatedAt: Date
    var bookmarks: [ChapteredBookmarkEntity]

    init(
        id: UUID = UUID(),
        folderPath: String,
        currentFilePath: String,
        currentFilePosition: Double,
        totalDuration: Double,
        updatedAt: Date = .now,
        bookmarks: [ChapteredBookmarkEntity] = []
    ) {
        self.id = id
        self.folderPath = folderPath
        self.currentFilePath = currentFilePath
        self.currentFilePosition = currentFilePosition
        self.totalDuration = totalDuration
        self.updatedAt = updatedAt
        self.bookmarks = bookmarks
    }
}

extension MetadataEntity {
    @MainActor
    func toModel() -> MediaMetadata {
        MediaMetadata(
            id: id,
            fileURL: URL(fileURLWithPath: path, isDirectory: false),
            lastPlayedPosition: TimeInterval(lastPlayedPosition),
            duration: duration.map { TimeInterval($0) },
            isFavorite: isFavorite,
            updatedAt: updatedAt,
            lastPlayedDate: lastPlayedDate,
            bookmarks: bookmarks.map { TimeInterval($0.time) }.sorted()
        )
    }

    @MainActor
    static func fromModel(_ model: MediaMetadata) -> MetadataEntity {
        MetadataEntity(
            id: model.id,
            path: model.fileURL.standardizedFileURL.path,
            lastPlayedPosition: Double(model.lastPlayedPosition),
            duration: model.duration.map { Double($0) },
            isFavorite: model.isFavorite,
            updatedAt: model.updatedAt,
            lastPlayedDate: model.lastPlayedDate,
            bookmarks: model.bookmarks.map { BookmarkEntity(time: Double($0)) }
        )
    }
}

struct MetadataServiceUnavailable: Error {}

public final actor SwiftDataMetadataService: MetadataService {
    private let container: ModelContainer

    /// Process-wide `ModelContainer`, built exactly once.
    ///
    /// Building a `ModelContainer` is expensive: it compiles the schema, runs a
    /// lightweight-migration check, and opens a fresh SQLite connection to the
    /// (shared, default-config) store. The explorer instantiates a
    /// `SwiftDataMetadataService` *per visible row* (`AudioRowInfo`,
    /// `BookFolderRowInfo`, `ChapteredFolderRowInfo`, the book-reader NavigationLink
    /// destination, …). Before this was shared, scrolling a large folder spun up
    /// dozens of containers against the same file at once — which, after the book
    /// entities pushed the schema to six models and added a migration, made the app
    /// sluggish and eventually crash. One container, many cheap `ModelContext`s.
    private static let sharedContainer: ModelContainer? = {
        try? ModelContainer(for: MetadataEntity.self, BookmarkEntity.self, ChapteredMetadataEntity.self, ChapteredBookmarkEntity.self, BookMetadataEntity.self, BookBookmarkEntity.self)
    }()

    public init() throws {
        guard let container = Self.sharedContainer else { throw MetadataServiceUnavailable() }
        self.container = container
    }

    public func getMetadata(for url: URL) async throws -> MediaMetadata? {
        let key = normalizedPath(for: url)
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<MetadataEntity>(
            predicate: #Predicate { $0.path == key },
            sortBy: []
        )
        let results = try context.fetch(descriptor)
        return await MainActor.run {
            results.first?.toModel()
        }
    }

    public func upsertMetadata(_ metadata: MediaMetadata) async throws {
        let key = normalizedPath(for: metadata.fileURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<MetadataEntity>(predicate: #Predicate { $0.path == key })
        if let existing = try context.fetch(fetch).first {
            existing.lastPlayedPosition = Double(metadata.lastPlayedPosition)
            existing.duration = metadata.duration.map { Double($0) }
            existing.isFavorite = metadata.isFavorite
            existing.updatedAt = metadata.updatedAt
            existing.lastPlayedDate = metadata.lastPlayedDate
            // Defensive merge: avoid clobbering existing bookmarks when incoming is empty
            if metadata.bookmarks.isEmpty, !existing.bookmarks.isEmpty {
                // keep existing.bookmarks
            } else {
                existing.bookmarks = metadata.bookmarks.map { BookmarkEntity(time: Double($0)) }
            }
        } else {
            let entity = MetadataEntity(
                id: metadata.id,
                path: key,
                lastPlayedPosition: Double(metadata.lastPlayedPosition),
                duration: metadata.duration.map { Double($0) },
                isFavorite: metadata.isFavorite,
                updatedAt: metadata.updatedAt,
                lastPlayedDate: metadata.lastPlayedDate,
                bookmarks: metadata.bookmarks.map { BookmarkEntity(time: Double($0)) }
            )
            context.insert(entity)
        }
        try context.save()
    }

    // Explicit variant allowing callers to specify replacement semantics for bookmarks.
    public func upsertMetadata(_ metadata: MediaMetadata, replaceBookmarks: Bool) async throws {
        let key = normalizedPath(for: metadata.fileURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<MetadataEntity>(predicate: #Predicate { $0.path == key })
        if let existing = try context.fetch(fetch).first {
            existing.lastPlayedPosition = Double(metadata.lastPlayedPosition)
            existing.duration = metadata.duration.map { Double($0) }
            existing.isFavorite = metadata.isFavorite
            existing.updatedAt = metadata.updatedAt
            existing.lastPlayedDate = metadata.lastPlayedDate
            if replaceBookmarks {
                existing.bookmarks = metadata.bookmarks.map { BookmarkEntity(time: Double($0)) }
            } else {
                if metadata.bookmarks.isEmpty, !existing.bookmarks.isEmpty {
                    // keep existing
                } else {
                    existing.bookmarks = metadata.bookmarks.map { BookmarkEntity(time: Double($0)) }
                }
            }
        } else {
            let entity = MetadataEntity(
                id: metadata.id,
                path: key,
                lastPlayedPosition: Double(metadata.lastPlayedPosition),
                duration: metadata.duration.map { Double($0) },
                isFavorite: metadata.isFavorite,
                updatedAt: metadata.updatedAt,
                lastPlayedDate: metadata.lastPlayedDate,
                bookmarks: metadata.bookmarks.map { BookmarkEntity(time: Double($0)) }
            )
            context.insert(entity)
        }
        try context.save()
    }

    public func deleteMetadata(for url: URL) async throws {
        let key = normalizedPath(for: url)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<MetadataEntity>(predicate: #Predicate { $0.path == key })
        if let existing = try context.fetch(fetch).first {
            context.delete(existing)
            try context.save()
        }
    }

    private func normalizedPath(for url: URL) -> String {
        url.standardizedFileURL.path
    }

    // MARK: - Fetch all (for backup)

    public func fetchAllMetadata() async throws -> [MediaMetadata] {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<MetadataEntity>()
        let entities = try context.fetch(descriptor)
        // Extract plain values on actor's thread, then create Sendable structs on MainActor
        let snapshots = entities.map { entity in
            (
                id: entity.id,
                path: entity.path,
                lastPlayedPosition: entity.lastPlayedPosition,
                duration: entity.duration,
                isFavorite: entity.isFavorite,
                updatedAt: entity.updatedAt,
                lastPlayedDate: entity.lastPlayedDate,
                bookmarks: entity.bookmarks.map { $0.time }.sorted()
            )
        }
        return await MainActor.run {
            snapshots.map { s in
                MediaMetadata(
                    id: s.id,
                    fileURL: URL(fileURLWithPath: s.path, isDirectory: false),
                    lastPlayedPosition: TimeInterval(s.lastPlayedPosition),
                    duration: s.duration.map { TimeInterval($0) },
                    isFavorite: s.isFavorite,
                    updatedAt: s.updatedAt,
                    lastPlayedDate: s.lastPlayedDate,
                    bookmarks: s.bookmarks.map { TimeInterval($0) }
                )
            }
        }
    }

    public func fetchAllChapteredMetadata() async throws -> [(folderPath: String, currentFilePath: String, currentFilePosition: Double, totalDuration: Double, updatedAt: Date, bookmarks: [(filePath: String, time: Double)])] {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ChapteredMetadataEntity>()
        let entities = try context.fetch(descriptor)
        return entities.map { entity in
            (
                folderPath: entity.folderPath,
                currentFilePath: entity.currentFilePath,
                currentFilePosition: entity.currentFilePosition,
                totalDuration: entity.totalDuration,
                updatedAt: entity.updatedAt,
                bookmarks: entity.bookmarks.map { ($0.filePath, $0.time) }
            )
        }
    }

    // MARK: - Chaptered folder metadata

    public func getChapteredMetadata(for folderURL: URL) async throws -> (currentFilePath: String, currentFilePosition: TimeInterval, totalDuration: TimeInterval, updatedAt: Date)? {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ChapteredMetadataEntity>(
            predicate: #Predicate { $0.folderPath == key },
            sortBy: []
        )
        let results = try context.fetch(descriptor)
        guard let entity = results.first else { return nil }
        return (entity.currentFilePath, TimeInterval(entity.currentFilePosition), TimeInterval(entity.totalDuration), entity.updatedAt)
    }

    public func upsertChapteredMetadata(folderURL: URL, currentFilePath: String, currentFilePosition: TimeInterval, totalDuration: TimeInterval) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<ChapteredMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            existing.currentFilePath = currentFilePath
            existing.currentFilePosition = Double(currentFilePosition)
            existing.totalDuration = Double(totalDuration)
            existing.updatedAt = .now
        } else {
            let entity = ChapteredMetadataEntity(
                folderPath: key,
                currentFilePath: currentFilePath,
                currentFilePosition: Double(currentFilePosition),
                totalDuration: Double(totalDuration)
            )
            context.insert(entity)
        }
        try context.save()
    }

    public func deleteChapteredMetadata(for folderURL: URL) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<ChapteredMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            context.delete(existing)
            try context.save()
        }
    }

    // MARK: - Chaptered folder bookmarks

    public func getChapteredBookmarks(for folderURL: URL) async throws -> [(filePath: String, time: TimeInterval)] {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<ChapteredMetadataEntity>(
            predicate: #Predicate { $0.folderPath == key },
            sortBy: []
        )
        let results = try context.fetch(descriptor)
        guard let entity = results.first else { return [] }
        return entity.bookmarks.map { ($0.filePath, TimeInterval($0.time)) }
            .sorted { $0.filePath < $1.filePath || ($0.filePath == $1.filePath && $0.time < $1.time) }
    }

    public func addChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<ChapteredMetadataEntity>(predicate: #Predicate { $0.folderPath == key })

        if let existing = try context.fetch(fetch).first {
            // Check if bookmark already exists at this position
            let isDuplicate = existing.bookmarks.contains {
                $0.filePath == filePath && abs($0.time - time) < 0.5
            }
            if !isDuplicate {
                existing.bookmarks.append(ChapteredBookmarkEntity(filePath: filePath, time: time))
                existing.updatedAt = .now
                try context.save()
            }
        } else {
            // Create new chaptered metadata with bookmark
            let entity = ChapteredMetadataEntity(
                folderPath: key,
                currentFilePath: filePath,
                currentFilePosition: 0,
                totalDuration: 0,
                bookmarks: [ChapteredBookmarkEntity(filePath: filePath, time: time)]
            )
            context.insert(entity)
            try context.save()
        }
    }

    public func deleteChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<ChapteredMetadataEntity>(predicate: #Predicate { $0.folderPath == key })

        if let existing = try context.fetch(fetch).first {
            existing.bookmarks.removeAll {
                $0.filePath == filePath && abs($0.time - time) < 0.5
            }
            existing.updatedAt = .now
            try context.save()
        }
    }

    // MARK: - Book (TTS) reading position

    public func getBookPosition(for folderURL: URL) async throws -> (currentChunkIndex: Int, totalChunks: Int)? {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<BookMetadataEntity>(
            predicate: #Predicate { $0.folderPath == key },
            sortBy: []
        )
        guard let entity = try context.fetch(descriptor).first else { return nil }
        return (entity.currentChunkIndex, entity.totalChunks)
    }

    public func upsertBookPosition(folderURL: URL, currentChunkIndex: Int, totalChunks: Int) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<BookMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            existing.currentChunkIndex = currentChunkIndex
            existing.totalChunks = totalChunks
            existing.updatedAt = .now
        } else {
            context.insert(BookMetadataEntity(folderPath: key, currentChunkIndex: currentChunkIndex, totalChunks: totalChunks))
        }
        try context.save()
    }

    public func deleteBookMetadata(for folderURL: URL) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<BookMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            context.delete(existing)
            try context.save()
        }
    }

    public func fetchAllBookMetadata() async throws -> [(folderPath: String, currentChunkIndex: Int, totalChunks: Int, isFavorite: Bool, updatedAt: Date, bookmarks: [(chunkIndex: Int, label: String?)])] {
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<BookMetadataEntity>()
        let entities = try context.fetch(descriptor)
        return entities.map { entity in
            (entity.folderPath, entity.currentChunkIndex, entity.totalChunks, entity.isFavorite, entity.updatedAt,
             entity.bookmarks.map { ($0.chunkIndex, $0.label) })
        }
    }

    // MARK: - Book bookmarks (chunk-indexed)

    public func getBookBookmarks(for folderURL: URL) async throws -> [(chunkIndex: Int, label: String?)] {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let descriptor = FetchDescriptor<BookMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        guard let entity = try context.fetch(descriptor).first else { return [] }
        return entity.bookmarks
            .map { ($0.chunkIndex, $0.label) }
            .sorted { $0.chunkIndex < $1.chunkIndex }
    }

    public func addBookBookmark(folderURL: URL, chunkIndex: Int, label: String?) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<BookMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            if !existing.bookmarks.contains(where: { $0.chunkIndex == chunkIndex }) {
                existing.bookmarks.append(BookBookmarkEntity(chunkIndex: chunkIndex, label: label))
                existing.updatedAt = .now
            }
        } else {
            let entity = BookMetadataEntity(folderPath: key, currentChunkIndex: chunkIndex, totalChunks: 0,
                                            bookmarks: [BookBookmarkEntity(chunkIndex: chunkIndex, label: label)])
            context.insert(entity)
        }
        try context.save()
    }

    public func deleteBookBookmark(folderURL: URL, chunkIndex: Int) async throws {
        let key = normalizedPath(for: folderURL)
        let context = ModelContext(container)
        let fetch = FetchDescriptor<BookMetadataEntity>(predicate: #Predicate { $0.folderPath == key })
        if let existing = try context.fetch(fetch).first {
            existing.bookmarks.removeAll { $0.chunkIndex == chunkIndex }
            existing.updatedAt = .now
            try context.save()
        }
    }
}
