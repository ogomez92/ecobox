import Foundation
import UniformTypeIdentifiers

enum ShareTransferCoordinator {
    struct Progress: Sendable { let total: Int; let completed: Int; let currentFileName: String? }

    static let appGroupID = "group.com.oriolgomez.ecobox"

    /// Text books the main app converts to TTS books (mirrors `BookChunker.bookExtensions`
    /// minus plain text, which would make the extension appear for every shared text snippet).
    static let bookTypes: [UTType] = [
        UTType.epub,
        UTType.pdf,
        UTType("org.openxmlformats.wordprocessingml.document"),
    ].compactMap { $0 }

    private static func bookType(for provider: NSItemProvider) -> UTType? {
        bookTypes.first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
    }

    static func incomingDirectory() throws -> URL {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) else {
            throw NSError(domain: "ShareTransfer", code: 1, userInfo: [NSLocalizedDescriptionKey: "App Group container unavailable"])
        }
        let incoming = base.appendingPathComponent("Incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
        return incoming
    }

    @MainActor
    static func importFromExtension(context: NSExtensionContext, onProgress: @Sendable (Progress) -> Void) async throws {
        let items = context.inputItems.compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        let filtered = providers.filter { provider in
            provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) ||
            provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) ||
            provider.hasItemConformingToTypeIdentifier(UTType.zip.identifier) ||
            bookType(for: provider) != nil
        }

        var completed = 0
        onProgress(Progress(total: filtered.count, completed: 0, currentFileName: nil))
        let dstRoot = try incomingDirectory()

        for provider in filtered {
            try Task.checkCancellation()
            // Extract a URL from the provider; prefer file representations
            if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
                if let url = try await loadFileURL(from: provider, type: UTType.folder) {
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: url.lastPathComponent))
                    // Perform heavy copy off the main actor
                    try await Task.detached(priority: .userInitiated) {
                        try copyFolderContents(from: url, to: dstRoot)
                    }.value
                    completed += 1
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: nil))
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.zip.identifier) {
                if let url = try await loadFileURL(from: provider, type: UTType.zip) {
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: url.lastPathComponent))
                    // Copy zip file to incoming folder; main app will extract it
                    let dest = uniqueDestination(for: dstRoot.appendingPathComponent(url.lastPathComponent))
                    try await Task.detached(priority: .userInitiated) {
                        try streamCopy(from: url, to: dest)
                    }.value
                    completed += 1
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: nil))
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
                if let url = try await loadFileURL(from: provider, type: UTType.audio) {
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: url.lastPathComponent))
                    let dest = uniqueDestination(for: dstRoot.appendingPathComponent(url.lastPathComponent))
                    // Perform heavy copy off the main actor
                    try await Task.detached(priority: .userInitiated) {
                        try streamCopy(from: url, to: dest)
                    }.value
                    completed += 1
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: nil))
                }
            } else if let type = bookType(for: provider) {
                if let url = try await loadFileURL(from: provider, type: type) {
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: url.lastPathComponent))
                    let dest = uniqueDestination(for: dstRoot.appendingPathComponent(url.lastPathComponent))
                    // Perform heavy copy off the main actor
                    try await Task.detached(priority: .userInitiated) {
                        try streamCopy(from: url, to: dest)
                    }.value
                    completed += 1
                    onProgress(Progress(total: filtered.count, completed: completed, currentFileName: nil))
                }
            }
        }
    }

    // MARK: - Helpers
    @MainActor
    private static func loadFileURL(from provider: NSItemProvider, type: UTType) async throws -> URL? {
        try await withCheckedThrowingContinuation { cont in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                if let error { cont.resume(throwing: error) }
                else { cont.resume(returning: url) }
            }
        }
    }

    private static func copyFolderContents(from src: URL, to dstRoot: URL) throws {
        let fm = FileManager.default
        let rootName = src.lastPathComponent
        let baseDest = uniqueDestination(for: dstRoot.appendingPathComponent(rootName, isDirectory: true))
        try fm.createDirectory(at: baseDest, withIntermediateDirectories: true)

        guard let enumerator = fm.enumerator(at: src, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles], errorHandler: nil) else { return }
        for case let fileURL as URL in enumerator {
            let values = try fileURL.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true { continue }
            let relPath = fileURL.path.replacingOccurrences(of: src.path + "/", with: "")
            let dst = baseDest.appendingPathComponent(relPath)
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try streamCopy(from: fileURL, to: dst)
        }
    }

    private static func uniqueDestination(for url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var idx = 1
        while true {
            let candidateName = ext.isEmpty ? "\(base) (\(idx))" : "\(base) (\(idx)).\(ext)"
            let candidate = url.deletingLastPathComponent().appendingPathComponent(candidateName)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            idx += 1
        }
    }

    private static func streamCopy(from src: URL, to dst: URL, bufferSize: Int = 64 * 1024) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.createFile(atPath: dst.path, contents: nil) else { throw NSError(domain: "ShareTransfer", code: 2) }
        let inH = try FileHandle(forReadingFrom: src)
        let outH = try FileHandle(forWritingTo: dst)
        defer { try? inH.close(); try? outH.close() }
        while true {
            let data = try inH.read(upToCount: bufferSize)
            guard let data, !data.isEmpty else { break }
            try outH.write(contentsOf: data)
        }
        try outH.synchronize()
    }
}
