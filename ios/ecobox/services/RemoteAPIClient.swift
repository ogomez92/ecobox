import Foundation

// MARK: - DTOs (match server JSON shape exactly)

nonisolated struct RemoteFileEntry: Decodable, Hashable, Identifiable, Sendable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64?
    let modifiedAt: Date?
    let duration: Double?
    let isChapteredFolder: Bool?
    let isDaisyBook: Bool?
    let isRadioFile: Bool?
    let isProtected: Bool?
    /// A converted book folder (contains book.md + book.chunks.json + .BOOK marker).
    let isBookFolder: Bool?
    /// false when the conversion only loosely passed verify (original kept inside the folder).
    let bookVerified: Bool?
    /// A raw, not-yet-converted book source file (.epub/.docx/.txt) that can be converted server-side.
    let isRawBook: Bool?
    /// Epoch **milliseconds** of the last time this entry was opened/played; absent = never.
    /// For a directory it is the newest thing played *inside* it (the server's `lastPlayed.ts`).
    let lastPlayedAt: Double?

    var id: String { path }

    /// `lastPlayedAt` as a `Date`, for sorting and display.
    var lastPlayedDate: Date? {
        guard let ms = lastPlayedAt, ms.isFinite, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000)
    }

    var isChapteredFolderResolved: Bool {
        (isChapteredFolder ?? false) || (isDaisyBook ?? false)
    }

    var isBookFolderResolved: Bool { isBookFolder ?? false }

    /// A single file the audio player can open.
    var isAudio: Bool {
        guard !isDirectory else { return false }
        switch (path as NSString).pathExtension.lowercased() {
        case "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac", "ogg", "opus":
            return true
        default:
            return false
        }
    }
}

nonisolated struct RemoteFilesResponse: Decodable, Sendable {
    let files: [RemoteFileEntry]
    let unlocked: Bool?
}

/// `GET /api/search` — name search scoped to a folder and everything below it.
nonisolated struct RemoteSearchResponse: Decodable, Sendable {
    let results: [RemoteFileEntry]
    /// Real match count; `results` is capped by the server (default 200).
    let total: Int
}

/// One row of `GET /api/recent`. `path`/`name`/`kind` describe what was opened *at the
/// time it was opened*; `target` is where it opens **now** — the nearest ancestor
/// folder that still exists when the original path is gone (`exists: false`).
nonisolated struct RemoteRecentEntry: Decodable, Sendable, Hashable, Identifiable {
    nonisolated struct Target: Decodable, Sendable, Hashable {
        /// Nearest existing path — equal to the entry's `path` when it exists; "" = media root.
        let path: String
        let kind: RecentKind
        /// Display name of the target ("" when the target is the media root).
        let name: String

        private enum CodingKeys: String, CodingKey { case path, kind, name }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            // A kind this app doesn't know (a newer server) still has to open somewhere:
            // the folder browser is the one destination that is always valid.
            kind = RecentKind(rawValue: try c.decodeIfPresent(String.self, forKey: .kind) ?? "") ?? .folder
        }
    }

    let path: String
    let name: String
    let kind: RecentKind
    let accessedAt: Date
    let exists: Bool
    let target: Target

    var id: String { path }

    private enum CodingKeys: String, CodingKey {
        case path, name, kind, accessedAt, exists, target
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        name = try c.decode(String.self, forKey: .name)
        // An unknown kind (a newer server) still lists; `.file` is the label of last resort.
        kind = RecentKind(rawValue: try c.decode(String.self, forKey: .kind)) ?? .file
        exists = try c.decodeIfPresent(Bool.self, forKey: .exists) ?? true
        target = try c.decode(Target.self, forKey: .target)
        // `accessedAt` is `toISOString()` output with milliseconds — parse both shapes.
        let raw = try c.decode(String.self, forKey: .accessedAt)
        accessedAt = Self.parseISO8601(raw) ?? .distantPast
    }

    nonisolated static func parseISO8601(_ raw: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFraction.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

nonisolated struct RemoteRecentResponse: Decodable, Sendable {
    let recent: [RemoteRecentEntry]
}

nonisolated struct RemoteProtectResponse: Decodable, Sendable {
    let protected: Bool
}

nonisolated struct RemoteStorage: Decodable, Sendable {
    let used: Int64
    let free: Int64
    let total: Int64
}

nonisolated struct RemoteServerMetadata: Decodable, Sendable {
    let path: String?
    let lastPlayedPosition: Double?
    let duration: Double?
    let isFavorite: Bool?
    let lastPlayedDate: Date?
}

nonisolated struct RemoteBookMetadata: Decodable, Sendable {
    let currentChunkIndex: Int
    let totalChunks: Int?
    let isFavorite: Bool?
}

nonisolated struct RemoteConvertResult: Decodable, Sendable {
    let status: String          // "verified" | "unverified" | "failed"
    let folderPath: String?
    let reason: String?
}

nonisolated struct RemoteBookmark: Decodable, Hashable, Sendable {
    let id: Int
    let mediaPath: String
    let time: Double
    let label: String?
}

nonisolated struct RemoteChapter: Decodable, Hashable, Sendable {
    let title: String
    /// Absolute position on the book's timeline for a multi-file book; the in-file
    /// offset for a single file.
    let startTime: Double
    let endTime: Double?
    let filePath: String?
    /// Offset *within* `filePath` — what to seek to once that file is loaded.
    let fileStartTime: Double?
    /// DAISY heading depth (1–6).
    let level: Int?
}

nonisolated struct RemoteChaptersResponse: Decodable, Sendable {
    let type: String       // "id3" | "mp4" | "daisy" | "chaptered" | "none"
    let chapters: [RemoteChapter]
    let title: String?
    let totalDuration: Double?
}

// MARK: - Multi-file books (DAISY / chaptered folders)

/// One audio file of a book, with its place on the book's timeline.
nonisolated struct RemoteChapteredFile: Decodable, Hashable, Sendable {
    let path: String
    let duration: Double
    let startTime: Double
}

nonisolated struct RemoteChapteredBookmark: Decodable, Hashable, Sendable {
    let id: Int
    let folderPath: String
    let filePath: String
    let time: Double
    let label: String?
}

nonisolated struct RemoteChapteredPosition: Decodable, Sendable {
    let currentFilePath: String?
    let currentFilePosition: Double?
    let totalDuration: Double?
}

/// Everything needed to open a multi-file book, in one response.
nonisolated struct RemoteChapteredBook: Decodable, Sendable {
    /// `"daisy"` | `"chaptered"` | `"file"` (the path is a plain audio file).
    let type: String
    let title: String?
    let author: String?
    let totalDuration: Double?
    let files: [RemoteChapteredFile]?
    let chapters: [RemoteChapter]?
    let metadata: RemoteChapteredPosition?
    let bookmarks: [RemoteChapteredBookmark]?

    var isBook: Bool { type == "daisy" || type == "chaptered" }
}

// MARK: - Errors

enum RemoteAPIError: LocalizedError {
    case unauthorized
    case notFound
    case forbidden
    case network(Error)
    case badResponse(Int)
    case unsupported

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return NSLocalizedString("Credenciales incorrectas", comment: "401 from server")
        case .notFound:
            return NSLocalizedString("No encontrado", comment: "404 from server")
        case .forbidden:
            return NSLocalizedString("Acceso denegado", comment: "403 from server")
        case .network(let underlying):
            return underlying.localizedDescription
        case .badResponse(let code):
            return String(format: NSLocalizedString("Respuesta inesperada del servidor (%d)", comment: "non-2xx with code"), code)
        case .unsupported:
            return NSLocalizedString("Operación no disponible para biblioteca remota", comment: "unsupported in remote")
        }
    }
}

// MARK: - Client

actor RemoteAPIClient {
    private let baseURL: URL
    private let authHeader: String?
    private let session: URLSession
    private let cookieStorage: HTTPCookieStorage

    init(config: RemoteServerConfig, password: String?) {
        self.baseURL = config.baseURL
        // Send Basic auth whenever there's a password, even if the user left the
        // username blank — the server's app-password gate checks the password and
        // ignores the username, but Basic auth needs a non-empty user component.
        if let user = RemoteServerConfig.effectiveUsername(username: config.username, password: password),
           let data = "\(user):\(password ?? "")".data(using: .utf8) {
            self.authHeader = "Basic " + data.base64EncodedString()
        } else {
            self.authHeader = nil
        }

        // Per-client in-memory cookie jar so the `unlocked` session cookie is
        // isolated from `HTTPCookieStorage.shared` and disappears when the actor
        // is deallocated. Combined with the server's no-maxAge session cookie,
        // this guarantees the unlock state is forgotten across app launches.
        let storage = HTTPCookieStorage()
        storage.cookieAcceptPolicy = .always
        self.cookieStorage = storage

        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.timeoutIntervalForRequest = 20
        sessionConfig.waitsForConnectivity = false
        sessionConfig.httpShouldSetCookies = true
        sessionConfig.httpCookieAcceptPolicy = .always
        sessionConfig.httpCookieStorage = storage
        self.session = URLSession(configuration: sessionConfig)
    }

    // MARK: - Endpoints

    /// Cheap call used as an auth probe; same response as the storage endpoint.
    func ping() async throws -> RemoteStorage {
        try await get("/api/storage")
    }

    func storage() async throws -> RemoteStorage {
        try await get("/api/storage")
    }

    func list(path: String) async throws -> RemoteFilesResponse {
        try await get("/api/files", query: ["path": path])
    }

    /// GET /api/search?path=&q= — recursive name search below `path` (never upward).
    func search(path: String, query: String, limit: Int = 200) async throws -> RemoteSearchResponse {
        try await get("/api/search", query: ["path": path, "q": query, "limit": String(limit)])
    }

    /// POST /api/files { path, name } — create one folder inside `parentPath`.
    /// 409 means a sibling with that name exists; 400 means the name was rejected.
    func createFolder(parentPath: String, name: String) async throws {
        struct Body: Encodable {
            let path: String
            let name: String
        }
        let _: EmptyResponse = try await send("/api/files", method: "POST", body: Body(path: parentPath, name: name))
    }

    /// POST /api/protect { path } — toggles protection; returns the new state.
    /// Requires the session to be unlocked (403 otherwise).
    func toggleProtection(path: String) async throws -> Bool {
        struct Body: Encodable { let path: String }
        let response: RemoteProtectResponse = try await send("/api/protect", method: "POST", body: Body(path: path))
        return response.protected
    }

    // MARK: - Recent

    /// GET /api/recent — the recently-opened list, newest first, each entry resolved
    /// to a target that exists. Protected content is filtered like `/api/files`.
    func recent(limit: Int = 50) async throws -> [RemoteRecentEntry] {
        let response: RemoteRecentResponse = try await get("/api/recent", query: ["limit": String(limit)])
        return response.recent
    }

    /// POST /api/recent { path, kind? } — record that a path was opened, so it shows
    /// up in the Recent list on every client. `kind` may be omitted; the server then
    /// classifies the path itself. Best-effort: callers should `try?` this.
    func recordRecent(path: String, kind: RecentKind? = nil) async throws {
        struct Body: Encodable {
            let path: String
            let kind: String?
        }
        let _: EmptyResponse = try await send("/api/recent", method: "POST", body: Body(path: path, kind: kind?.rawValue))
    }

    func getMetadata(path: String) async throws -> RemoteServerMetadata? {
        try await get("/api/media/metadata", query: ["path": path])
    }

    /// PUT /api/media/metadata — server uses PUT, not POST.
    func putMetadata(path: String, position: Double, duration: Double?, isFavorite: Bool) async throws {
        struct Body: Encodable {
            let path: String
            let lastPlayedPosition: Double
            let duration: Double?
            let isFavorite: Bool
        }
        let body = Body(path: path, lastPlayedPosition: position, duration: duration, isFavorite: isFavorite)
        let _: EmptyResponse = try await send("/api/media/metadata", method: "PUT", body: body)
    }

    func chapters(path: String) async throws -> RemoteChaptersResponse {
        try await get("/api/media/chapters", query: ["path": path])
    }

    // MARK: - Multi-file books

    /// GET /api/chaptered/book — chapters, ordered files with durations, saved
    /// position and bookmarks in a single round trip. Answers `type: "file"` when
    /// the path is a plain audio file rather than a book folder.
    func chapteredBook(path: String) async throws -> RemoteChapteredBook {
        try await get("/api/chaptered/book", query: ["path": path])
    }

    /// PUT /api/chaptered/metadata — persist which file of the book is playing and where.
    func putChapteredMetadata(folderPath: String,
                              currentFilePath: String,
                              currentFilePosition: Double,
                              totalDuration: Double?) async throws {
        struct Body: Encodable {
            let folderPath: String
            let currentFilePath: String
            let currentFilePosition: Double
            let totalDuration: Double?
        }
        let body = Body(folderPath: folderPath,
                        currentFilePath: currentFilePath,
                        currentFilePosition: currentFilePosition,
                        totalDuration: totalDuration)
        let _: EmptyResponse = try await send("/api/chaptered/metadata", method: "PUT", body: body)
    }

    func chapteredMetadata(path: String) async throws -> RemoteChapteredPosition {
        try await get("/api/chaptered/metadata", query: ["path": path])
    }

    func chapteredBookmarks(path: String) async throws -> [RemoteChapteredBookmark] {
        try await get("/api/chaptered/bookmarks", query: ["path": path])
    }

    @discardableResult
    func addChapteredBookmark(folderPath: String,
                              filePath: String,
                              time: Double,
                              label: String? = nil) async throws -> RemoteChapteredBookmark {
        struct Body: Encodable {
            let folderPath: String
            let filePath: String
            let time: Double
            let label: String?
        }
        return try await send("/api/chaptered/bookmarks", method: "POST",
                              body: Body(folderPath: folderPath, filePath: filePath, time: time, label: label))
    }

    func deleteChapteredBookmark(folderPath: String, filePath: String, time: Double) async throws {
        let request = try buildRequest(path: "/api/chaptered/bookmarks", method: "DELETE",
                                       query: ["path": folderPath, "filePath": filePath, "time": String(time)],
                                       body: Optional<EmptyResponse>.none)
        let _: EmptyResponse = try await perform(request)
    }

    // MARK: - Books (TTS)

    /// GET /api/books/content — the parsed chunk list ({ title, locale, chunks }).
    func bookContent(path: String) async throws -> BookContent {
        try await get("/api/books/content", query: ["path": path])
    }

    /// GET /api/books/metadata — reading position (chunk index) for a book folder.
    func bookMetadata(path: String) async throws -> RemoteBookMetadata {
        try await get("/api/books/metadata", query: ["path": path])
    }

    /// PUT /api/books/metadata — persist the reading position (chunk index).
    func putBookMetadata(path: String, currentChunkIndex: Int, totalChunks: Int) async throws {
        struct Body: Encodable {
            let bookFolderPath: String
            let currentChunkIndex: Int
            let totalChunks: Int
        }
        let body = Body(bookFolderPath: path, currentChunkIndex: currentChunkIndex, totalChunks: totalChunks)
        let _: EmptyResponse = try await send("/api/books/metadata", method: "PUT", body: body)
    }

    /// POST /api/books/convert — server-side conversion of a raw book file into a book folder.
    @discardableResult
    func convertBook(path: String) async throws -> RemoteConvertResult {
        struct Body: Encodable { let path: String }
        return try await send("/api/books/convert", method: "POST", body: Body(path: path))
    }

    // MARK: - Book bookmarks (chunk-indexed)

    /// GET /api/books/bookmarks — chunk-indexed bookmarks for a book folder.
    func bookBookmarks(path: String) async throws -> [BookBookmark] {
        try await get("/api/books/bookmarks", query: ["path": path])
    }

    /// POST /api/books/bookmarks — add a bookmark at a chunk index.
    @discardableResult
    func addBookBookmark(path: String, chunkIndex: Int, label: String?) async throws -> BookBookmark {
        struct Body: Encodable {
            let bookFolderPath: String
            let chunkIndex: Int
            let label: String?
        }
        return try await send("/api/books/bookmarks", method: "POST", body: Body(bookFolderPath: path, chunkIndex: chunkIndex, label: label))
    }

    /// DELETE /api/books/bookmarks?path=<path>&chunkIndex=<i>
    func deleteBookBookmark(path: String, chunkIndex: Int) async throws {
        let request = try buildRequest(path: "/api/books/bookmarks", method: "DELETE",
                                       query: ["path": path, "chunkIndex": String(chunkIndex)],
                                       body: Optional<EmptyResponse>.none)
        let _: EmptyResponse = try await perform(request)
    }

    // MARK: - Per-file bookmarks (markers)

    func getBookmarks(path: String) async throws -> [RemoteBookmark] {
        try await get("/api/bookmarks", query: ["path": path])
    }

    @discardableResult
    func addBookmark(path: String, time: Double, label: String? = nil) async throws -> RemoteBookmark {
        struct Body: Encodable {
            let mediaPath: String
            let time: Double
            let label: String?
        }
        return try await send("/api/bookmarks", method: "POST", body: Body(mediaPath: path, time: time, label: label))
    }

    func deleteBookmark(id: Int) async throws {
        let request = try buildRequest(path: "/api/bookmarks", method: "DELETE", query: ["id": String(id)], body: Optional<EmptyResponse>.none)
        let _: EmptyResponse = try await perform(request)
    }

    func deleteBookmark(path: String, time: Double) async throws {
        let request = try buildRequest(path: "/api/bookmarks", method: "DELETE", query: ["path": path, "time": String(time)], body: Optional<EmptyResponse>.none)
        let _: EmptyResponse = try await perform(request)
    }

    /// DELETE /api/files?path=<path> — removes a file or recursively removes a folder.
    func delete(path: String) async throws {
        let request = try buildRequest(path: "/api/files", method: "DELETE", query: ["path": path], body: Optional<EmptyResponse>.none)
        let _: EmptyResponse = try await perform(request)
    }

    // MARK: - Downloads (raw file / zipped folder)

    /// Streams `GET /api/download?path=<path>` (raw file, `application/octet-stream`) to `destination`.
    /// `onProgress` reports cumulative bytes written and an optional total (server sends Content-Length).
    /// Cancels cleanly when the surrounding `Task` is cancelled — partial file is removed.
    func downloadFile(
        path: String,
        to destination: URL,
        onProgress: @Sendable @escaping (Int64, Int64?) -> Void
    ) async throws {
        let request = try buildDownloadRequest(endpoint: "/api/download", relPath: path)
        try await streamDownload(request, to: destination, onProgress: onProgress)
    }

    /// Streams `GET /api/download/zip?path=<path>` (folder zipped on the fly, no Content-Length) to `destination`.
    func downloadFolderZip(
        path: String,
        to destination: URL,
        onProgress: @Sendable @escaping (Int64, Int64?) -> Void
    ) async throws {
        let request = try buildDownloadRequest(endpoint: "/api/download/zip", relPath: path)
        try await streamDownload(request, to: destination, onProgress: onProgress)
    }

    private func buildDownloadRequest(endpoint: String, relPath: String) throws -> URLRequest {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw RemoteAPIError.badResponse(-1)
        }
        comps.path = endpoint
        comps.queryItems = [URLQueryItem(name: "path", value: relPath)]
        comps.percentEncodedQuery = Self.escapingPlus(comps.percentEncodedQuery)
        guard let url = comps.url else { throw RemoteAPIError.badResponse(-1) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        // No Accept: application/json — server sends octet-stream / application/zip.
        return request
    }

    private func streamDownload(
        _ request: URLRequest,
        to destination: URL,
        onProgress: @Sendable @escaping (Int64, Int64?) -> Void
    ) async throws {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await session.bytes(for: request)
        } catch {
            throw RemoteAPIError.network(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteAPIError.badResponse(-1)
        }
        switch http.statusCode {
        case 200...299: break
        case 401: throw RemoteAPIError.unauthorized
        case 403: throw RemoteAPIError.forbidden
        case 404: throw RemoteAPIError.notFound
        default: throw RemoteAPIError.badResponse(http.statusCode)
        }
        let expected: Int64? = response.expectedContentLength > 0 ? response.expectedContentLength : nil

        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw RemoteAPIError.badResponse(-1)
        }
        let handle = try FileHandle(forWritingTo: destination)
        var didCloseHandle = false
        func closeHandle() {
            if !didCloseHandle { try? handle.close(); didCloseHandle = true }
        }

        var buffer = Data()
        buffer.reserveCapacity(64 * 1024)
        var received: Int64 = 0
        var lastReport: Int64 = 0

        do {
            for try await byte in bytes {
                if Task.isCancelled {
                    closeHandle()
                    try? fm.removeItem(at: destination)
                    throw CancellationError()
                }
                buffer.append(byte)
                if buffer.count >= 64 * 1024 {
                    try handle.write(contentsOf: buffer)
                    received += Int64(buffer.count)
                    buffer.removeAll(keepingCapacity: true)
                    if received - lastReport >= 256 * 1024 {
                        onProgress(received, expected)
                        lastReport = received
                    }
                }
            }
            if !buffer.isEmpty {
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
            }
            try handle.synchronize()
            closeHandle()
            onProgress(received, expected)
        } catch is CancellationError {
            closeHandle()
            try? fm.removeItem(at: destination)
            throw CancellationError()
        } catch {
            closeHandle()
            try? fm.removeItem(at: destination)
            throw RemoteAPIError.network(error)
        }
    }

    // MARK: - Protected-content unlock

    /// Unlock protected content for the lifetime of this `RemoteAPIClient`.
    /// Throws `.unauthorized` on a wrong key, other `RemoteAPIError` on transport
    /// failures. On success the server sets the `unlocked` session cookie which
    /// is captured by this client's private cookie storage and resent on
    /// subsequent requests.
    func unlock(key: String) async throws {
        struct Body: Encodable { let key: String }
        let _: UnlockResponse = try await send("/api/unlock", method: "POST", body: Body(key: key))
    }

    /// Drops the unlock cookie locally (and asks the server to clear it). After
    /// this, protected entries are filtered out of subsequent listings again.
    func lock() async {
        // Best-effort: hit the server to clear the cookie cleanly, then nuke
        // anything still in our cookie jar.
        struct EmptyBody: Encodable {}
        let _: UnlockResponse = (try? await send("/api/unlock", method: "DELETE", body: EmptyBody())) ?? UnlockResponse(unlocked: false)
        for cookie in cookieStorage.cookies ?? [] where cookie.name == "unlocked" {
            cookieStorage.deleteCookie(cookie)
        }
    }

    private struct UnlockResponse: Decodable {
        let unlocked: Bool
    }

    /// Builds the asset URL the player will use, preserving any userinfo we'd inject for AVPlayer.
    /// Use `RemoteServerStore.shared.authedMediaURL(for:)` instead from the UI layer — this is here
    /// so the actor can synthesize URLs without touching MainActor state.
    nonisolated func mediaURL(for relPath: String, withCredentialsFor username: String?, password: String?) -> URL? {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        comps?.path = "/api/media/" + relPath
        if let user = RemoteServerConfig.effectiveUsername(username: username, password: password) {
            comps?.user = user
            comps?.password = password ?? ""
        }
        return comps?.url
    }

    // MARK: - Internals

    private struct EmptyResponse: Codable {}

    /// `URLComponents` treats `+` as a legal query character and leaves it literal,
    /// but the server decodes query strings as `x-www-form-urlencoded`, turning `+`
    /// into a space. Escape it to `%2B` so paths containing a literal `+`
    /// (e.g. "warren + anabelle") round-trip instead of resolving to a missing path.
    private static func escapingPlus(_ encodedQuery: String?) -> String? {
        encodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }

    private func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        let request = try buildRequest(path: path, method: "GET", query: query, body: Optional<EmptyResponse>.none)
        return try await perform(request)
    }

    private func send<B: Encodable, T: Decodable>(_ path: String, method: String, body: B?) async throws -> T {
        let request = try buildRequest(path: path, method: method, query: [:], body: body)
        return try await perform(request)
    }

    private func buildRequest<B: Encodable>(path: String, method: String, query: [String: String], body: B?) throws -> URLRequest {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw RemoteAPIError.badResponse(-1)
        }
        comps.path = path
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            comps.percentEncodedQuery = Self.escapingPlus(comps.percentEncodedQuery)
        }
        guard let url = comps.url else { throw RemoteAPIError.badResponse(-1) }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let auth = authHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let encoder = JSONEncoder()
            request.httpBody = try encoder.encode(body)
        }
        return request
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw RemoteAPIError.network(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw RemoteAPIError.badResponse(-1)
        }

        switch http.statusCode {
        case 200...299:
            // Handle empty bodies for "EmptyResponse"
            if T.self == EmptyResponse.self {
                // Force-decode an empty object so JSONDecoder is happy
                return try JSONDecoder().decode(T.self, from: Data("{}".utf8))
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            do {
                return try decoder.decode(T.self, from: data)
            } catch {
                throw RemoteAPIError.network(error)
            }
        case 401:
            throw RemoteAPIError.unauthorized
        case 403:
            throw RemoteAPIError.forbidden
        case 404:
            throw RemoteAPIError.notFound
        default:
            throw RemoteAPIError.badResponse(http.statusCode)
        }
    }
}
