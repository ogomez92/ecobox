import Foundation
import Observation
import Synchronization
import WatchConnectivity

/// The watch end of `WatchLink`. Keeps the server sign-in the same as the iPhone's, so
/// nobody types a URL and password on a watch, and carries the phone-library traffic.
@Observable
final class PhoneLink: NSObject {
    static let shared = PhoneLink()

    /// Client for the server the phone is signed in to. Nil until the phone has
    /// supplied one; after that it survives relaunches and works without the phone.
    private(set) var client: RemoteAPIClient?
    private(set) var isReachable = false
    private(set) var isRefreshing = false

    private override init() {
        super.init()
        rebuildClient()
    }

    func start() {
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func rebuildClient() {
        let store = RemoteServerStore.shared
        client = store.config.map { RemoteAPIClient(config: $0, password: store.resolvedPassword()) }
    }

    /// Ask the phone which server it is signed in to and follow it.
    func refreshServer() async {
        guard isReachable, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let info: WatchServerInfo = try? await ask(.server) else { return }
        info.settings.store()

        let store = RemoteServerStore.shared
        guard let raw = info.baseURL, let url = RemoteServerStore.normalizeBaseURL(raw) else {
            if store.config != nil {
                WatchPlayer.shared.closeIfRemote()
                store.clear()
                rebuildClient()
            }
            return
        }
        let unchanged = store.config?.baseURL == url
            && (store.config?.username ?? "") == info.username
            && (store.resolvedPassword() ?? "") == info.password
        guard !unchanged else { return }
        WatchPlayer.shared.closeIfRemote()
        try? store.save(baseURL: url, username: info.username, password: info.password)
        rebuildClient()
    }

    // MARK: - Messages

    func ask<Reply: Decodable>(_ request: WatchLink.Request) async throws -> Reply {
        try await JSONDecoder().decode(Reply.self, from: Self.send(request, body: Data()))
    }

    func ask<Body: Encodable, Reply: Decodable>(_ request: WatchLink.Request, _ body: Body) async throws -> Reply {
        let data = try JSONEncoder().encode(body)
        return try await JSONDecoder().decode(Reply.self, from: Self.send(request, body: data))
    }

    /// `nonisolated` so the callbacks, which arrive on WatchConnectivity's queue, are not
    /// mistaken for main-actor closures. The system can drop a message without calling
    /// either of them, so a request nobody answers fails after `timeout`.
    nonisolated private static func send(_ request: WatchLink.Request, body: Data,
                                         timeout: Duration = .seconds(15)) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let box = PendingReply(continuation)
            let message: [String: Any] = [WatchLink.requestKey: request.rawValue, WatchLink.bodyKey: body]
            WCSession.default.sendMessage(message, replyHandler: { reply in
                if let data = reply[WatchLink.bodyKey] as? Data {
                    box.finish(.success(data))
                } else {
                    box.finish(.failure(PhoneLinkError.noAnswer))
                }
            }, errorHandler: { error in
                box.finish(.failure(error))
            })
            Task.detached {
                try? await Task.sleep(for: timeout)
                box.finish(.failure(PhoneLinkError.noAnswer))
            }
        }
    }

    /// Queue a position for the phone. Delivered in the background whenever the two
    /// devices next meet; only the latest one per file is worth keeping in the queue.
    func report(_ position: PhoneFilePosition) {
        guard let data = try? JSONEncoder().encode(position) else { return }
        for queued in WCSession.default.outstandingUserInfoTransfers {
            guard let old = queued.userInfo[WatchLink.positionKey] as? Data,
                  let decoded = try? JSONDecoder().decode(PhoneFilePosition.self, from: old),
                  decoded.path == position.path else { continue }
            queued.cancel()
        }
        WCSession.default.transferUserInfo([WatchLink.positionKey: data])
    }

    fileprivate func reachabilityChanged(_ reachable: Bool) {
        isReachable = reachable
        if reachable { Task { await refreshServer() } }
    }
}

/// Resumes a continuation with whichever outcome comes first.
nonisolated private final class PendingReply: Sendable {
    private let continuation: Mutex<CheckedContinuation<Data, any Error>?>

    init(_ continuation: CheckedContinuation<Data, any Error>) {
        self.continuation = Mutex(continuation)
    }

    func finish(_ result: Result<Data, any Error>) {
        let waiting = continuation.withLock { slot in
            defer { slot = nil }
            return slot
        }
        waiting?.resume(with: result)
    }
}

enum PhoneLinkError: LocalizedError {
    case noAnswer

    var errorDescription: String? {
        NSLocalizedString("El iPhone no ha podido responder", comment: "watch: the phone answered with an error or not at all")
    }
}

extension PhoneLink: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        Task { @MainActor in PhoneLink.shared.reachabilityChanged(reachable) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in PhoneLink.shared.reachabilityChanged(reachable) }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in await PhoneLink.shared.refreshServer() }
    }

    /// The system deletes the received file as soon as this returns, so it is moved here
    /// and only then handed to the main actor.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let data = file.metadata?[WatchLink.fileKey] as? Data,
              let description = try? JSONDecoder().decode(PhoneFilePosition.self, from: data),
              let stored = PhoneLibrary.adopt(file.fileURL, path: description.path) else { return }
        Task { @MainActor in PhoneLibrary.shared.add(stored, description: description) }
    }
}
