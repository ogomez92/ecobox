import Foundation

enum PlaybackURLCompat {
    /// Returns a URL suitable for AVAudioPlayer/AVAudioFile when the original may be unsupported
    /// due to its extension (e.g., .m4b). Attempts to create a hard-link with a supported extension
    /// under Caches to avoid duplicating data. Falls back to original URL on failure.
    static func playableURL(for url: URL) -> URL {
        let ext = url.pathExtension.lowercased()
        guard ext == "m4b" else { return url }
        do {
            let caches = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let dir = caches.appendingPathComponent("PlaybackAliases", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let baseName = url.deletingPathExtension().lastPathComponent
            let dest = dir.appendingPathComponent(baseName).appendingPathExtension("m4a")
            // Replace if exists
            if FileManager.default.fileExists(atPath: dest.path) {
                try? FileManager.default.removeItem(at: dest)
            }
            // Try hard link first (no extra disk usage)
            do {
                try FileManager.default.linkItem(at: url, to: dest)
                return dest
            } catch {
                // Fallback to copy as a last resort; if it fails, return original URL
                do {
                    try FileManager.default.copyItem(at: url, to: dest)
                    return dest
                } catch {
                    return url
                }
            }
        } catch {
            return url
        }
    }
}

