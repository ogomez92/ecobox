import Foundation

public struct MediaItem: Media {
    public var filePath: URL
    public var volume: Float
    public var speed: Float
    public var currentPosition: TimeInterval

    public init(
        filePath: URL,
        volume: Float = 1.0,
        speed: Float = 1.0,
        currentPosition: TimeInterval = 0
    ) {
        self.filePath = filePath
        self.volume = volume
        self.speed = speed
        self.currentPosition = currentPosition
    }
}

