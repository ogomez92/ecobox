import Foundation

nonisolated public struct MediaMetadata: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var fileURL: URL
    public var lastPlayedPosition: TimeInterval
    public var duration: TimeInterval?
    public var isFavorite: Bool
    public var updatedAt: Date
    public var lastPlayedDate: Date?
    public var bookmarks: [TimeInterval]

    public init(
        id: UUID = UUID(),
        fileURL: URL,
        lastPlayedPosition: TimeInterval = 0,
        duration: TimeInterval? = nil,
        isFavorite: Bool = false,
        updatedAt: Date = .now,
        lastPlayedDate: Date? = nil,
        bookmarks: [TimeInterval] = []
    ) {
        self.id = id
        self.fileURL = fileURL
        self.lastPlayedPosition = lastPlayedPosition
        self.duration = duration
        self.isFavorite = isFavorite
        self.updatedAt = updatedAt
        self.lastPlayedDate = lastPlayedDate
        self.bookmarks = bookmarks
    }
}
