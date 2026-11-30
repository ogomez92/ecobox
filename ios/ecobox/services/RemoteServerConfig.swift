import Foundation
import SwiftUI

struct RemoteServerConfig: Sendable, Equatable {
    var baseURL: URL
    var username: String?

    /// Username sent in HTTP Basic auth when the user supplies only a password
    /// (the server's app-password gate validates the password and ignores the
    /// username, but Basic auth still needs a non-empty user component).
    nonisolated static let defaultBasicAuthUser = "ecobox"

    /// The effective Basic-auth username for the given credentials: the
    /// user-supplied username if present, otherwise the default — but only when
    /// there's actually a password to send. Returns nil when there are no
    /// credentials at all (server requires no auth).
    nonisolated static func effectiveUsername(username: String?, password: String?) -> String? {
        if let u = username, !u.isEmpty { return u }
        if let p = password, !p.isEmpty { return defaultBasicAuthUser }
        return nil
    }
}

/// A remembered server the user has connected to before. The password (if any)
/// lives in the Keychain under `RemoteServerStore.keychainService`, account =
/// `baseURL` — only the URL and username are stored here.
nonisolated struct SavedRemoteSession: Codable, Equatable, Identifiable {
    var baseURL: String
    var username: String

    var id: String { baseURL }
}

@MainActor
@Observable
final class RemoteServerStore {
    static let shared = RemoteServerStore()

    static let keychainService = "com.ecobox.remote"

    @ObservationIgnored
    @AppStorage("remoteBaseURL") private var baseURLString: String = ""

    @ObservationIgnored
    @AppStorage("remoteUsername") private var storedUsername: String = ""

    /// True when there's an active session. Set to false on sign-out so we can keep
    /// `baseURLString` / `storedUsername` around for prefill without leaving the user
    /// auto-signed-in.
    @ObservationIgnored
    @AppStorage("remoteIsActive") private var isActive: Bool = false

    /// JSON-encoded `[SavedRemoteSession]` — every server the user has connected
    /// to, surviving sign-out so they can reconnect without retyping anything.
    @ObservationIgnored
    @AppStorage("remoteSavedSessions") private var savedSessionsJSON: String = ""

    /// Previously-used servers, most recently connected first. Their passwords
    /// stay in the Keychain across sign-out; remove one with `forget(_:)`.
    private(set) var savedSessions: [SavedRemoteSession] = []

    /// Currently-active server config. Nil means "not configured".
    private(set) var config: RemoteServerConfig?

    /// Cached storage stats for the active server. Refreshed on initial entry into
    /// the remote library, on app foreground, and on pull-to-refresh — not on every
    /// folder navigation. Cleared on sign-out.
    private(set) var storage: RemoteStorage?
    private(set) var storageRefreshedAt: Date?

    /// True after a successful `unlock(key:)` call against the active client.
    /// In-memory only — not persisted, intentionally forgotten across app launches.
    /// Cleared on sign-out and by `markLocked()`.
    private(set) var isUnlocked: Bool = false

    private init() {
        loadSavedSessions()
        rebuildConfigFromDefaults()
    }

    private func loadSavedSessions() {
        if let data = savedSessionsJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode([SavedRemoteSession].self, from: data) {
            savedSessions = decoded
        }
        // Migration: seed the list with the pre-existing single server so it shows
        // up as a saved session after updating the app.
        if savedSessions.isEmpty, let url = Self.normalizeBaseURL(baseURLString) {
            savedSessions = [SavedRemoteSession(baseURL: url.absoluteString, username: storedUsername)]
            persistSavedSessions()
        }
    }

    private func persistSavedSessions() {
        if let data = try? JSONEncoder().encode(savedSessions) {
            savedSessionsJSON = String(decoding: data, as: UTF8.self)
        }
    }

    private func upsertSavedSession(baseURL: URL, username: String) {
        let session = SavedRemoteSession(baseURL: baseURL.absoluteString, username: username)
        savedSessions.removeAll { $0.baseURL == session.baseURL }
        savedSessions.insert(session, at: 0)
        persistSavedSessions()
    }

    /// Password stored for a saved session, or nil if it never had one.
    func password(for session: SavedRemoteSession) -> String? {
        Keychain.load(service: Self.keychainService, account: session.baseURL)
    }

    /// Remove a saved session and its Keychain password. Does not touch the
    /// active connection (the caller can't forget the session it's signed into —
    /// the list is only shown on the login view).
    func forget(_ session: SavedRemoteSession) {
        try? Keychain.delete(service: Self.keychainService, account: session.baseURL)
        savedSessions.removeAll { $0.baseURL == session.baseURL }
        persistSavedSessions()
    }

    /// Best-effort fetch of `/api/storage` using the supplied client. Updates
    /// `storage` + `storageRefreshedAt` on success; leaves the cache untouched on
    /// failure so the footer keeps showing the last good value.
    func refreshStorage(using client: RemoteAPIClient) async {
        if let s = try? await client.storage() {
            storage = s
            storageRefreshedAt = .now
        }
    }

    /// Set when a listing comes back with `unlocked: true`, or after the unlock
    /// sheet succeeds.
    func markUnlocked() { isUnlocked = true }

    /// Reset on explicit lock or sign-out.
    func markLocked() { isUnlocked = false }

    private func rebuildConfigFromDefaults() {
        guard isActive,
              !baseURLString.isEmpty,
              let url = Self.normalizeBaseURL(baseURLString) else {
            config = nil
            return
        }
        config = RemoteServerConfig(
            baseURL: url,
            username: storedUsername.isEmpty ? nil : storedUsername
        )
    }

    /// Last-known URL and username, surviving sign-out, for the login-view prefill.
    /// Never includes the password.
    var lastKnownDefaults: (baseURL: URL?, username: String?) {
        let url = Self.normalizeBaseURL(baseURLString)
        let user = storedUsername.isEmpty ? nil : storedUsername
        return (url, user)
    }

    /// Persist a new server configuration.
    /// - Parameters:
    ///   - baseURL: Already-normalized base URL (e.g. `https://ecobox.gomsen.com`).
    ///   - username: Optional username for HTTP Basic auth. Empty string clears.
    ///   - password: Optional password. Empty string clears the keychain entry.
    func save(baseURL: URL, username: String, password: String) throws {
        baseURLString = baseURL.absoluteString
        storedUsername = username

        if password.isEmpty {
            try? Keychain.delete(service: Self.keychainService, account: baseURL.absoluteString)
        } else {
            try Keychain.save(password, service: Self.keychainService, account: baseURL.absoluteString)
        }

        upsertSavedSession(baseURL: baseURL, username: username)
        isActive = true
        rebuildConfigFromDefaults()
        NotificationCenter.default.post(name: .remoteServerDidConnect, object: nil)
    }

    /// Sign out: marks the session inactive but keeps `baseURLString` /
    /// `storedUsername` for prefill AND the Keychain password, so the server stays
    /// in `savedSessions` and reconnecting needs no retyping. To actually drop the
    /// credentials, use `forget(_:)` on the saved session.
    func clear() {
        isActive = false
        config = nil
        storage = nil
        storageRefreshedAt = nil
        isUnlocked = false
        NotificationCenter.default.post(name: .remoteServerDidDisconnect, object: nil)
    }

    /// Returns the password from the Keychain for the current configuration, or nil.
    func resolvedPassword() -> String? {
        guard let cfg = config else { return nil }
        return Keychain.load(service: Self.keychainService, account: cfg.baseURL.absoluteString)
    }

    /// Builds an `https://user:pass@host/api/media/<encoded-path>` URL suitable for AVPlayer.
    /// AVPlayerMediaPlayer.prepareAssetURLAndOptions will strip the userinfo and emit a
    /// Basic Authorization header for it.
    func authedMediaURL(for relPath: String) -> URL? {
        guard let cfg = config else { return nil }
        var comps = URLComponents(url: cfg.baseURL, resolvingAgainstBaseURL: false)
        comps?.path = "/api/media/" + relPath
        // Inject creds for AVPlayer header conversion. Use the default username
        // when the user supplied only a password so streaming still authenticates.
        let pw = resolvedPassword()
        if let user = RemoteServerConfig.effectiveUsername(username: cfg.username, password: pw) {
            comps?.user = user
            comps?.password = pw ?? ""
        }
        // URLComponents already percent-encodes the path component when set as String.
        return comps?.url
    }

    /// Accepts user input like `ecobox.gomsen.com`, `https://ecobox.gomsen.com/`,
    /// or `http://192.168.1.10:3000`. Returns nil if not a usable URL.
    static func normalizeBaseURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withScheme: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            withScheme = trimmed
        } else {
            withScheme = "https://" + trimmed
        }

        guard var comps = URLComponents(string: withScheme) else { return nil }
        // Drop trailing slash from path so we always build "/api/..."
        if comps.path.hasSuffix("/") { comps.path.removeLast() }
        guard comps.host?.isEmpty == false else { return nil }
        return comps.url
    }
}
