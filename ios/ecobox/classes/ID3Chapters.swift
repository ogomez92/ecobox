import Foundation

// Minimal ID3v2 CHAP extractor (v2.4 primary, limited v2.3 support)
enum ID3Chapters {
    struct Chapter { let start: TimeInterval; let title: String? }

    nonisolated static func extract(from url: URL) -> [Chapter] {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? fh.close() }
        guard let header = try? fh.read(upToCount: 10), header.count == 10 else { return [] }
        guard header[0] == 0x49 /*I*/, header[1] == 0x44 /*D*/, header[2] == 0x33 /*3*/ else { return [] }
        let ver = Int(header[3]) // 3 or 4
        let flags = header[5]
        let tagSize = decodeSyncSafe(Array(header[6...9]))
        var offset = 10
        // Skip extended header if present
        if (flags & 0x40) != 0 { // extended header present
            if let extSizeData = try? fh.read(upToCount: 4), extSizeData.count == 4 {
                let extSize = ver == 4 ? decodeSyncSafe(Array(extSizeData)) : decodeBE32(Array(extSizeData))
                let toSkip = max(0, Int(extSize) - 4)
                if toSkip > 0 { _ = try? fh.read(upToCount: toSkip) }
                offset += 4 + toSkip
            }
        }
        var chapters: [Chapter] = []
        let frameHeaderLen = 10
        while offset < 10 + Int(tagSize) {
            guard let fhdr = try? fh.read(upToCount: frameHeaderLen), fhdr.count == frameHeaderLen else { break }
            offset += frameHeaderLen
            let id = String(bytes: fhdr[0..<4], encoding: .ascii) ?? ""
            let size = ver == 4 ? Int(decodeSyncSafe(Array(fhdr[4..<8]))) : Int(decodeBE32(Array(fhdr[4..<8])))
            // Flags in fhdr[8..<10] ignored
            if id.isEmpty || size <= 0 { break }
            guard let content = try? fh.read(upToCount: size), content.count == size else { break }
            offset += size
            if id == "CHAP" { // ID3v2.4 Chapter frame
                if let chap = parseCHAP(contentData: content) {
                    chapters.append(chap)
                }
            }
            if offset >= 10 + Int(tagSize) { break }
        }
        return chapters.sorted { $0.start < $1.start }
    }

    nonisolated private static func parseCHAP(contentData: Data) -> Chapter? {
        var i = 0
        // Element ID: null-terminated string
        while i < contentData.count && contentData[i] != 0 { i += 1 }
        // Skip null
        if i < contentData.count { i += 1 }
        guard i + 16 <= contentData.count else { return nil }
        let startMs = decodeBE32(Array(contentData[i..<(i+4)]))
        _ = decodeBE32(Array(contentData[(i+4)..<(i+8)]))
        _ = decodeBE32(Array(contentData[(i+8)..<(i+12)]))
        _ = decodeBE32(Array(contentData[(i+12)..<(i+16)]))
        i += 16
        var title: String? = nil
        // Parse subframes inside CHAP: look for 'TIT2' (title)
        while i + 10 <= contentData.count {
            let idData = contentData[i..<(i+4)]
            guard let subId = String(bytes: idData, encoding: .ascii) else { break }
            let subSize = Int(decodeSyncSafe(Array(contentData[(i+4)..<(i+8)])))
            // let _subFlags = contentData[(i+8)..<(i+10)]
            i += 10
            guard subSize >= 0, i + subSize <= contentData.count else { break }
            let payload = contentData[i..<(i+subSize)]
            i += subSize
            if subId == "TIT2" {
                if payload.count >= 1 {
                    let enc = payload.first!
                    let textData = payload.dropFirst()
                    if enc == 0 {
                        title = String(data: textData, encoding: .isoLatin1)
                    } else {
                        title = String(data: Data(textData), encoding: .utf16)
                    }
                }
            }
        }
        let seconds = TimeInterval(startMs) / 1000.0
        return Chapter(start: seconds, title: title)
    }

    // Helpers
    nonisolated private static func decodeSyncSafe(_ bytes: [UInt8]) -> UInt32 {
        guard bytes.count >= 4 else { return 0 }
        return (UInt32(bytes[0] & 0x7F) << 21) | (UInt32(bytes[1] & 0x7F) << 14) | (UInt32(bytes[2] & 0x7F) << 7) | UInt32(bytes[3] & 0x7F)
    }
    nonisolated private static func decodeBE32(_ bytes: [UInt8]) -> UInt32 {
        guard bytes.count >= 4 else { return 0 }
        return (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }
}
