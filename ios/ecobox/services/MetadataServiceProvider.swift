import Foundation

/// Protocol over every metadata operation `FilePlaybackView` performs.
/// Both the local SwiftData-backed service and the remote HTTP-backed service conform.
///
/// The local `SwiftDataMetadataService` already implements every method here, so its
/// conformance is declared via an empty extension. The remote service implements only
/// the single-file methods; chaptered/bookmark methods throw `RemoteAPIError.unsupported`
/// since v1 disables those UI affordances when in remote mode.
public protocol MetadataServiceProvider: Sendable {
    // Single-file metadata
    func getMetadata(for url: URL) async throws -> MediaMetadata?
    func upsertMetadata(_ metadata: MediaMetadata) async throws
    func upsertMetadata(_ metadata: MediaMetadata, replaceBookmarks: Bool) async throws
    func deleteMetadata(for url: URL) async throws

    // Chaptered folders
    func getChapteredMetadata(for folderURL: URL) async throws
        -> (currentFilePath: String, currentFilePosition: TimeInterval, totalDuration: TimeInterval, updatedAt: Date)?
    func upsertChapteredMetadata(folderURL: URL,
                                 currentFilePath: String,
                                 currentFilePosition: TimeInterval,
                                 totalDuration: TimeInterval) async throws
    func deleteChapteredMetadata(for folderURL: URL) async throws

    // Chaptered bookmarks
    func getChapteredBookmarks(for folderURL: URL) async throws -> [(filePath: String, time: TimeInterval)]
    func addChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws
    func deleteChapteredBookmark(folderURL: URL, filePath: String, time: TimeInterval) async throws
}

/// SwiftData-backed local service already implements every method.
extension SwiftDataMetadataService: MetadataServiceProvider {}
