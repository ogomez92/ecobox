import Foundation

enum InboxImportCoordinator {
    static func processInboxIfNeeded() async {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)

        await importAndCleanup(from: inbox)

        // Also sweep App Group Incoming dropped by the Share Extension
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.oriolgomez.ecobox") {
            let incoming = group.appendingPathComponent("Incoming", isDirectory: true)
            await importAndCleanup(from: incoming)
        }
    }

    private static func importAndCleanup(from folder: URL) async {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]), !entries.isEmpty else { return }
        let importer = FileImportService()
        do {
            try await importer.importItems(entries)
            for url in entries { try? fm.removeItem(at: url) }
            await MainActor.run {
                NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
            }
        } catch is CancellationError { /* keep files for retry */ }
        catch {
            #if DEBUG
            print("Import sweep failed for \(folder.lastPathComponent):", error.localizedDescription)
            #endif
        }
    }
}
