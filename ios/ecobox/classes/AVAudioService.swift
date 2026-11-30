import Foundation
import AVFoundation

public final class AVAudioService: AudioService, @unchecked Sendable {
    public init() {}

    public func getDuration(for url: URL) async throws -> TimeInterval {
        let asset = AVURLAsset(url: url)
        let cmTime = try await asset.load(.duration)
        return CMTimeGetSeconds(cmTime)
    }
}
