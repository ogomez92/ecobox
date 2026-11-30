import Foundation
import Hummingbird
import ZIPFoundation
import Combine
import NIOCore
import NIOFoundationCompat
import HTTPTypes

// MARK: - Models

// Data structures for Negotiation
// Explicit Decodable conformance to avoid Swift 6 actor isolation issues
struct NegotiateFile: Sendable {
    let path: String
    let size: Int64
    let lastModified: Int64?

    private enum CodingKeys: String, CodingKey {
        case path, size, lastModified
    }
}

extension NegotiateFile: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try container.decode(String.self, forKey: .path)
        self.size = try container.decode(Int64.self, forKey: .size)
        self.lastModified = try container.decodeIfPresent(Int64.self, forKey: .lastModified)
    }
}

struct NegotiateRequest: Sendable {
    let rootPath: String
    let mode: String // "copy" or "sync"
    let files: [NegotiateFile]
    let isFolder: Bool // true when syncing entire folder, false for individual files

    private enum CodingKeys: String, CodingKey {
        case rootPath, mode, files, isFolder
    }
}

extension NegotiateRequest: Decodable {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rootPath = try container.decode(String.self, forKey: .rootPath)
        self.mode = try container.decode(String.self, forKey: .mode)
        self.files = try container.decode([NegotiateFile].self, forKey: .files)
        // Default to false for backward compatibility with old clients
        self.isFolder = (try? container.decode(Bool.self, forKey: .isFolder)) ?? false
    }
}

struct NegotiateResponse: Encodable, Sendable {
    let upload: [String] // List of paths to upload
    let deleted: [String] // List of paths deleted (in sync mode)
}


final class WebServerManager: ObservableObject {
    private var serverTask: Task<Void, Never>?
    @Published var isRunning = false
    @Published var serverURL: String?

    private let documentsDirectory: URL
    private let tempZipDirectory: URL

    init() {
        self.documentsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        // Use system temp directory - automatically cleaned by iOS, not visible in Files app
        self.tempZipDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("ecobox_zips", isDirectory: true)
        setupTempDirectory()
    }

    // MARK: - Server Lifecycle

    func startServer() {
        guard serverTask == nil else { return }

        let docsDir = documentsDirectory
        let tempDir = tempZipDirectory

        serverTask = Task {
            let router = Router()

            // Setup routes
            setupStaticRoutes(router, documentsDirectory: docsDir, tempZipDirectory: tempDir)
            setupAPIRoutes(router, documentsDirectory: docsDir, tempZipDirectory: tempDir)

            let app = Application(
                router: router,
                configuration: .init(
                    address: .hostname("0.0.0.0", port: 80),
                    serverName: "EcoboxServer"
                )
            )

            let ipAddresses = getIPAddresses()
            let url: String
            if let firstIP = ipAddresses.first {
                url = "http://\(firstIP):80"
            } else {
                url = "http://localhost:80"
            }

            await MainActor.run {
                self.isRunning = true
                self.serverURL = url
                #if DEBUG
                print("WebServer started at \(url)")
                #endif
            }

            do {
                try await app.runService()
            } catch {
                #if DEBUG
                print("Server error: \(error)")
                #endif
            }

            await MainActor.run {
                self.isRunning = false
                self.serverURL = nil
                self.serverTask = nil
            }
        }
    }

    func stopServer() {
        serverTask?.cancel()
        serverTask = nil
        isRunning = false
        serverURL = nil
        cleanupTempZips()
    }

    // MARK: - Setup Methods

    private func setupTempDirectory() {
        try? FileManager.default.createDirectory(at: tempZipDirectory, withIntermediateDirectories: true)
    }

    private func cleanupTempZips() {
        try? FileManager.default.removeItem(at: tempZipDirectory)
        setupTempDirectory()
    }

    nonisolated func getIPAddresses() -> [String] {
        var addresses: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?

        guard getifaddrs(&ifaddr) == 0 else { return [] }
        defer { freeifaddrs(ifaddr) }

        var ptr = ifaddr
        while ptr != nil {
            defer { ptr = ptr?.pointee.ifa_next }

            guard let interface = ptr?.pointee else { continue }
            let addrFamily = interface.ifa_addr.pointee.sa_family

            // Check for IPv4
            if addrFamily == UInt8(AF_INET) {
                // Convert sockaddr to sockaddr_in
                let addr = interface.ifa_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }

                // Convert binary address to string
                if let ip = String(cString: inet_ntoa(addr.sin_addr), encoding: .utf8) {
                    // Filter out localhost
                    if ip != "127.0.0.1" {
                        addresses.append(ip)
                    }
                }
            }
        }

        // Sort to prioritize Tailscale IPs (100.x.x.x) first
        return addresses.sorted { a, b in
            let aIsTailscale = a.hasPrefix("100.")
            let bIsTailscale = b.hasPrefix("100.")
            if aIsTailscale != bIsTailscale {
                return aIsTailscale
            }
            return a < b
        }
    }

    // MARK: - Routes

    nonisolated private func setupStaticRoutes(_ router: Router<BasicRequestContext>, documentsDirectory: URL, tempZipDirectory: URL) {
        // Get app's current language
        let appLanguage = Bundle.main.preferredLocalizations.first?.prefix(2).lowercased() ?? "en"

        router.get("/") { _, _ -> Response in
            var headers = HTTPFields()
            headers[.contentType] = "text/html"
            // Inject the app language into the HTML
            let html = Self.webInterfaceHTML.replacingOccurrences(of: "{{APP_LANGUAGE}}", with: appLanguage)
            return Response(
                status: .ok,
                headers: headers,
                body: .init(byteBuffer: ByteBuffer(string: html))
            )
        }

        router.get("/index.html") { _, _ -> Response in
            var headers = HTTPFields()
            headers[.contentType] = "text/html"
            let html = Self.webInterfaceHTML.replacingOccurrences(of: "{{APP_LANGUAGE}}", with: appLanguage)
            return Response(
                status: .ok,
                headers: headers,
                body: .init(byteBuffer: ByteBuffer(string: html))
            )
        }
    }

    nonisolated private func setupAPIRoutes(_ router: Router<BasicRequestContext>, documentsDirectory: URL, tempZipDirectory: URL) {
        let docsDir = documentsDirectory
        let tempDir = tempZipDirectory

        // File list endpoint
        router.get("/api/files") { request, _ -> Response in
            let fm = FileManager.default
            let rawPath = request.uri.queryParameters.get("path") ?? ""
            let pathParam = rawPath.removingPercentEncoding ?? rawPath
            let targetURL = (pathParam.isEmpty ? docsDir : docsDir.appendingPathComponent(pathParam)).standardizedFileURL
            let standardizedDocsPath = docsDir.standardizedFileURL.path

            guard targetURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }

            guard fm.fileExists(atPath: targetURL.path) else {
                return Response(status: .notFound)
            }

            do {
                let entries = try Self.listDirectory(at: targetURL, documentsDirectory: docsDir)
                let response: [String: Any] = [
                    "path": pathParam,
                    "items": entries
                ]
                let jsonData = try JSONSerialization.data(withJSONObject: response)
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                return Response(
                    status: .ok,
                    headers: headers,
                    body: .init(byteBuffer: ByteBuffer(data: jsonData))
                )
            } catch {
                return Response(status: .internalServerError)
            }
        }

        // Recursive file list endpoint (Legacy: used for old sync check, now replaced by negotiate but kept for backward compat if needed, though we're replacing client)
        router.get("/api/files-recursive") { request, _ -> Response in
            let fm = FileManager.default
            let rawPath = request.uri.queryParameters.get("path") ?? ""
            let pathParam = rawPath.removingPercentEncoding ?? rawPath
            let targetURL = (pathParam.isEmpty ? docsDir : docsDir.appendingPathComponent(pathParam)).standardizedFileURL
            let standardizedDocsPath = docsDir.standardizedFileURL.path

            guard targetURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }

            // If path doesn't exist, return empty list (folder doesn't exist yet)
            guard fm.fileExists(atPath: targetURL.path) else {
                let response: [String: Any] = ["path": pathParam, "files": []]
                let jsonData = (try? JSONSerialization.data(withJSONObject: response)) ?? Data()
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: jsonData)))
            }

            do {
                let files = try Self.listFilesRecursively(at: targetURL, basePath: pathParam, documentsDirectory: docsDir)
                let response: [String: Any] = ["path": pathParam, "files": files]
                let jsonData = try JSONSerialization.data(withJSONObject: response)
                var headers = HTTPFields()
                headers[.contentType] = "application/json"
                return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(data: jsonData)))
            } catch {
                return Response(status: .internalServerError)
            }
        }

        // File download endpoint with streaming
        router.get("/api/download") { request, _ -> Response in
            let fm = FileManager.default
            guard let pathParam = request.uri.queryParameters.get("path")?.removingPercentEncoding ?? request.uri.queryParameters.get("path"),
                  !pathParam.isEmpty else {
                return Response(status: .badRequest)
            }

            let targetURL = docsDir.appendingPathComponent(pathParam).standardizedFileURL
            let standardizedDocsPath = docsDir.standardizedFileURL.path

            guard targetURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }

            guard fm.fileExists(atPath: targetURL.path) else {
                return Response(status: .notFound)
            }

            var isDirectory: ObjCBool = false
            fm.fileExists(atPath: targetURL.path, isDirectory: &isDirectory)

            if isDirectory.boolValue {
                return Response(status: .badRequest)
            }

            do {
                let attrs = try fm.attributesOfItem(atPath: targetURL.path)
                let fileSize = (attrs[.size] as? Int64) ?? 0
                let fileName = targetURL.lastPathComponent

                var headers = HTTPFields()
                headers[.contentType] = "application/octet-stream"
                headers[.contentDisposition] = "attachment; filename=\"\(fileName)\""
                headers[.contentLength] = String(fileSize)

                // Stream file in chunks to avoid loading entire file into memory
                let filePath = targetURL.path
                let stream = AsyncStream<ByteBuffer> { continuation in
                    Task.detached {
                        guard let fileHandle = FileHandle(forReadingAtPath: filePath) else {
                            continuation.finish()
                            return
                        }
                        defer { try? fileHandle.close() }

                        let chunkSize = 256 * 1024 // 256KB chunks
                        while let chunk = try? fileHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                            continuation.yield(ByteBuffer(data: chunk))
                        }
                        continuation.finish()
                    }
                }

                return Response(
                    status: .ok,
                    headers: headers,
                    body: .init(asyncSequence: stream)
                )
            } catch {
                return Response(status: .internalServerError)
            }
        }

        // Folder ZIP download endpoint with streaming
        router.get("/api/download-zip") { request, _ -> Response in
            let fm = FileManager.default
            let rawPath = request.uri.queryParameters.get("path") ?? ""
            let pathParam = rawPath.removingPercentEncoding ?? rawPath
            let targetURL = (pathParam.isEmpty ? docsDir : docsDir.appendingPathComponent(pathParam)).standardizedFileURL
            let standardizedDocsPath = docsDir.standardizedFileURL.path

            guard targetURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }

            guard fm.fileExists(atPath: targetURL.path) else {
                return Response(status: .notFound)
            }

            do {
                let zipFileName = (targetURL.lastPathComponent.isEmpty ? "media" : targetURL.lastPathComponent) + ".zip"
                // Use UUID to avoid conflicts with concurrent downloads
                let zipURL = tempDir.appendingPathComponent(UUID().uuidString + "_" + zipFileName)

                // Create zip without compression to save CPU/battery
                try fm.zipItem(at: targetURL, to: zipURL, compressionMethod: .none)

                let attrs = try fm.attributesOfItem(atPath: zipURL.path)
                let fileSize = (attrs[.size] as? Int64) ?? 0

                var headers = HTTPFields()
                headers[.contentType] = "application/zip"
                headers[.contentDisposition] = "attachment; filename=\"\(zipFileName)\""
                headers[.contentLength] = String(fileSize)

                // Stream ZIP in chunks to avoid loading entire file into memory
                let zipPath = zipURL.path
                let stream = AsyncStream<ByteBuffer> { continuation in
                    Task.detached {
                        guard let fileHandle = FileHandle(forReadingAtPath: zipPath) else {
                            continuation.finish()
                            return
                        }
                        defer {
                            try? fileHandle.close()
                            // Clean up temp ZIP file after streaming
                            try? FileManager.default.removeItem(atPath: zipPath)
                        }

                        let chunkSize = 256 * 1024 // 256KB chunks
                        while let chunk = try? fileHandle.read(upToCount: chunkSize), !chunk.isEmpty {
                            continuation.yield(ByteBuffer(data: chunk))
                        }
                        continuation.finish()
                    }
                }

                return Response(
                    status: .ok,
                    headers: headers,
                    body: .init(asyncSequence: stream)
                )
            } catch {
                #if DEBUG
                print("Zip error: \(error)")
                #endif
                return Response(status: .internalServerError)
            }
        }

        // Upload Negotiation Endpoint
        router.post("/api/upload/negotiate") { request, context -> Response in
            let fm = FileManager.default
            
            guard let buffer = try? await request.body.collect(upTo: .max) else {
                return Response(status: .badRequest)
            }
            
            guard let req = try? JSONDecoder().decode(NegotiateRequest.self, from: Data(buffer: buffer)) else {
                return Response(status: .badRequest)
            }
            
            // Validate root path
            let rootURL = req.rootPath.isEmpty ? docsDir : docsDir.appendingPathComponent(req.rootPath)
            let standardizedDocsPath = docsDir.standardizedFileURL.path
            
            guard rootURL.standardizedFileURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }
            
            // List existing files for comparison (if root exists)
            var existingFiles: [String: (size: Int64, modified: Int64)] = [:]
            if fm.fileExists(atPath: rootURL.path) {
                let entries = (try? Self.listFilesRecursively(
                    at: rootURL,
                    basePath: req.rootPath,
                    documentsDirectory: docsDir
                )) ?? []

                #if DEBUG
                print("[NEGOTIATE] Found \(entries.count) existing files in rootPath: '\(req.rootPath)'")
                #endif

                for entry in entries {
                    if let path = entry["path"] as? String,
                       let size = entry["size"] as? Int64,
                       let mod = entry["lastModified"] as? Int64 {
                        existingFiles[path] = (size, mod)
                        #if DEBUG
                        print("[NEGOTIATE] Existing file: '\(path)' (\(size) bytes)")
                        #endif
                    }
                }
            }
            
            var filesToUpload: [String] = []
            var deletedFiles: [String] = []
            var clientPathsSet: Set<String> = []
            
            // 1. Determine what to upload
            for file in req.files {
                let fullPath = req.rootPath.isEmpty ? file.path : "\(req.rootPath)/\(file.path)"
                clientPathsSet.insert(fullPath)

                #if DEBUG
                print("[NEGOTIATE] Checking client file: '\(file.path)' -> fullPath: '\(fullPath)'")
                #endif

                if let existing = existingFiles[fullPath] {
                    if req.mode == "copy" {
                        // Copy mode: skip if file exists (any size) to avoid duplicates
                        #if DEBUG
                        print("[NEGOTIATE COPY] Skipping existing file: \(fullPath) (server: \(existing.size) bytes, client: \(file.size) bytes)")
                        #endif
                        continue
                    } else {
                        // Sync mode: skip only if size matches, otherwise re-upload
                        if existing.size != file.size {
                            #if DEBUG
                            print("[NEGOTIATE SYNC] Re-uploading changed file: \(fullPath) (server: \(existing.size) bytes, client: \(file.size) bytes)")
                            #endif
                            filesToUpload.append(file.path)
                        } else {
                            #if DEBUG
                            print("[NEGOTIATE SYNC] Skipping identical file: \(fullPath)")
                            #endif
                        }
                    }
                } else {
                    // File doesn't exist - upload in both modes
                    #if DEBUG
                    print("[NEGOTIATE] New file to upload: \(fullPath)")
                    #endif
                    filesToUpload.append(file.path)
                }
            }
            
            // 2. Determine what to delete (Sync mode + folder upload only)
            // Only delete files when syncing an entire folder, not individual files
            if req.mode == "sync" && req.isFolder && fm.fileExists(atPath: rootURL.path) {
                #if DEBUG
                print("[NEGOTIATE SYNC] Starting deletion check for folder sync")
                print("[NEGOTIATE SYNC] Client paths: \(clientPathsSet)")
                print("[NEGOTIATE SYNC] Existing files: \(existingFiles.keys)")
                #endif

                for (existingPath, _) in existingFiles {
                    if !clientPathsSet.contains(existingPath) {
                        let urlToDelete = docsDir.appendingPathComponent(existingPath)
                        try? fm.removeItem(at: urlToDelete)
                        deletedFiles.append(existingPath)
                        #if DEBUG
                        print("[NEGOTIATE SYNC] Deleted file not in upload list: \(existingPath)")
                        #endif
                    }
                }

                Self.removeEmptyDirectories(in: rootURL)
            }
            
            Task { @MainActor in
                NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
            }
            
            let response = NegotiateResponse(upload: filesToUpload, deleted: deletedFiles)
            let jsonData = try JSONSerialization.data(withJSONObject: [
                "upload": response.upload,
                "deleted": response.deleted
            ])
            
            var headers = HTTPFields()
            headers[.contentType] = "application/json"
            return Response(
                status: .ok,
                headers: headers,
                body: .init(byteBuffer: ByteBuffer(data: jsonData))
            )
        }

        // Stream Upload Endpoint (Sequential/Streaming)
        router.post("/api/upload-stream") { request, context -> Response in
            let fm = FileManager.default

            guard let pathParam = request.uri.queryParameters.get("path") else {
                return Response(status: .badRequest)
            }

            let relativePath = pathParam.removingPercentEncoding ?? pathParam
            let standardizedDocsPath = docsDir.standardizedFileURL.path
            let destinationURL = docsDir.appendingPathComponent(relativePath).standardizedFileURL

            guard destinationURL.path.hasPrefix(standardizedDocsPath) else {
                return Response(status: .forbidden)
            }

            let directoryURL = destinationURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: directoryURL.path) {
                try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            }

            let mode = request.uri.queryParameters.get("mode") ?? "copy"
            let lastModified = request.uri.queryParameters.get("lastModified")

            var finalURL = destinationURL
            let fileExists = fm.fileExists(atPath: destinationURL.path)

            if mode == "copy" {
                // Copy mode: never replace existing files, create unique name instead
                if fileExists {
                    finalURL = Self.uniqueFileURL(for: destinationURL)
                }
            } else {
                // Sync mode: replace existing files
                if fileExists {
                    try? fm.removeItem(at: destinationURL)
                }
            }

            fm.createFile(atPath: finalURL.path, contents: nil)

            guard let fileHandle = try? FileHandle(forWritingTo: finalURL) else {
                return Response(status: .internalServerError)
            }
            
            defer {
                try? fileHandle.close() // Ensure file handle is closed
                
                if let tsString = lastModified, let ts = Double(tsString) {
                    let date = Date(timeIntervalSince1970: ts / 1000.0)
                    try? fm.setAttributes([.modificationDate: date], ofItemAtPath: finalURL.path)
                }
            }
            
            for try await chunk in request.body {
                let data = Data(buffer: chunk)
                try? fileHandle.write(contentsOf: data)
            }
            
            Task { @MainActor in
                NotificationCenter.default.post(name: .ecoboxLibraryDidChange, object: nil)
            }

            return Response(status: .ok)
        }
    }

    // MARK: - Helper Methods

    nonisolated private static func listDirectory(at url: URL, documentsDirectory: URL) throws -> [[String: Any]] {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey, .isHiddenKey, .contentModificationDateKey]
        let contents = try fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsPackageDescendants]
        )

        let visible = contents.filter { item in
            let values = try? item.resourceValues(forKeys: resourceKeys)
            let isTranscript = item.pathExtension.lowercased() == "transcript"
            return (values?.isHidden ?? false) == false && !isTranscript
        }

        let standardizedDocsPath = documentsDirectory.standardizedFileURL.path

        var entries: [[String: Any]] = []
        for item in visible {
            let values = try item.resourceValues(forKeys: resourceKeys)
            let isDir = values.isDirectory ?? false

            let standardizedItemPath = item.standardizedFileURL.path
            let relativePath: String
            if standardizedItemPath.hasPrefix(standardizedDocsPath + "/") {
                relativePath = String(standardizedItemPath.dropFirst(standardizedDocsPath.count + 1))
            } else if standardizedItemPath.hasPrefix(standardizedDocsPath) {
                relativePath = String(standardizedItemPath.dropFirst(standardizedDocsPath.count))
            } else {
                relativePath = item.lastPathComponent
            }

            var entry: [String: Any] = [
                "name": item.lastPathComponent,
                "isDirectory": isDir,
                "path": relativePath
            ]

            if !isDir {
                entry["size"] = Int64(values.fileSize ?? 0)
                if let modDate = values.contentModificationDate {
                    entry["lastModified"] = Int64(modDate.timeIntervalSince1970 * 1000)
                }
            } else {
                let dirSize = (try? Self.directorySize(at: item)) ?? 0
                entry["size"] = dirSize
            }

            entries.append(entry)
        }

        return entries.sorted { a, b in
            let aIsDir = a["isDirectory"] as? Bool ?? false
            let bIsDir = b["isDirectory"] as? Bool ?? false
            if aIsDir != bIsDir { return aIsDir && !bIsDir }
            let aName = a["name"] as? String ?? ""
            let bName = b["name"] as? String ?? ""
            return aName.localizedCaseInsensitiveCompare(bName) == .orderedAscending
        }
    }

    /// Lists all files recursively with metadata for sync comparison
    nonisolated private static func listFilesRecursively(at url: URL, basePath: String, documentsDirectory: URL) throws -> [[String: Any]] {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isHiddenKey, .fileSizeKey, .contentModificationDateKey]

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) else { return [] }

        let standardizedDocsPath = documentsDirectory.standardizedFileURL.path
        var files: [[String: Any]] = []

        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }

            guard values.isRegularFile == true, values.isHidden != true else { continue }
            guard item.pathExtension.lowercased() != "transcript" else { continue }

            let standardizedItemPath = item.standardizedFileURL.path
            let relativePath: String
            if standardizedItemPath.hasPrefix(standardizedDocsPath + "/") {
                relativePath = String(standardizedItemPath.dropFirst(standardizedDocsPath.count + 1))
            } else {
                continue
            }

            var entry: [String: Any] = [
                "path": relativePath,
                "size": Int64(values.fileSize ?? 0)
            ]

            if let modDate = values.contentModificationDate {
                entry["lastModified"] = Int64(modDate.timeIntervalSince1970 * 1000)
            }

            files.append(entry)
        }

        return files
    }

    nonisolated private static func directorySize(at url: URL) throws -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsPackageDescendants, .skipsHiddenFiles]
        ) else { return 0 }

        for case let item as URL in enumerator {
            guard let values = try? item.resourceValues(forKeys: keys) else { continue }
            if values.isRegularFile == true {
                let size = (values.totalFileAllocatedSize ?? values.fileAllocatedSize) ?? 0
                total += Int64(size)
            }
        }
        return total
    }

    nonisolated private static func uniqueFileURL(for url: URL) -> URL {
        let fm = FileManager.default
        var counter = 1
        let directory = url.deletingLastPathComponent()
        let filename = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension

        var newURL = url
        while fm.fileExists(atPath: newURL.path) {
            let newFilename = ext.isEmpty ? "\(filename) \(counter)" : "\(filename) \(counter).\(ext)"
            newURL = directory.appendingPathComponent(newFilename)
            counter += 1
        }

        return newURL
    }

    /// Recursively removes empty directories within the given directory
    nonisolated private static func removeEmptyDirectories(in directory: URL) {
        let fm = FileManager.default
        #if DEBUG
        print("[CLEANUP] Scanning for empty directories in: \(directory.path)")
        #endif

        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        // Collect all directories (we need to process deepest first)
        var directories: [URL] = []
        for case let item as URL in enumerator {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey])
            if values?.isDirectory == true {
                directories.append(item)
            }
        }

        #if DEBUG
        print("[CLEANUP] Found \(directories.count) subdirectories")
        #endif

        // Sort by path length descending (deepest first)
        directories.sort { $0.path.count > $1.path.count }

        // Remove empty directories (ignoring hidden files)
        for dir in directories {
            let contents = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isHiddenKey], options: [])) ?? []

            // Filter out hidden files and system files
            let visibleContents = contents.filter { url in
                guard let values = try? url.resourceValues(forKeys: [.isHiddenKey]) else { return true }
                return values.isHidden != true
            }

            if visibleContents.isEmpty {
                #if DEBUG
                print("[CLEANUP] Removing empty directory: \(dir.path)")
                #endif
                try? fm.removeItem(at: dir)
            } else {
                #if DEBUG
                print("[CLEANUP] Directory not empty (\(visibleContents.count) visible items): \(dir.path)")
                #endif
            }
        }
    }

    // MARK: - Web Interface HTML

    nonisolated static let webInterfaceHTML = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>Media Server</title>
        <style>
            * { box-sizing: border-box; margin: 0; padding: 0; }
            body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, Cantarell, sans-serif; line-height: 1.6; color: #333; max-width: 1200px; margin: 0 auto; padding: 20px; background: #f5f5f5; }
            h1 { margin-bottom: 20px; color: #2c3e50; }
            .container { background: white; padding: 20px; border-radius: 8px; box-shadow: 0 2px 4px rgba(0,0,0,0.1); }
            .breadcrumb { margin-bottom: 15px; padding: 10px; background: #f8f9fa; border-radius: 4px; }
            .breadcrumb a { color: #007AFF; text-decoration: none; margin-right: 5px; }
            button { padding: 10px 20px; background: #007AFF; color: white; border: none; border-radius: 6px; cursor: pointer; font-size: 14px; transition: background 0.3s; margin-right: 10px; }
            button:hover { background: #0056b3; }
            button:disabled { background: #ccc; cursor: not-allowed; }
            table { width: 100%; border-collapse: collapse; margin-top: 15px; }
            th, td { padding: 12px; text-align: left; border-bottom: 1px solid #ddd; }
            th { background: #f8f9fa; font-weight: 600; }
            tr:hover { background: #f8f9fa; }
            a.file-link { color: #007AFF; text-decoration: none; }
            .upload-controls { margin-bottom: 20px; padding: 15px; background: #f8f9fa; border-radius: 6px; display: flex; flex-wrap: wrap; gap: 15px; align-items: center; }
            .radio-group { display: flex; gap: 15px; align-items: center; }
            .radio-group label { cursor: pointer; display: flex; align-items: center; gap: 5px; }
            input[type="file"] { display: none; }
            .status-message { padding: 12px; margin: 15px 0; border-radius: 6px; font-weight: 500; }
            .status-success { background: #d4edda; color: #155724; border: 1px solid #c3e6cb; }
            .status-error { background: #f8d7da; color: #721c24; border: 1px solid #f5c6cb; }
            .status-info { background: #d1ecf1; color: #0c5460; border: 1px solid #bee5eb; }
            .loading { opacity: 0.6; pointer-events: none; }
            .header-actions { display: flex; justify-content: space-between; align-items: center; margin-bottom: 15px; }
            
            /* Progress Bar Styles */
            .progress-container { margin-top: 15px; }
            .progress-label { font-weight: 600; margin-bottom: 5px; display: flex; justify-content: space-between; }
            .progress-details { font-size: 14px; color: #666; margin-top: 4px; }
            progress { width: 100%; height: 20px; border-radius: 10px; }
            progress::-webkit-progress-bar { background-color: #eee; border-radius: 10px; }
            progress::-webkit-progress-value { background-color: #007AFF; border-radius: 10px; }
            progress::-moz-progress-bar { background-color: #007AFF; border-radius: 10px; }
        </style>
    </head>
    <body>
        <h1>Media Server</h1>

        <div class="container">
            <div class="upload-controls">
                <div class="radio-group" role="radiogroup" aria-label="Upload Mode">
                    <span style="font-weight: 600;">Mode:</span>
                    <label for="copy-mode">
                        <input type="radio" name="upload-mode" id="copy-mode" value="copy" checked> Copy
                    </label>
                    <label for="sync-mode">
                        <input type="radio" name="upload-mode" id="sync-mode" value="sync"> Sync
                    </label>
                </div>
                
                <button onclick="document.getElementById('file-upload').click()" id="upload-files-btn">Upload Files</button>
                <button onclick="document.getElementById('folder-upload').click()" id="upload-folder-btn">Upload Folder</button>
                
                <input type="file" id="file-upload" multiple onchange="uploadFiles('files')">
                <input type="file" id="folder-upload" webkitdirectory directory multiple onchange="uploadFiles('folder')">
            </div>

            <div id="upload-status" role="status" aria-live="polite"></div>

            <div class="header-actions">
                <div class="breadcrumb" id="breadcrumb" role="navigation"></div>
                <button onclick="downloadCurrentFolder()" id="download-folder-btn" style="margin-right: 0;">Download ZIP</button>
            </div>
            
            <div id="file-list-container" role="status" aria-live="polite"></div>
        </div>

        <script>
            let currentPath = '';

            // Localization
            const translations = {
                en: {
                    title: 'Media Server',
                    home: 'Home',
                    name: 'Name',
                    size: 'Size',
                    action: 'Action',
                    downloadZip: 'Download ZIP',
                    download: 'Download',
                    downloadFolderAs: 'Download {name} folder as ZIP',
                    downloadFile: 'Download file {name}',
                    emptyFolder: 'This folder is empty.',
                    loadError: 'Failed to load files: {error}',
                    uploadFiles: 'Upload Files',
                    uploadFolder: 'Upload Folder',
                    selectFilesError: 'Please select files to upload.',
                    selectFolderError: 'Please select a folder to upload.',
                    negotiating: 'Negotiating uploads...',
                    uploadingProgress: 'Uploading {current}/{total}: {filename}',
                    progressDetail: '{percent}% ({uploaded} / {totalSize})',
                    uploadSuccess: 'Successfully uploaded {count} file(s).',
                    uploadSuccessWithSkipped: 'Uploaded {count} file(s), skipped {skipped} unchanged.',
                    uploadSkippedAll: 'All {skipped} file(s) are unchanged, nothing to upload.',
                    uploadWithDeleted: 'Uploaded {count}, skipped {skipped}, deleted {deleted} file(s).',
                    syncNoChanges: 'No changes. Deleted {deleted} file(s).',
                    uploadErrors: 'Upload completed with errors:',
                    uploadFailed: 'Upload failed: {error}',
                    copyMode: 'Copy',
                    syncMode: 'Sync'
                },
                es: {
                    title: 'Servidor de Medios',
                    home: 'Inicio',
                    name: 'Nombre',
                    size: 'Tamaño',
                    action: 'Acción',
                    downloadZip: 'Descargar ZIP',
                    download: 'Descargar',
                    downloadFolderAs: 'Descargar carpeta {name} como ZIP',
                    downloadFile: 'Descargar archivo {name}',
                    emptyFolder: 'Esta carpeta está vacía.',
                    loadError: 'Error al cargar archivos: {error}',
                    uploadFiles: 'Subir Archivos',
                    uploadFolder: 'Subir Carpeta',
                    selectFilesError: 'Por favor, selecciona archivos para subir.',
                    selectFolderError: 'Por favor, selecciona una carpeta para subir.',
                    negotiating: 'Negociando subidas...',
                    uploadingProgress: 'Subiendo {current}/{total}: {filename}',
                    progressDetail: '{percent}% ({uploaded} / {totalSize})',
                    uploadSuccess: 'Se subieron {count} archivo(s) exitosamente.',
                    uploadSuccessWithSkipped: 'Se subieron {count} archivo(s), se omitieron {skipped} sin cambios.',
                    uploadSkippedAll: 'Los {skipped} archivo(s) no han cambiado, nada que subir.',
                    uploadWithDeleted: 'Subidos {count}, omitidos {skipped}, eliminados {deleted} archivo(s).',
                    syncNoChanges: 'Sin cambios. Se eliminaron {deleted} archivo(s).',
                    uploadErrors: 'Subida completada con errores:',
                    uploadFailed: 'Error en la subida: {error}',
                    copyMode: 'Copiar',
                    syncMode: 'Sincronizar'
                },
                el: {
                    title: 'Διακομιστής Πολυμέσων',
                    home: 'Αρχική',
                    name: 'Όνομα',
                    size: 'Μέγεθος',
                    action: 'Ενέργεια',
                    downloadZip: 'Λήψη ZIP',
                    download: 'Λήψη',
                    downloadFolderAs: 'Λήψη φακέλου {name} ως ZIP',
                    downloadFile: 'Λήψη αρχείου {name}',
                    emptyFolder: 'Αυτός ο φάκελος είναι κενός.',
                    loadError: 'Αποτυχία φόρτωσης αρχείων: {error}',
                    uploadFiles: 'Μεταφόρτωση Αρχείων',
                    uploadFolder: 'Μεταφόρτωση Φακέλου',
                    selectFilesError: 'Παρακαλώ επιλέξτε αρχεία για μεταφόρτωση.',
                    selectFolderError: 'Παρακαλώ επιλέξτε φάκελο για μεταφόρτωση.',
                    negotiating: 'Διαπραγμάτευση μεταφορτώσεων...',
                    uploadingProgress: 'Μεταφόρτωση {current}/{total}: {filename}',
                    progressDetail: '{percent}% ({uploaded} / {totalSize})',
                    uploadSuccess: 'Μεταφορτώθηκαν επιτυχώς {count} αρχείο(α).',
                    uploadSuccessWithSkipped: 'Μεταφορτώθηκαν {count} αρχείο(α), παραλείφθηκαν {skipped} αμετάβλητα.',
                    uploadSkippedAll: 'Όλα τα {skipped} αρχεία είναι αμετάβλητα, τίποτα για μεταφόρτωση.',
                    uploadWithDeleted: 'Μεταφορτώθηκαν {count}, παραλείφθηκαν {skipped}, διαγράφηκαν {deleted} αρχείο(α).',
                    syncNoChanges: 'Χωρίς αλλαγές. Διαγράφηκαν {deleted} αρχείο(α).',
                    uploadErrors: 'Η μεταφόρτωση ολοκληρώθηκε με σφάλματα:',
                    uploadFailed: 'Αποτυχία μεταφόρτωσης: {error}',
                    copyMode: 'Αντιγραφή',
                    syncMode: 'Συγχρονισμός'
                },
                pl: {
                    title: 'Serwer multimediów',
                    home: 'Główna',
                    name: 'Nazwa',
                    size: 'Rozmiar',
                    action: 'Akcja',
                    downloadZip: 'Pobierz ZIP',
                    download: 'Pobierz',
                    downloadFolderAs: 'Pobierz folder {name} jako ZIP',
                    downloadFile: 'Pobierz plik {name}',
                    emptyFolder: 'Ten folder jest pusty.',
                    loadError: 'Nie udało się załadować plików: {error}',
                    uploadFiles: 'Prześlij pliki',
                    uploadFolder: 'Prześlij folder',
                    selectFilesError: 'Proszę wybrać pliki do przesłania.',
                    selectFolderError: 'Proszę wybrać folder do przesłania.',
                    negotiating: 'Negocjowanie przesyłania...',
                    uploadingProgress: 'Przesyłanie {current}/{total}: {filename}',
                    progressDetail: '{percent}% ({uploaded} / {totalSize})',
                    uploadSuccess: 'Pomyślnie przesłano {count} plik(ów).',
                    uploadSuccessWithSkipped: 'Przesłano {count} plik(ów), pominięto {skipped} bez zmian.',
                    uploadSkippedAll: 'Wszystkie {skipped} plik(ów) są bez zmian, nic do przesłania.',
                    uploadWithDeleted: 'Przesłano {count}, pominięto {skipped}, usunięto {deleted} plik(ów).',
                    syncNoChanges: 'Brak zmian. Usunięto {deleted} plik(ów).',
                    uploadErrors: 'Przesyłanie zakończone z błędami:',
                    uploadFailed: 'Przesyłanie nie powiodło się: {error}',
                    copyMode: 'Kopiuj',
                    syncMode: 'Synchronizuj'
                }
            };

            const appLang = '{{APP_LANGUAGE}}';
            const lang = translations[appLang] ? appLang : 'en';
            const t = translations[lang];

            function localize(key, replacements = {}) {
                let str = t[key] || translations.en[key] || key;
                for (const [k, v] of Object.entries(replacements)) {
                    str = str.replace(`{${k}}`, v);
                }
                return str;
            }

            function applyTranslations() {
                document.querySelector('h1').textContent = t.title;
                document.getElementById('upload-files-btn').textContent = t.uploadFiles;
                document.getElementById('upload-folder-btn').textContent = t.uploadFolder;
                document.getElementById('download-folder-btn').textContent = t.downloadZip;
                
                const copyLabel = document.querySelector('label[for="copy-mode"]');
                const syncLabel = document.querySelector('label[for="sync-mode"]');
                if (copyLabel) {
                    const input = copyLabel.querySelector('input');
                    copyLabel.innerHTML = '';
                    copyLabel.appendChild(input);
                    copyLabel.appendChild(document.createTextNode(' ' + t.copyMode));
                }
                if (syncLabel) {
                    const input = syncLabel.querySelector('input');
                    syncLabel.innerHTML = '';
                    syncLabel.appendChild(input);
                    syncLabel.appendChild(document.createTextNode(' ' + t.syncMode));
                }
            }

            async function loadFiles(path = '') {
                const container = document.getElementById('file-list-container');
                container.classList.add('loading');
                try {
                    const response = await fetch(`/api/files?path=${encodeURIComponent(path)}`);
                    const data = await response.json();
                    if (data.error) {
                        container.innerHTML = `<div class="status-message status-error">${data.error}</div>`;
                        return;
                    }
                    currentPath = data.path;
                    renderBreadcrumb(currentPath);
                    renderFileTable(data.items);
                    updateDownloadButtonLabel();
                } catch (error) {
                    container.innerHTML = `<div class="status-message status-error">${localize('loadError', { error: error.message })}</div>`;
                } finally {
                    container.classList.remove('loading');
                }
            }

            function renderBreadcrumb(path) {
                const breadcrumb = document.getElementById('breadcrumb');
                const parts = path ? path.split('/').filter(p => p) : [];
                let html = `<a href="#" onclick="navigateToPath(''); return false;">${t.home}</a>`;
                let accumulated = '';
                for (const part of parts) {
                    accumulated += (accumulated ? '/' : '') + part;
                    html += ` / <a href="#" onclick="navigateToPath('${accumulated.replace(/'/g, "\'")}')"; return false;">${part}</a>`;
                }
                breadcrumb.innerHTML = html;
            }

            function navigateToPath(path) { loadFiles(path); }

            function renderFileTable(items) {
                const container = document.getElementById('file-list-container');
                if (items.length === 0) {
                    container.innerHTML = `<p class="status-message status-info">${t.emptyFolder}</p>`;
                    return;
                }
                let html = `<table><thead><tr><th>${t.name}</th><th>${t.size}</th><th>${t.action}</th></tr></thead><tbody>`;
                for (const item of items) {
                    const name = item.name;
                    const size = formatSize(item.size);
                    const path = item.path;
                    const escapedName = name.replace(/'/g, "\'").replace(/"/g, '&quot;');
                    if (item.isDirectory) {
                        const downloadLinkText = localize('downloadFolderAs', { name: name });
                        html += `<tr>
                            <td><a href="#" class="file-link" onclick="navigateToPath('${path.replace(/'/g, "\'")}')"; return false;"><span aria-hidden="true" class="icon">📁</span>${name}</a></td>
                            <td>${size}</td>
                            <td><a href="/api/download-zip?path=${encodeURIComponent(path)}" download="${escapedName}.zip" class="file-link">${downloadLinkText}</a></td>
                        </tr>`;
                    } else {
                        const downloadLabel = localize('downloadFile', { name: escapedName });
                        html += `<tr>
                            <td><span><span aria-hidden="true" class="icon">📄</span>${name}</span></td>
                            <td>${size}</td>
                            <td><a href="/api/download?path=${encodeURIComponent(path)}" download="${escapedName}" class="file-link" aria-label="${downloadLabel}">${t.download}</a></td>
                        </tr>`;
                    }
                }
                html += '</tbody></table>';
                container.innerHTML = html;
            }

            function formatSize(bytes) {
                if (bytes === 0) return '0 B';
                const k = 1024;
                const sizes = ['B', 'KB', 'MB', 'GB'];
                const i = Math.floor(Math.log(bytes) / Math.log(k));
                return parseFloat((bytes / Math.pow(k, i)).toFixed(2)) + ' ' + sizes[i];
            }

            function downloadCurrentFolder() {
                const path = currentPath;
                const folderName = path ? path.split('/').pop() : 'Home';
                window.location.href = `/api/download-zip?path=${encodeURIComponent(path)}`;
            }

            function updateDownloadButtonLabel() {
                const btn = document.getElementById('download-folder-btn');
                const folderName = currentPath ? currentPath.split('/').pop() : t.home;
                btn.setAttribute('aria-label', localize('downloadFolderAs', { name: folderName }));
            }

            // XHR Helper for Progress
            function uploadFileWithProgress(url, file, onProgress) {
                return new Promise((resolve, reject) => {
                    const xhr = new XMLHttpRequest();
                    xhr.open('POST', url);
                    xhr.upload.onprogress = (e) => {
                        if (e.lengthComputable) {
                            onProgress(e.loaded, e.total);
                        }
                    };
                    xhr.onload = () => {
                        if (xhr.status >= 200 && xhr.status < 300) {
                            resolve(xhr.status);
                        } else {
                            reject(new Error('Server returned ' + xhr.status));
                        }
                    };
                    xhr.onerror = () => reject(new Error('Network error'));
                    xhr.send(file);
                });
            }

            async function uploadFiles(type = 'files') {
                const isFolder = type === 'folder';
                const fileInput = document.getElementById(isFolder ? 'folder-upload' : 'file-upload');
                const statusDiv = document.getElementById('upload-status');
                const filesBtn = document.getElementById('upload-files-btn');
                const folderBtn = document.getElementById('upload-folder-btn');
                const mode = document.querySelector('input[name="upload-mode"]:checked').value;

                if (!fileInput.files || fileInput.files.length === 0) {
                    // For the new simplified UI, we don't need an error if cancel is pressed, just return.
                    // But if user actually invoked it... the input is hidden and triggered via JS.
                    // The onchange event handles it. If files.length is 0, user cancelled or something.
                    return; 
                }

                filesBtn.disabled = true;
                folderBtn.disabled = true;

                let fileList = [];
                let fileMap = new Map();
                
                let checkPath = currentPath;
                if (isFolder && fileInput.files.length > 0) {
                    const firstRelPath = fileInput.files[0].webkitRelativePath;
                    const topFolder = firstRelPath.split('/')[0];
                    checkPath = currentPath ? currentPath + '/' + topFolder : topFolder;
                }

                for (let i = 0; i < fileInput.files.length; i++) {
                    const file = fileInput.files[i];
                    let relativePath = file.webkitRelativePath || file.name;
                    let negotiationPath = relativePath;
                    if (isFolder) {
                        const parts = relativePath.split('/');
                        parts.shift();
                        negotiationPath = parts.join('/');
                    }
                    fileList.push({ path: negotiationPath, size: file.size, lastModified: file.lastModified });
                    fileMap.set(negotiationPath, file);
                }

                statusDiv.innerHTML = `<div class="status-message status-info">${t.negotiating}</div>`;

                let errors = [];
                let uploadedCount = 0;
                let deletedCount = 0;
                let skippedCount = 0;

                try {
                    const negotiateResp = await fetch('/api/upload/negotiate', {
                        method: 'POST',
                        headers: { 'Content-Type': 'application/json' },
                        body: JSON.stringify({
                            rootPath: checkPath,
                            mode: mode,
                            files: fileList,
                            isFolder: isFolder
                        })
                    });
                    
                    const negotiation = await negotiateResp.json();
                    if (negotiation.deleted) {
                        deletedCount = negotiation.deleted.length;
                    }
                    const filesToUpload = negotiation.upload;
                    skippedCount = fileList.length - filesToUpload.length;

                    const totalFiles = filesToUpload.length;
                    
                    // Create initial progress UI
                    statusDiv.innerHTML = `
                        <div class="status-message status-info">
                            <div class="progress-label" id="progress-label">
                                <span id="progress-text"></span>
                                <span id="progress-percent">0%</span>
                            </div>
                            <progress id="upload-progress" value="0" max="100" aria-labelledby="progress-text"></progress>
                            <div class="progress-details" id="progress-details"></div>
                        </div>
                    `;
                    
                    const progressText = document.getElementById('progress-text');
                    const progressPercent = document.getElementById('progress-percent');
                    const progressBar = document.getElementById('upload-progress');
                    const progressDetails = document.getElementById('progress-details');

                    for (let i = 0; i < totalFiles; i++) {
                        const path = filesToUpload[i];
                        const file = fileMap.get(path);
                        if (!file) continue;
                        
                        const fullDestPath = checkPath ? checkPath + '/' + path : path;
                        const uploadUrl = `/api/upload-stream?path=${encodeURIComponent(fullDestPath)}&mode=${mode}&lastModified=${file.lastModified}`;
                        
                        // Update progress for current file
                        const updateUI = (loaded, total) => {
                            const percent = Math.round((loaded / total) * 100);
                            
                            progressText.textContent = localize('uploadingProgress', { 
                                current: i + 1, 
                                total: totalFiles, 
                                filename: file.name 
                            });
                            progressPercent.textContent = `${percent}%`;
                            
                            progressBar.value = loaded;
                            progressBar.max = total;
                            
                            progressDetails.textContent = localize('progressDetail', {
                                percent: percent,
                                uploaded: formatSize(loaded),
                                totalSize: formatSize(total)
                            });
                        };

                        // Initial UI state for file
                        updateUI(0, file.size);

                        try {
                            await uploadFileWithProgress(uploadUrl, file, updateUI);
                            uploadedCount++;
                        } catch (e) {
                            errors.push(`${file.name}: ${e.message}`);
                        }
                    }
                    
                    let msg;
                    if (errors.length > 0) {
                         let errorHtml = `<div class="status-message status-error">${t.uploadErrors}<ul>`;
                        for (const error of errors) { errorHtml += `<li>${error}</li>`; } 
                        errorHtml += '</ul></div>';
                        statusDiv.innerHTML = errorHtml;
                    } else {
                         if (deletedCount > 0 || skippedCount > 0) {
                            if (uploadedCount === 0 && skippedCount > 0 && deletedCount > 0) {
                                msg = localize('syncNoChanges', { deleted: deletedCount });
                            } else if (deletedCount > 0) {
                                msg = localize('uploadWithDeleted', { count: uploadedCount, skipped: skippedCount, deleted: deletedCount });
                            } else {
                                msg = localize('uploadSuccessWithSkipped', { count: uploadedCount, skipped: skippedCount });
                            }
                        } else {
                            msg = localize('uploadSuccess', { count: uploadedCount });
                        }
                        if (uploadedCount === 0 && deletedCount === 0 && skippedCount > 0) {
                            msg = localize('uploadSkippedAll', { skipped: skippedCount });
                        }
                        statusDiv.innerHTML = `<div class="status-message status-success">${msg}</div>`;
                        fileInput.value = ''; // clear input
                        loadFiles(currentPath); // Always refresh current path
                    }
                } catch (error) {
                    statusDiv.innerHTML = `<div class="status-message status-error">${localize('uploadFailed', { error: error.message })}</div>`;
                    console.error(error);
                } finally {
                    filesBtn.disabled = false;
                    folderBtn.disabled = false;
                }
            }

            document.addEventListener('keydown', function(e) {
                if (e.key === 'Escape' && currentPath) {
                    const parts = currentPath.split('/').filter(p => p);
                    parts.pop();
                    navigateToPath(parts.join('/'));
                }
            });

            applyTranslations();
            loadFiles();
        </script>
    </body>
    </html>
    """
}