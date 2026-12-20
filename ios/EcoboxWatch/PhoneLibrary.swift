import Foundation
import Observation

/// Files copied from the iPhone's local library, so they play on the watch without the
/// phone. Each keeps its own position here and reports it back to the phone.
@Observable
final class PhoneLibrary {
    static let shared = PhoneLibrary()

    struct Item: Codable, Hashable, Identifiable {
        /// Path in the iPhone's library, the key the two devices agree on.
        var path: String
        var fileName: String
        var position: Double
        var duration: Double?
        var updatedAt: Date

        var id: String { path }
        var name: String { (path as NSString).lastPathComponent }
        var url: URL { PhoneLibrary.folder.appendingPathComponent(fileName) }
    }

    private(set) var items: [Item] = []
    /// Copies under way: library path → fraction received.
    private(set) var transfers: [String: Double] = [:]
    @ObservationIgnored private var pollTask: Task<Void, Never>?

    nonisolated static let folder = URL.applicationSupportDirectory
        .appendingPathComponent("PhoneFiles", isDirectory: true)
    nonisolated private static let index = folder.appendingPathComponent("index.json")

    private init() {
        guard let data = try? Data(contentsOf: Self.index),
              let saved = try? JSONDecoder().decode([Item].self, from: data) else { return }
        items = saved.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: Self.index, options: .atomic)
    }

    func item(at path: String) -> Item? { items.first { $0.path == path } }

    // MARK: - Browsing the phone

    func list(_ path: String) async throws -> [PhoneFileEntry] {
        var entries: [PhoneFileEntry] = []
        var offset: Int? = 0
        while let next = offset {
            let page: PhoneListing = try await PhoneLink.shared.ask(.list, PhoneListQuery(path: path, offset: next))
            entries += page.entries
            offset = page.nextOffset
        }
        return entries
    }

    // MARK: - Copying

    func copy(_ entry: PhoneFileEntry) async throws {
        guard transfers[entry.path] == nil, item(at: entry.path) == nil else { return }
        let free = try? URL.applicationSupportDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        if let size = entry.size, let room = free?.volumeAvailableCapacity, Int64(room) < size + 100_000_000 {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        transfers[entry.path] = 0
        do {
            let _: PhoneTransfer = try await PhoneLink.shared.ask(.send, PhonePath(path: entry.path))
        } catch {
            transfers[entry.path] = nil
            throw error
        }
        pollProgress()
    }

    /// Only the sender knows how far a transfer has got, so ask it while any is running.
    /// The files themselves arrive whether or not anyone is polling.
    private func pollProgress() {
        guard pollTask == nil else { return }
        pollTask = Task {
            var misses: [String: Int] = [:]
            while !transfers.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                for path in transfers.keys {
                    let state: PhoneTransfer? = try? await PhoneLink.shared.ask(.progress, PhonePath(path: path))
                    guard transfers[path] != nil, let state else { continue }
                    if let fraction = state.fraction {
                        transfers[path] = fraction
                        misses[path] = 0
                    } else {
                        // Sent but not delivered yet, or failed: allow it half a minute.
                        misses[path, default: 0] += 1
                        if misses[path, default: 0] > 15 { transfers[path] = nil }
                    }
                }
            }
            pollTask = nil
        }
    }

    /// Move a just-received file into place. Runs on WatchConnectivity's queue.
    nonisolated static func adopt(_ file: URL, path: String) -> String? {
        let ext = (path as NSString).pathExtension
        let name = UUID().uuidString + (ext.isEmpty ? "" : "." + ext)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: folder.appendingPathComponent(name))
            return name
        } catch {
            return nil
        }
    }

    func add(_ fileName: String, description: PhoneFilePosition) {
        transfers[description.path] = nil
        if let old = item(at: description.path) { remove(old) }
        items.append(Item(path: description.path, fileName: fileName, position: description.position,
                          duration: description.duration, updatedAt: description.updatedAt))
        items.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        persist()
    }

    func remove(_ item: Item) {
        WatchPlayer.shared.close(ifPlaying: .phoneFile(path: item.path))
        try? FileManager.default.removeItem(at: item.url)
        items.removeAll { $0.path == item.path }
        persist()
    }

    // MARK: - Positions

    /// The newer of the two devices' positions, with the phone's adopted if it wins.
    func latest(_ path: String) async -> Item? {
        guard let local = item(at: path) else { return nil }
        guard PhoneLink.shared.isReachable,
              let remote: PhoneFilePosition = try? await PhoneLink.shared.ask(.position, PhonePath(path: path)),
              remote.updatedAt > local.updatedAt else { return local }
        update(path, position: remote.position, duration: remote.duration, at: remote.updatedAt)
        return item(at: path)
    }

    func save(_ path: String, position: Double, duration: Double?) {
        let now = Date()
        update(path, position: position, duration: duration, at: now)
        PhoneLink.shared.report(PhoneFilePosition(path: path, position: position, duration: duration, updatedAt: now))
    }

    private func update(_ path: String, position: Double, duration: Double?, at date: Date) {
        guard let index = items.firstIndex(where: { $0.path == path }) else { return }
        items[index].position = position
        if let duration, duration > 0 { items[index].duration = duration }
        items[index].updatedAt = date
        persist()
    }
}
