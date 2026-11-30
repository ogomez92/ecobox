import SwiftUI
import Combine
import UIKit

@MainActor
final class ImportOverlayModel: ObservableObject {
    struct StateProgress: Sendable {
        let total: Int
        let completed: Int
        let currentFileName: String?
        var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }
    }

    private let importer = FileImportService()
    private let fm: FileManager = .default

    @Published var isPresenting: Bool = false
    @Published var isCancelling: Bool = false
    @Published var progress: StateProgress?
    private var task: Task<Void, Never>?

    func startImport(urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Cancel any existing import first
        task?.cancel()
        isPresenting = true
        isCancelling = false
        progress = nil
        task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                try await importer.importItems(urls) { p in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        // haptic on each completed file
                        if (self.progress?.completed ?? 0) < p.completed {
                            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        }
                        self.updateProgress(.init(total: p.total, completed: p.completed, currentFileName: p.currentFileName))
                    }
                }
            } catch is CancellationError {
                // ignore
            } catch {
                // ignore error UI for now
            }
            await MainActor.run {
                self.isPresenting = false
                self.isCancelling = false
                self.task = nil
                NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
            }
        }
    }

    private func updateProgress(_ newProgress: StateProgress) {
        progress = newProgress
    }

    func startImportFromInboxAndAppGroup() {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let inbox = docs.appendingPathComponent("Inbox", isDirectory: true)
        var pending: [URL] = []
        if let entries = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) { pending.append(contentsOf: entries) }
        if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.oriolgomez.ecobox") {
            let incoming = group.appendingPathComponent("Incoming", isDirectory: true)
            if let entries = try? fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) { pending.append(contentsOf: entries) }
        }
        guard !pending.isEmpty else { return }
        startImport(urls: pending)
        // Cleanup after task completes; hook into completion via task continuation
        // Cleanup will happen when import finishes in startImport()
        Task.detached { [weak self] in
            // When presentation ends, clear the source folders
            // Poll until task is nil
            while let alive = await self?.task, !alive.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
            // Attempt cleanup
            let fm = FileManager.default
            if let entries = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for url in entries { try? fm.removeItem(at: url) }
            }
            if let group = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.oriolgomez.ecobox") {
                let incoming = group.appendingPathComponent("Incoming", isDirectory: true)
                if let entries = try? fm.contentsOfDirectory(at: incoming, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for url in entries { try? fm.removeItem(at: url) }
                }
            }
        }
    }

    func cancel() {
        guard let t = task, !t.isCancelled else { return }
        isCancelling = true
        t.cancel()
    }
}
