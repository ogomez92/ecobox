import Foundation
import AVFoundation

/// Utilities for working with chaptered folders (audiobooks represented as a folder of audio files)
enum ChapteredFolder {
    /// Marker file that indicates a folder is chaptered
    static let markerFileName = ".CHAPTERED"

    /// DAISY book navigation file names
    static let daisyMarkers = ["ncc.xml", "Navigation.xml", "ncc.html"]

    /// Check if a folder is a DAISY book (has DAISY navigation files)
    static func isDaisyBook(_ folderURL: URL) -> Bool {
        guard isDirectory(folderURL) else { return false }

        // Check for DAISY markers in the folder itself
        for marker in daisyMarkers {
            let daisyURL = folderURL.appendingPathComponent(marker)
            if FileManager.default.fileExists(atPath: daisyURL.path) {
                return true
            }
        }

        // Check for multi-volume DAISY structure (e.g., "1 of 2", "2 of 2" subdirectories)
        let volumes = getVolumeSubdirectories(in: folderURL)
        if !volumes.isEmpty {
            // Check if any volume contains DAISY markers
            for volumeURL in volumes {
                for marker in daisyMarkers {
                    let daisyURL = volumeURL.appendingPathComponent(marker)
                    if FileManager.default.fileExists(atPath: daisyURL.path) {
                        return true
                    }
                }
            }
        }

        return false
    }

    /// Get volume subdirectories (e.g., "1 of 2", "2 of 2") in a folder
    static func getVolumeSubdirectories(in folderURL: URL) -> [URL] {
        guard isDirectory(folderURL) else { return [] }

        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        // Match pattern: "X of Y" where X and Y are numbers
        let volumePattern = #/^(\d+)\s+of\s+(\d+)$/#

        var volumes: [(url: URL, index: Int, total: Int)] = []

        for url in contents {
            guard isDirectory(url) else { continue }

            let name = url.lastPathComponent
            if let match = name.firstMatch(of: volumePattern) {
                let index = Int(match.1) ?? 0
                let total = Int(match.2) ?? 0
                volumes.append((url: url, index: index, total: total))
            }
        }

        // Sort by index to ensure correct order
        volumes.sort { $0.index < $1.index }

        return volumes.map { $0.url }
    }

    /// Check if a folder is chaptered (has .CHAPTERED marker or DAISY files)
    static func isChaptered(_ folderURL: URL) -> Bool {
        guard isDirectory(folderURL) else { return false }

        // Check for .CHAPTERED marker
        let markerURL = folderURL.appendingPathComponent(markerFileName)
        if FileManager.default.fileExists(atPath: markerURL.path) {
            return true
        }

        // Check for DAISY markers
        return isDaisyBook(folderURL)
    }

    /// Convert a folder to chaptered by creating the .CHAPTERED marker file
    static func convertToChaptered(_ folderURL: URL) throws {
        guard isDirectory(folderURL) else {
            throw ChapteredError.notADirectory
        }

        let markerURL = folderURL.appendingPathComponent(markerFileName)
        try "".write(to: markerURL, atomically: true, encoding: .utf8)
    }

    /// Remove chaptered marker from a folder
    static func removeChapteredMarker(_ folderURL: URL) throws {
        let markerURL = folderURL.appendingPathComponent(markerFileName)
        if FileManager.default.fileExists(atPath: markerURL.path) {
            try FileManager.default.removeItem(at: markerURL)
        }
    }

    /// Get all audio files in a chaptered folder, sorted by DAISY navigation order if available, otherwise alphabetically
    static func getAudioFiles(in folderURL: URL) throws -> [URL] {
        guard isDirectory(folderURL) else {
            throw ChapteredError.notADirectory
        }

        let audioExtensions = ["mp3", "m4a", "m4b", "wav", "aac", "flac", "aiff", "caf", "alac"]

        // Check for multi-volume DAISY structure
        let volumes = getVolumeSubdirectories(in: folderURL)
        if !volumes.isEmpty {
            // Aggregate audio files from all volumes in order
            var allAudioFiles: [URL] = []

            for volumeURL in volumes {
                // Try to get DAISY-ordered files first
                if let orderedFiles = getDaisyOrderedAudioFiles(in: volumeURL) {
                    allAudioFiles.append(contentsOf: orderedFiles)
                } else {
                    // Fallback to alphabetical sorting
                    let contents = try FileManager.default.contentsOfDirectory(
                        at: volumeURL,
                        includingPropertiesForKeys: [.isRegularFileKey],
                        options: [.skipsHiddenFiles]
                    )

                    let audioFiles = contents.filter { url in
                        let ext = url.pathExtension.lowercased()
                        return audioExtensions.contains(ext)
                    }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

                    allAudioFiles.append(contentsOf: audioFiles)
                }
            }

            return allAudioFiles.map { $0.standardizedFileURL }
        }

        // Single-volume or non-volume structure
        // Try to get DAISY-ordered files first
        if let orderedFiles = getDaisyOrderedAudioFiles(in: folderURL) {
            return orderedFiles.map { $0.standardizedFileURL }
        }

        // Fallback to alphabetical sorting
        let contents = try FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )

        let audioFiles = contents.filter { url in
            let ext = url.pathExtension.lowercased()
            return audioExtensions.contains(ext)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        // Ensure all URLs are standardized to resolve symlinks consistently
        return audioFiles.map { $0.standardizedFileURL }
    }

    /// Calculate total duration of all audio files in a chaptered folder
    static func calculateTotalDuration(for folderURL: URL) async throws -> TimeInterval {
        let audioFiles = try getAudioFiles(in: folderURL)
        var totalDuration: TimeInterval = 0

        for fileURL in audioFiles {
            let asset = AVURLAsset(url: fileURL)
            let duration = try await asset.load(.duration)
            totalDuration += CMTimeGetSeconds(duration)
        }

        return totalDuration
    }

    /// Get the next audio file after the current one in a chaptered folder
    static func nextFile(after currentURL: URL, in folderURL: URL) -> URL? {
        guard let files = try? getAudioFiles(in: folderURL) else { return nil }
        guard let currentIndex = files.firstIndex(of: currentURL) else { return nil }
        let nextIndex = currentIndex + 1
        return nextIndex < files.count ? files[nextIndex] : nil
    }

    /// Get the previous audio file before the current one in a chaptered folder
    static func previousFile(before currentURL: URL, in folderURL: URL) -> URL? {
        guard let files = try? getAudioFiles(in: folderURL) else { return nil }
        guard let currentIndex = files.firstIndex(of: currentURL) else { return nil }
        let prevIndex = currentIndex - 1
        return prevIndex >= 0 ? files[prevIndex] : nil
    }

    /// Get audio files in the order specified by DAISY navigation files
    private static func getDaisyOrderedAudioFiles(in folderURL: URL) -> [URL]? {
        // Try each DAISY marker file
        for marker in daisyMarkers {
            let daisyURL = folderURL.appendingPathComponent(marker)
            guard FileManager.default.fileExists(atPath: daisyURL.path) else {
                continue
            }

            // Try parsing based on file type
            var orderedFiles: [URL]?
            if marker.hasSuffix(".xml") {
                orderedFiles = parseDaisyXMLForOrder(daisyURL, folderURL: folderURL)
            } else if marker.hasSuffix(".html") {
                orderedFiles = parseDaisyHTMLForOrder(daisyURL, folderURL: folderURL)
            }

            if let files = orderedFiles, !files.isEmpty {
                return files
            }
        }

        return nil
    }

    /// Parse DAISY XML file to get ordered list of audio files
    private static func parseDaisyXMLForOrder(_ xmlURL: URL, folderURL: URL) -> [URL]? {
        guard let content = readDaisyFile(xmlURL) else {
            return nil
        }

        var orderedFiles: [URL] = []

        // DAISY 3 format: <navPoint><navLabel><text>Title</text></navLabel><content src="file.mp3"/></navPoint>
        let navPointPattern = #/<navPoint[^>]*>(.*?)</navPoint>/#
        let srcPattern = #/src="([^"]+)"/#

        let navPointMatches = content.matches(of: navPointPattern)
        if !navPointMatches.isEmpty {
            for match in navPointMatches {
                let navPointContent = String(match.1)
                // Extract source file
                if let srcMatch = navPointContent.firstMatch(of: srcPattern) {
                    var src = String(srcMatch.1)
                    // Strip any anchor tags (#id)
                    if let hashIndex = src.firstIndex(of: "#") {
                        src = String(src[..<hashIndex])
                    }
                    if let audioURL = resolveAudioFile(from: src, in: folderURL) {
                        // Avoid duplicates
                        if !orderedFiles.contains(audioURL) {
                            orderedFiles.append(audioURL)
                        }
                    }
                }
            }
        }

        // DAISY 2 format: <h1 class="title"><a href="file.mp3">Title</a></h1>
        if orderedFiles.isEmpty {
            let h1Pattern = #/<h\d[^>]*>\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*</h\d>/#
            let h1Matches = content.matches(of: h1Pattern)
            for match in h1Matches {
                var src = String(match.1)
                // Strip any anchor tags (#id)
                if let hashIndex = src.firstIndex(of: "#") {
                    src = String(src[..<hashIndex])
                }
                if let audioURL = resolveAudioFile(from: src, in: folderURL) {
                    // Avoid duplicates
                    if !orderedFiles.contains(audioURL) {
                        orderedFiles.append(audioURL)
                    }
                }
            }
        }

        return orderedFiles.isEmpty ? nil : orderedFiles
    }

    /// Parse DAISY HTML file to get ordered list of audio files
    private static func parseDaisyHTMLForOrder(_ htmlURL: URL, folderURL: URL) -> [URL]? {
        guard let content = readDaisyFile(htmlURL) else {
            return nil
        }

        var orderedFiles: [URL] = []

        // DAISY 2 HTML format: <h1><a href="file.smil">Title</a></h1>
        let pattern = #/<h\d[^>]*>\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*</h\d>/#
        let matches = content.matches(of: pattern)

        for match in matches {
            var href = String(match.1)
            // Strip any anchor tags (#id)
            if let hashIndex = href.firstIndex(of: "#") {
                href = String(href[..<hashIndex])
            }
            if let audioURL = resolveAudioFile(from: href, in: folderURL) {
                // Avoid duplicates
                if !orderedFiles.contains(audioURL) {
                    orderedFiles.append(audioURL)
                }
            }
        }

        return orderedFiles.isEmpty ? nil : orderedFiles
    }

    /// Resolve a reference from DAISY file to an actual audio file
    private static func resolveAudioFile(from reference: String, in folderURL: URL) -> URL? {
        let audioExtensions = ["mp3", "m4a", "m4b", "wav", "aac", "flac", "aiff", "caf", "alac"]

        // DAISY files often reference .smil files, which contain the actual audio file references
        // If it's a .smil file, try to extract the audio file from it
        if reference.hasSuffix(".smil") {
            let smilURL = folderURL.appendingPathComponent(reference)
            if let audioFile = extractAudioFromSmil(smilURL, folderURL: folderURL) {
                return audioFile
            }
        }

        // Try the reference as-is if it's an audio file
        let directURL = folderURL.appendingPathComponent(reference).standardizedFileURL
        if FileManager.default.fileExists(atPath: directURL.path),
           audioExtensions.contains(directURL.pathExtension.lowercased()) {
            return directURL
        }

        // Try replacing the extension with common audio formats
        let baseName = (reference as NSString).deletingPathExtension
        for ext in audioExtensions {
            let audioURL = folderURL.appendingPathComponent("\(baseName).\(ext)").standardizedFileURL
            if FileManager.default.fileExists(atPath: audioURL.path) {
                return audioURL
            }
        }

        return nil
    }

    /// Extract audio file reference from a SMIL file
    private static func extractAudioFromSmil(_ smilURL: URL, folderURL: URL) -> URL? {
        guard let content = readDaisyFile(smilURL) else {
            return nil
        }

        // SMIL format: <audio src="file.mp3" ... /> or <audio clip-begin="..." src="file.mp3" ... />
        let audioSrcPattern = #/<audio[^>]*src="([^"]+)"[^>]*\/?>/#

        // Collect all unique audio files from the SMIL
        var audioFiles: Set<String> = []
        let matches = content.matches(of: audioSrcPattern)
        for match in matches {
            let src = String(match.1)
            audioFiles.insert(src)
        }

        // Return the first audio file that exists
        for src in audioFiles.sorted() {
            let audioURL = folderURL.appendingPathComponent(src).standardizedFileURL
            if FileManager.default.fileExists(atPath: audioURL.path) {
                return audioURL
            }
        }

        return nil
    }

    /// Extract the book title from DAISY navigation files
    static func extractDaisyBookTitle(from folderURL: URL) -> String? {
        // Check for multi-volume DAISY structure
        let volumes = getVolumeSubdirectories(in: folderURL)
        if !volumes.isEmpty, let firstVolume = volumes.first {
            // Get title from first volume
            for marker in daisyMarkers {
                let daisyURL = firstVolume.appendingPathComponent(marker)
                guard FileManager.default.fileExists(atPath: daisyURL.path) else {
                    continue
                }

                if let title = extractTitleFromDaisyFile(daisyURL) {
                    return title
                }
            }
        }

        // Single-volume structure - original behavior
        for marker in daisyMarkers {
            let daisyURL = folderURL.appendingPathComponent(marker)
            guard FileManager.default.fileExists(atPath: daisyURL.path) else {
                continue
            }

            if let title = extractTitleFromDaisyFile(daisyURL) {
                return title
            }
        }

        return nil
    }

    /// Read a DAISY file with appropriate encoding (tries UTF-8, then iso-8859-1)
    private static func readDaisyFile(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }

        // Try UTF-8 first (modern DAISY files)
        if let content = String(data: data, encoding: .utf8) {
            return content
        }

        // Fall back to iso-8859-1/Latin-1 (DAISY 2.02)
        if let content = String(data: data, encoding: .isoLatin1) {
            return content
        }

        return nil
    }

    /// Extract title from a DAISY navigation file
    private static func extractTitleFromDaisyFile(_ daisyURL: URL) -> String? {
        guard let content = readDaisyFile(daisyURL) else {
            return nil
        }

        // Try to extract title from <title> tag
        let titlePattern = #/<title>(.*?)<\/title>/#
        if let match = content.firstMatch(of: titlePattern) {
            let title = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                return title
            }
        }

        // Try DAISY 3 docTitle format: <docTitle><text>Title</text></docTitle>
        let docTitlePattern = #/<docTitle>.*?<text>(.*?)</text>.*?</docTitle>/#
        if let match = content.firstMatch(of: docTitlePattern) {
            let title = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                return title
            }
        }

        // Try meta tag: <meta name="dc:title" content="Title"/>
        let metaPattern = #/<meta\s+name="dc:title"\s+content="([^"]+)"/#
        if let match = content.firstMatch(of: metaPattern) {
            let title = String(match.1).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                return title
            }
        }

        return nil
    }

    /// Extract chapter titles from DAISY navigation files
    static func extractDaisyChapterTitles(from folderURL: URL) -> [String: String] {
        // Check for multi-volume DAISY structure
        let volumes = getVolumeSubdirectories(in: folderURL)
        if !volumes.isEmpty {
            var allTitles: [String: String] = [:]

            for volumeURL in volumes {
                // Try each DAISY marker file in the volume
                for marker in daisyMarkers {
                    let daisyURL = volumeURL.appendingPathComponent(marker)
                    guard FileManager.default.fileExists(atPath: daisyURL.path) else {
                        continue
                    }

                    // Try parsing based on file type
                    var volumeTitles: [String: String]?
                    if marker.hasSuffix(".xml") {
                        volumeTitles = parseDaisyXML(daisyURL, folderURL: volumeURL)
                    } else if marker.hasSuffix(".html") {
                        volumeTitles = parseDaisyHTML(daisyURL, folderURL: volumeURL)
                    }

                    // If we found titles for this volume, add them to the combined list
                    // The titles are already mapped to the correct full paths by the parsing functions
                    if let titles = volumeTitles {
                        allTitles.merge(titles) { _, new in new }
                        break // Found titles for this volume, move to next volume
                    }
                }
            }

            return allTitles
        }

        // Single-volume structure - original behavior
        for marker in daisyMarkers {
            let daisyURL = folderURL.appendingPathComponent(marker)
            guard FileManager.default.fileExists(atPath: daisyURL.path) else {
                continue
            }

            // Try parsing based on file type
            if marker.hasSuffix(".xml") {
                if let titles = parseDaisyXML(daisyURL, folderURL: folderURL) {
                    return titles
                }
            } else if marker.hasSuffix(".html") {
                if let titles = parseDaisyHTML(daisyURL, folderURL: folderURL) {
                    return titles
                }
            }
        }

        return [:]
    }

    private static func parseDaisyXML(_ xmlURL: URL, folderURL: URL) -> [String: String]? {
        guard let content = readDaisyFile(xmlURL) else {
            return nil
        }

        var mapping: [String: String] = [:]

        // DAISY 3 format: <navPoint><navLabel><text>Title</text></navLabel><content src="file.mp3"/></navPoint>
        let navPointPattern = #/<navPoint[^>]*>(.*?)</navPoint>/#
        let textPattern = #/<text>(.*?)</text>/#
        let srcPattern = #/src="([^"]+)"/#

        let navPointMatches = content.matches(of: navPointPattern)
        for match in navPointMatches {
            let navPointContent = String(match.1)

            // Extract title
            if let textMatch = navPointContent.firstMatch(of: textPattern) {
                let title = String(textMatch.1).trimmingCharacters(in: .whitespacesAndNewlines)

                // Extract source file
                if let srcMatch = navPointContent.firstMatch(of: srcPattern) {
                    var src = String(srcMatch.1)
                    // Strip any anchor tags (#id)
                    if let hashIndex = src.firstIndex(of: "#") {
                        src = String(src[..<hashIndex])
                    }
                    addMapping(&mapping, src: src, title: title, folderURL: folderURL)
                }
            }
        }

        // DAISY 2 format: <h1 class="title"><a href="file.mp3">Title</a></h1>
        if mapping.isEmpty {
            let h1Pattern = #/<h\d[^>]*>\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*</h\d>/#
            let h1Matches = content.matches(of: h1Pattern)
            for match in h1Matches {
                var src = String(match.1)
                let title = String(match.2).trimmingCharacters(in: .whitespacesAndNewlines)
                // Strip any anchor tags (#id)
                if let hashIndex = src.firstIndex(of: "#") {
                    src = String(src[..<hashIndex])
                }
                addMapping(&mapping, src: src, title: title, folderURL: folderURL)
            }
        }

        return mapping.isEmpty ? nil : mapping
    }

    private static func parseDaisyHTML(_ htmlURL: URL, folderURL: URL) -> [String: String]? {
        guard let content = readDaisyFile(htmlURL) else {
            return nil
        }

        var mapping: [String: String] = [:]

        // DAISY 2 HTML format: <h1><a href="file.mp3">Title</a></h1>
        let pattern = #/<h\d[^>]*>\s*<a\s+href="([^"]+)"[^>]*>(.*?)</a>\s*</h\d>/#
        let matches = content.matches(of: pattern)

        for match in matches {
            var src = String(match.1)
            let title = String(match.2)
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            // Strip any anchor tags (#id)
            if let hashIndex = src.firstIndex(of: "#") {
                src = String(src[..<hashIndex])
            }

            addMapping(&mapping, src: src, title: title, folderURL: folderURL)
        }

        return mapping.isEmpty ? nil : mapping
    }

    /// Helper to add file path -> title mapping with multiple path variations
    private static func addMapping(_ mapping: inout [String: String], src: String, title: String, folderURL: URL) {
        // Skip empty titles
        guard !title.isEmpty else { return }

        // If it's a SMIL file, extract the actual audio file from it
        if src.hasSuffix(".smil") {
            let smilURL = folderURL.appendingPathComponent(src)
            if let audioURL = extractAudioFromSmil(smilURL, folderURL: folderURL) {
                mapping[audioURL.path] = title
                return
            }
        }

        // Try the source as-is if it's an audio file
        let audioExtensions = ["mp3", "m4a", "m4b", "wav", "aac", "flac", "aiff", "caf", "alac"]
        let directURL = folderURL.appendingPathComponent(src).standardizedFileURL
        if audioExtensions.contains(directURL.pathExtension.lowercased()) {
            mapping[directURL.path] = title
            return
        }

        // Fallback: Strip the extension and try common audio formats
        let baseName = (src as NSString).deletingPathExtension
        for ext in audioExtensions {
            let audioFileName = "\(baseName).\(ext)"
            let audioURL = folderURL.appendingPathComponent(audioFileName).standardizedFileURL
            if FileManager.default.fileExists(atPath: audioURL.path) {
                mapping[audioURL.path] = title
                return
            }
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

enum ChapteredError: LocalizedError {
    case notADirectory
    case noAudioFiles

    var errorDescription: String? {
        switch self {
        case .notADirectory:
            return NSLocalizedString("La URL no es una carpeta", comment: "not a directory error")
        case .noAudioFiles:
            return NSLocalizedString("No se encontraron archivos de audio en la carpeta", comment: "no audio files error")
        }
    }
}