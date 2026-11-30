import Foundation

public protocol MetadataService: AnyObject {
    func getMetadata(for url: URL) async throws -> MediaMetadata?
    func upsertMetadata(_ metadata: MediaMetadata) async throws
    func deleteMetadata(for url: URL) async throws
}
