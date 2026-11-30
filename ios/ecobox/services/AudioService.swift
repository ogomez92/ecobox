import Foundation

public protocol AudioService: Sendable {
    func getDuration(for url: URL) async throws -> TimeInterval
}
