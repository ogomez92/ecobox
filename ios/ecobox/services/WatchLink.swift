import Foundation

/// What the Apple Watch app and the iPhone app say to each other over WatchConnectivity.
/// Compiled into both targets. The watch always asks; the phone answers (a message from
/// the watch wakes the iPhone app in the background, the reverse is not true).
///
/// On the wire a request is `[request: <raw value>, body: <JSON>]` and its answer is
/// `[body: <JSON>]`, or `[:]` when the phone could not fulfil it.
nonisolated enum WatchLink {
    static let requestKey = "request"
    static let bodyKey = "body"
    /// Application-context key. Its value only ever changes; the watch reacts by asking
    /// for `.server` again, so the password never sits in a queued payload.
    static let serverChangedKey = "serverChanged"
    /// `transferUserInfo` key: a JSON `PhoneFilePosition` going from watch to phone.
    static let positionKey = "position"
    /// `transferFile` metadata key: a JSON `PhoneFilePosition` describing the file.
    static let fileKey = "file"

    enum Request: String, Sendable {
        /// → `WatchServerInfo`: the server the phone is signed in to, plus settings.
        case server
        /// `PhoneListQuery` → `PhoneListing`: one page of a local folder.
        case list
        /// `PhonePath` → `PhoneTransfer`: start sending a local file to the watch.
        case send
        /// `PhonePath` → `PhoneTransfer`: how far that file has got.
        case progress
        /// `PhonePath` → `PhoneFilePosition`: where the phone left the file.
        case position
    }
}

/// `baseURL == nil` means the phone is signed out, and the watch signs out too.
nonisolated struct WatchServerInfo: Codable, Sendable {
    var baseURL: String?
    var username: String = ""
    var password: String = ""
    var settings: WatchSettings
}

/// The playback settings the watch follows, under the same `UserDefaults` keys on both
/// devices so shared code (`NowPlayingManager`, `BookReaderViewModel`) just reads them.
nonisolated struct WatchSettings: Codable, Sendable {
    var remoteSeekInterval: Double
    var seekBackOnPause: Double
    var createBookmarkOnPause: Bool
    var bookSeekBackOnPause: String

    static func current(_ defaults: UserDefaults = .standard) -> WatchSettings {
        let interval = defaults.double(forKey: "remoteSeekInterval")
        return WatchSettings(
            remoteSeekInterval: interval == 0 ? 30 : interval,
            seekBackOnPause: defaults.double(forKey: "seekBackOnPause"),
            createBookmarkOnPause: defaults.bool(forKey: "createBookmarkOnPause"),
            bookSeekBackOnPause: defaults.string(forKey: "bookSeekBackOnPause") ?? "off"
        )
    }

    func store(in defaults: UserDefaults = .standard) {
        defaults.set(remoteSeekInterval, forKey: "remoteSeekInterval")
        defaults.set(seekBackOnPause, forKey: "seekBackOnPause")
        defaults.set(createBookmarkOnPause, forKey: "createBookmarkOnPause")
        defaults.set(bookSeekBackOnPause, forKey: "bookSeekBackOnPause")
    }
}

/// Paths are relative to the iPhone's Documents folder; "" is the library root.
nonisolated struct PhonePath: Codable, Sendable {
    var path: String
}

nonisolated struct PhoneListQuery: Codable, Sendable {
    var path: String
    var offset: Int
}

nonisolated struct PhoneFileEntry: Codable, Hashable, Identifiable, Sendable {
    var path: String
    var name: String
    var isDirectory: Bool
    var size: Int64?

    var id: String { path }
}

/// WatchConnectivity caps a message at 64 KB, so long folders arrive in pages.
nonisolated struct PhoneListing: Codable, Sendable {
    var entries: [PhoneFileEntry]
    var nextOffset: Int?
}

/// `fraction == nil` means no transfer of that file is under way.
nonisolated struct PhoneTransfer: Codable, Sendable {
    var fraction: Double?
}

nonisolated struct PhoneFilePosition: Codable, Hashable, Sendable {
    var path: String
    var position: Double
    var duration: Double?
    var updatedAt: Date
}
