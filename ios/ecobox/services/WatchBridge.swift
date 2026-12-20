import Foundation
import WatchConnectivity

/// The iPhone end of `WatchLink`: hands the watch the server sign-in, lists and sends
/// local files, and files the positions the watch reports back into SwiftData.
///
/// Started from `ecoboxApp.init`, not from a view: the watch wakes the app in the
/// background, where no scene is ever shown.
final class WatchBridge: NSObject {
    static let shared = WatchBridge()

    /// Keeps a page of `PhoneListing` well under WatchConnectivity's 64 KB limit.
    private static let pageBytes = 40_000
    private static let audioExtensions: Set<String> = [
        "mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac"
    ]

    private var observers: [any NSObjectProtocol] = []

    func start() {
        guard WCSession.isSupported(), observers.isEmpty else { return }
        for name in [Notification.Name.remoteServerDidConnect, .remoteServerDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { WatchBridge.shared.announceServerChange() }
            })
        }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private func announceServerChange() {
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else { return }
        try? session.updateApplicationContext([WatchLink.serverChangedKey: Date().timeIntervalSince1970])
    }

    // MARK: - Requests

    private func answer(_ request: WatchLink.Request, body: Data) async throws -> Data {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        switch request {
        case .server:
            return try encoder.encode(serverInfo())
        case .list:
            return try encoder.encode(listing(decoder.decode(PhoneListQuery.self, from: body)))
        case .send:
            let path = try decoder.decode(PhonePath.self, from: body).path
            return try encoder.encode(await send(path: path))
        case .progress:
            let path = try decoder.decode(PhonePath.self, from: body).path
            return try encoder.encode(PhoneTransfer(fraction: transfer(of: path)?.progress.fractionCompleted))
        case .position:
            let path = try decoder.decode(PhonePath.self, from: body).path
            return try encoder.encode(await position(of: path))
        }
    }

    private func serverInfo() -> WatchServerInfo {
        let store = RemoteServerStore.shared
        var info = WatchServerInfo(baseURL: nil, settings: .current())
        if let config = store.config {
            info.baseURL = config.baseURL.absoluteString
            info.username = config.username ?? ""
            info.password = store.resolvedPassword() ?? ""
        }
        return info
    }

    /// Plain folders and audio files. Books, radio and anything else the watch cannot
    /// play from a single transferred file are left out.
    private func listing(_ query: PhoneListQuery) throws -> PhoneListing {
        let all = try FileSystemService().listDirectory(at: localURL(query.path)).filter { entry in
            switch entry.kind {
            case .folder: return true
            case .file: return Self.audioExtensions.contains(entry.url.pathExtension.lowercased())
            case .bookFolder, .chaptered, .radio, .rawBook: return false
            }
        }
        var page = PhoneListing(entries: [], nextOffset: nil)
        var bytes = 0
        for (index, entry) in all.enumerated().dropFirst(query.offset) {
            let path = query.path.isEmpty ? entry.name : query.path + "/" + entry.name
            let size = entry.isDirectory ? nil : (try? entry.url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            bytes += path.utf8.count + entry.name.utf8.count + 80
            if bytes > Self.pageBytes, !page.entries.isEmpty {
                page.nextOffset = index
                break
            }
            page.entries.append(PhoneFileEntry(path: path, name: entry.name, isDirectory: entry.isDirectory,
                                               size: size.map(Int64.init)))
        }
        return page
    }

    private func send(path: String) async throws -> PhoneTransfer {
        if let running = transfer(of: path) {
            return PhoneTransfer(fraction: running.progress.fractionCompleted)
        }
        let url = try localURL(path)
        guard FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileNoSuchFile) }
        let description = try JSONEncoder().encode(await position(of: path))
        WCSession.default.transferFile(url, metadata: [WatchLink.fileKey: description])
        return PhoneTransfer(fraction: 0)
    }

    private func transfer(of path: String) -> WCSessionFileTransfer? {
        WCSession.default.outstandingFileTransfers.first { transfer in
            guard let data = transfer.file.metadata?[WatchLink.fileKey] as? Data,
                  let file = try? JSONDecoder().decode(PhoneFilePosition.self, from: data) else { return false }
            return file.path == path
        }
    }

    // MARK: - Positions

    private func position(of path: String) async throws -> PhoneFilePosition {
        let saved = try await SwiftDataMetadataService().getMetadata(for: localURL(path))
        return PhoneFilePosition(path: path,
                                 position: saved?.lastPlayedPosition ?? 0,
                                 duration: saved?.duration,
                                 updatedAt: saved?.updatedAt ?? .distantPast)
    }

    /// Save where the watch left a file, unless the phone has played it since.
    private func apply(_ played: PhoneFilePosition) async {
        guard let url = try? localURL(played.path),
              FileManager.default.fileExists(atPath: url.path),
              let service = try? SwiftDataMetadataService() else { return }
        let saved = try? await service.getMetadata(for: url)
        if let saved, saved.updatedAt >= played.updatedAt { return }
        var metadata = saved ?? MediaMetadata(fileURL: url)
        metadata.lastPlayedPosition = played.position
        if let duration = played.duration, duration > 0 { metadata.duration = duration }
        metadata.updatedAt = played.updatedAt
        metadata.lastPlayedDate = played.updatedAt
        try? await service.upsertMetadata(metadata)
        RecentFilesStore.shared.record(url: url, kind: .file)
    }

    /// Resolve a library-relative path, refusing anything outside the library.
    private func localURL(_ path: String) throws -> URL {
        let url = RecentFilesStore.shared.absoluteURL(for: path)
        guard !path.split(separator: "/").contains("..") else { throw CocoaError(.fileReadInvalidFileName) }
        return url
    }
}

// MARK: - WCSessionDelegate

/// WatchConnectivity calls back on its own queue, hence `nonisolated` throughout.
extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    /// The user switched to another watch: reconnect to the new one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        // The framework allows the reply from any thread; the type just doesn't say so.
        nonisolated(unsafe) let reply = replyHandler
        guard let request = (message[WatchLink.requestKey] as? String).flatMap(WatchLink.Request.init(rawValue:)) else {
            reply([:])
            return
        }
        let body = message[WatchLink.bodyKey] as? Data ?? Data()
        Task { @MainActor in
            if let data = try? await WatchBridge.shared.answer(request, body: body) {
                reply([WatchLink.bodyKey: data])
            } else {
                reply([:])
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo[WatchLink.positionKey] as? Data,
              let played = try? JSONDecoder().decode(PhoneFilePosition.self, from: data) else { return }
        Task { @MainActor in await WatchBridge.shared.apply(played) }
    }
}
