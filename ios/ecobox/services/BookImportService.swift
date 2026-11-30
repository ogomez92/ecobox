import Foundation
import ZIPFoundation
import PDFKit
import Vision
import NaturalLanguage
import UIKit

/// On-device book conversion: source file (`.epub` / `.docx` / `.txt` / `.pdf`) → markdown →
/// canonical chunk list → a `.BOOK` folder (`book.md` + `book.chunks.json` + `.BOOK`).
///
/// PDFs use PDFKit's text layer when present and fall back to Vision OCR only for pages
/// with no extractable text (scanned pages).
///
/// The iOS counterpart of the server's `src/server/services/bookConvert.ts`. There is
/// no pandoc on iOS, so extraction is hand-rolled with ZIPFoundation (unzip) + regex
/// (XHTML/DOCX → markdown), then the *shared* `BookChunker` produces the same chunk
/// shape the server writes — so books round-trip between phone and server.
///
/// Once a book folder is written the original upload is **always deleted** (the user has
/// the source elsewhere); only an outright extraction failure leaves it untouched. The
/// verify gate (md words ≥ 90% of an independently-measured source count) no longer gates
/// deletion — it only records confidence in the marker's `verified` flag.
actor BookImportService {
    /// Minimum ratio of markdown words to source words for a conversion to be trusted.
    static let verifyMinRatio = 0.9

    struct ConvertResult: Sendable {
        enum Status: String, Sendable { case verified, unverified, failed }
        let status: Status
        let folderURL: URL?
        let mdWords: Int
        let sourceWords: Int
        let totalChunks: Int
        let reason: String?
    }

    /// Convert a raw book file into a sibling book folder. Never throws — failures are
    /// reported as `.failed` with the original left untouched.
    /// `languageOverride` (a 2-letter code) wins over any detected/metadata language: it
    /// sets the chunk locale (segmentation + TTS voice) and, for PDFs, the OCR recognition
    /// language. Nil means "detect automatically" (the prior behavior).
    func convert(fileAt url: URL, nowISO8601: String, languageOverride: String? = nil) async -> ConvertResult {
        let ext = url.pathExtension.lowercased()
        let title = url.deletingPathExtension().lastPathComponent

        // 1. Source -> markdown (+ locale). Fails safe: ok=false leaves the original alone.
        let raw: RawConversion
        switch ext {
        case "txt": raw = convertTxt(url)
        case "epub": raw = convertEpub(url)
        case "docx": raw = convertDocx(url)
        case "pdf": raw = convertPdf(url, languageOverride: languageOverride)
        default:
            return ConvertResult(status: .failed, folderURL: nil, mdWords: 0, sourceWords: 0,
                                 totalChunks: 0, reason: "Unsupported format .\(ext)")
        }

        guard raw.ok else {
            return ConvertResult(status: .failed, folderURL: nil, mdWords: 0, sourceWords: 0,
                                 totalChunks: 0, reason: NSLocalizedString("No se pudo convertir el libro", comment: "book conversion failed"))
        }

        // User's chosen language wins over whatever the converter detected.
        let locale = languageOverride ?? raw.locale
        let chunks = BookChunker.splitIntoChunks(raw.markdown, locale: locale)
        let mdWords = chunks.reduce(0) { $0 + Self.countWords($1.text) }
        let sourceWords = self.sourceWordCount(url, ext: ext)
        // OCR'd content has no independent text-layer ground truth (`canVerify == false`),
        // so it can't be marked `verified` — but it's still deleted like any other source.
        let passed = raw.canVerify && Self.verifyPass(mdWords: mdWords, sourceWords: sourceWords, ok: raw.ok)

        // 2. Build the book folder: same directory, name = source basename without extension.
        let folderURL = url.deletingPathExtension()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
            try raw.markdown.write(to: folderURL.appendingPathComponent(BookFolder.markdownFileName), atomically: true, encoding: .utf8)

            let content = BookContent(title: title, locale: locale, chunks: chunks)
            let chunksData = try JSONEncoder().encode(content)
            try chunksData.write(to: folderURL.appendingPathComponent(BookFolder.chunksFileName))

            let marker = BookMarker(verified: passed, sourceWords: sourceWords, mdWords: mdWords,
                                    totalChunks: chunks.count, locale: locale, convertedAt: nowISO8601)
            let markerData = try JSONEncoder().encode(marker)
            try markerData.write(to: folderURL.appendingPathComponent(BookFolder.markerFileName))
        } catch {
            return ConvertResult(status: .failed, folderURL: nil, mdWords: mdWords, sourceWords: sourceWords,
                                 totalChunks: chunks.count, reason: error.localizedDescription)
        }

        // 3. The book folder is now the source of truth. The original upload is
        //    disposable — the user has it elsewhere — so always remove it once the folder
        //    is written, verified or not. (A `.failed` extraction returns earlier, before
        //    any folder exists, leaving the original untouched.)
        try? fm.removeItem(at: url)

        return ConvertResult(
            status: passed ? .verified : .unverified,
            folderURL: folderURL,
            mdWords: mdWords,
            sourceWords: sourceWords,
            totalChunks: chunks.count,
            reason: passed ? nil : NSLocalizedString("Conversión incompleta", comment: "weak conversion")
        )
    }

    // MARK: - Source -> markdown converters

    private struct RawConversion {
        let markdown: String
        let locale: String
        let ok: Bool
        /// Whether the conversion can be checked against an independent word-count ground
        /// truth. False for OCR output (the OCR *is* the extraction), so it never counts as
        /// `verified` in the marker — though the original is deleted regardless.
        var canVerify: Bool = true
    }

    private func convertTxt(_ url: URL) -> RawConversion {
        guard let text = Self.readText(at: url) else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }
        return RawConversion(markdown: text, locale: "en", ok: true)
    }

    private func convertEpub(_ url: URL) -> RawConversion {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }
        // container.xml -> OPF rootfile path.
        guard let containerData = Self.entryData("META-INF/container.xml", in: archive),
              let containerXML = Self.decodeString(containerData),
              let opfPath = Self.firstCapture("full-path=\"([^\"]+)\"", in: containerXML)?.removingPercentEncoding,
              let opfData = Self.entryData(opfPath, in: archive),
              let opfXML = Self.decodeString(opfData)
        else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }

        let locale = Self.firstCapture("<dc:language[^>]*>\\s*([^<\\s]+)", in: opfXML)?.trimmingCharacters(in: .whitespaces) ?? "en"
        let opfDir = (opfPath as NSString).deletingLastPathComponent

        // manifest: id -> (href, mediaType)
        var manifest: [String: (href: String, type: String)] = [:]
        for m in Self.allMatches("<item\\b[^>]*>", in: opfXML) {
            guard let id = Self.firstCapture("id=\"([^\"]+)\"", in: m),
                  let href = Self.firstCapture("href=\"([^\"]+)\"", in: m) else { continue }
            let type = Self.firstCapture("media-type=\"([^\"]+)\"", in: m) ?? ""
            manifest[id] = (href, type)
        }
        // spine: itemref idref order
        var markdownParts: [String] = []
        for ref in Self.allMatches("<itemref\\b[^>]*>", in: opfXML) {
            guard let idref = Self.firstCapture("idref=\"([^\"]+)\"", in: ref),
                  let item = manifest[idref] else { continue }
            // Only read (x)html content documents.
            let isContent = item.type.contains("html") || item.href.lowercased().hasSuffix("html")
            guard isContent else { continue }
            let entryPath = Self.resolveZipPath(base: opfDir, href: item.href)
            guard let docData = Self.entryData(entryPath, in: archive),
                  let docXML = Self.decodeString(docData) else { continue }
            markdownParts.append(Self.xhtmlToMarkdown(docXML))
        }

        let markdown = markdownParts.joined(separator: "\n\n")
        return RawConversion(markdown: markdown, locale: locale, ok: !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func convertDocx(_ url: URL) -> RawConversion {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil),
              let data = Self.entryData("word/document.xml", in: archive),
              let xml = Self.decodeString(data)
        else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }
        let markdown = Self.docxToMarkdown(xml)
        return RawConversion(markdown: markdown, locale: "en", ok: !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    /// PDF → markdown. Prefers the embedded text layer (`PDFPage.string`) and only falls
    /// back to Vision OCR for pages that carry no extractable text (scanned/image pages),
    /// so a digital PDF never pays the OCR cost. Locale is detected from the resulting
    /// text. If any page required OCR the conversion is marked unverifiable, so the
    /// source PDF is retained rather than deleted.
    private func convertPdf(_ url: URL, languageOverride: String?) -> RawConversion {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }
        var parts: [String] = []
        var ocrUsed = false
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            let layer = page.string ?? ""
            if Self.countWords(layer) > 0 {
                parts.append(layer)                                   // real text layer
            } else if let ocr = Self.ocrText(from: page, language: languageOverride), Self.countWords(ocr) > 0 {
                parts.append(ocr)                                     // scanned page → OCR
                ocrUsed = true
            }
        }
        let markdown = parts.joined(separator: "\n\n")
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return RawConversion(markdown: "", locale: "en", ok: false)
        }
        let locale = languageOverride ?? Self.detectLocale(markdown) ?? "en"
        return RawConversion(markdown: markdown, locale: locale, ok: true, canVerify: !ocrUsed)
    }

    /// Rasterize a PDF page and recognize its text with Vision. Returns nil on render or
    /// recognition failure. `language` (a 2-letter code) pins OCR to that language when
    /// Vision supports it; otherwise Vision auto-detects the script/language per page.
    private static func ocrText(from page: PDFPage, language: String?) -> String? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale: CGFloat = 2.0                                      // ~144 dpi: enough for OCR
        let pixelSize = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: pixelSize, format: format).image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            cg.fill(CGRect(origin: .zero, size: pixelSize))
            cg.translateBy(x: 0, y: pixelSize.height)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
            page.draw(with: .mediaBox, to: cg)
        }
        guard let cgImage = image.cgImage else { return nil }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if let language, let match = Self.visionLanguage(matching: language, for: request) {
            request.recognitionLanguages = [match]                   // user-chosen language
        } else {
            request.automaticallyDetectsLanguage = true              // honor the page's own script
        }
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil else { return nil }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Resolve a 2-letter code to a Vision-supported recognition language (e.g. `es` →
    /// `es-ES`), or nil if Vision can't recognize that language — in which case the caller
    /// falls back to automatic detection rather than forcing an unsupported language.
    private static func visionLanguage(matching code: String, for request: VNRecognizeTextRequest) -> String? {
        guard let supported = try? request.supportedRecognitionLanguages() else { return nil }
        let lower = code.lowercased()
        if let exact = supported.first(where: { $0.lowercased() == lower }) { return exact }
        return supported.first { $0.lowercased().hasPrefix(lower + "-") }
    }

    /// Detect the dominant language of extracted text, returned as a 2-letter code for the
    /// chunk `locale` (drives sentence segmentation + TTS voice). Nil if undetectable.
    private static func detectLocale(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(text.prefix(2000)))
        guard let lang = recognizer.dominantLanguage else { return nil }
        return String(lang.rawValue.prefix(2))
    }

    // MARK: - Independent source word count (the verify gate's ground truth)

    private func sourceWordCount(_ url: URL, ext: String) -> Int {
        switch ext {
        case "txt":
            return Self.countWords(Self.readText(at: url) ?? "")
        case "docx":
            guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil),
                  let data = Self.entryData("word/document.xml", in: archive),
                  let xml = Self.decodeString(data) else { return 0 }
            // Sum text across all <w:t> runs.
            let text = Self.allCaptures("<w:t[^>]*>([\\s\\S]*?)</w:t>", in: xml).joined(separator: " ")
            return Self.countWords(Self.stripHtmlForCount(text))
        case "epub":
            guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else { return 0 }
            var total = 0
            for entry in archive {
                let path = entry.path
                let lower = path.lowercased()
                guard lower.range(of: "\\.(x?html?|xml)$", options: .regularExpression) != nil else { continue }
                if lower.hasSuffix("container.xml") || lower.hasSuffix(".opf") { continue }
                guard let data = Self.entryData(path, in: archive), let xml = Self.decodeString(data) else { continue }
                total += Self.countWords(Self.stripHtmlForCount(xml))
            }
            return total
        case "pdf":
            // Ground truth is the embedded text layer only. For a scanned (OCR'd) PDF this
            // is ~0, but those convert with canVerify=false so the gate never trusts them.
            guard let doc = PDFDocument(url: url) else { return 0 }
            var total = 0
            for i in 0..<doc.pageCount { total += Self.countWords(doc.page(at: i)?.string ?? "") }
            return total
        default:
            return 0
        }
    }

    // MARK: - XHTML / DOCX -> markdown (regex; inline tags left for BookChunker to strip)

    /// Convert an XHTML content document to pandoc-style GFM-ish markdown: headings as
    /// `#…`, block boundaries as blank lines, inline HTML left in place (the chunker's
    /// `stripHtml`/`stripInline` removes it, exactly as the server relies on).
    static func xhtmlToMarkdown(_ html: String) -> String {
        var s = html
        // Keep only the body if present.
        if let body = firstCapture("<body[^>]*>([\\s\\S]*?)</body>", in: s) { s = body }
        s = s.replacingRegex("<!--[\\s\\S]*?-->", with: " ")
        s = s.replacingRegex("<script[^>]*>[\\s\\S]*?</script>", with: " ", caseInsensitive: true)
        s = s.replacingRegex("<style[^>]*>[\\s\\S]*?</style>", with: " ", caseInsensitive: true)
        // Headings -> "#…" at line start.
        for level in 1...6 {
            let hashes = String(repeating: "#", count: level)
            s = s.replacingRegex("<h\(level)\\b[^>]*>", with: "\n\n\(hashes) ", caseInsensitive: true)
            s = s.replacingRegex("</h\(level)>", with: "\n\n", caseInsensitive: true)
        }
        // Block boundaries -> blank line.
        s = s.replacingRegex("<br\\s*/?>", with: "\n", caseInsensitive: true)
        for tag in ["p", "div", "li", "blockquote", "tr", "section", "article", "td", "h7"] {
            s = s.replacingRegex("</\(tag)>", with: "\n\n", caseInsensitive: true)
        }
        s = decodeEntities(s)
        return s
    }

    /// Convert DOCX `word/document.xml` to markdown: one block per `<w:p>`, heading level
    /// from a `<w:pStyle w:val="Heading{n}">` in the paragraph properties.
    static func docxToMarkdown(_ xml: String) -> String {
        var blocks: [String] = []
        for para in allCaptures("<w:p\\b[^>]*>([\\s\\S]*?)</w:p>", in: xml) {
            let text = allCaptures("<w:t[^>]*>([\\s\\S]*?)</w:t>", in: para)
                .joined()
            let plain = decodeEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !plain.isEmpty else { continue }
            if let style = firstCapture("<w:pStyle\\b[^>]*w:val=\"([^\"]+)\"", in: para),
               let level = headingLevel(fromStyle: style) {
                blocks.append("\(String(repeating: "#", count: level)) \(plain)")
            } else {
                blocks.append(plain)
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    private static func headingLevel(fromStyle style: String) -> Int? {
        // Matches "Heading1", "Heading 1", "Ttulo1", etc. — grab a trailing 1-6.
        guard style.range(of: "(?i)heading|t[íi]tulo|title", options: .regularExpression) != nil else { return nil }
        if let n = firstCapture("(\\d)", in: style), let level = Int(n), (1...6).contains(level) { return level }
        return 1
    }

    // MARK: - Verify gate (port of bookVerify.ts)

    /// Count word-like tokens (Unicode letters/numbers), language-agnostic.
    static func countWords(_ text: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: "[\\p{L}\\p{N}]+") else { return 0 }
        return re.numberOfMatches(in: text, range: NSRange(text.startIndex..<text.endIndex, in: text))
    }

    /// The deletion gate: only true when the conversion is trustworthy.
    static func verifyPass(mdWords: Int, sourceWords: Int, ok: Bool) -> Bool {
        guard ok, mdWords > 0, sourceWords > 0 else { return false }
        return Double(mdWords) >= verifyMinRatio * Double(sourceWords)
    }

    /// Strip HTML/XHTML tags to plain text for counting only (not for display).
    private static func stripHtmlForCount(_ html: String) -> String {
        var s = html
        s = s.replacingRegex("<script[^>]*>[\\s\\S]*?</script>", with: " ", caseInsensitive: true)
        s = s.replacingRegex("<style[^>]*>[\\s\\S]*?</style>", with: " ", caseInsensitive: true)
        s = s.replacingRegex("<[^>]+>", with: " ")
        s = s.replacingRegex("&[a-zA-Z]+;", with: " ")
        return s
    }

    // MARK: - Zip + text helpers

    private static func entryData(_ path: String, in archive: Archive) -> Data? {
        guard let entry = archive[path] else { return nil }
        var data = Data()
        guard (try? archive.extract(entry, consumer: { data.append($0) })) != nil else { return nil }
        return data
    }

    private static func decodeString(_ data: Data) -> String? {
        String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
    }

    private static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return decodeString(data)
    }

    /// Resolve a spine href (relative to the OPF directory) into a zip entry path,
    /// collapsing any `..`/`.` segments. Returns a percent-decoded path.
    private static func resolveZipPath(base: String, href: String) -> String {
        let decoded = href.removingPercentEncoding ?? href
        let combined = base.isEmpty ? decoded : base + "/" + decoded
        // Use URL standardization off a fake root to collapse ./ and ../
        let path = URL(fileURLWithPath: "/" + combined).standardizedFileURL.path
        return String(path.drop(while: { $0 == "/" }))
    }

    /// Decode numeric HTML entities and a modest set of common named ones (what the
    /// server gets for free from pandoc). Word counts are unaffected either way.
    static func decodeEntities(_ text: String) -> String {
        var s = text
        // Numeric: &#1234; and &#x1F600;
        s = replaceMatches("&#x([0-9a-fA-F]+);", in: s) { hex in
            UInt32(hex, radix: 16).flatMap(UnicodeScalar.init).map(String.init)
        }
        s = replaceMatches("&#([0-9]+);", in: s) { dec in
            UInt32(dec).flatMap(UnicodeScalar.init).map(String.init)
        }
        let named: [String: String] = [
            "&nbsp;": "\u{00A0}", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&apos;": "'", "&mdash;": "—", "&ndash;": "–", "&hellip;": "…",
            "&lsquo;": "\u{2018}", "&rsquo;": "\u{2019}", "&ldquo;": "\u{201C}", "&rdquo;": "\u{201D}",
            "&laquo;": "«", "&raquo;": "»", "&copy;": "©", "&deg;": "°", "&euro;": "€"
        ]
        for (k, v) in named { s = s.replacingOccurrences(of: k, with: v) }
        return s
    }

    // MARK: - Regex utilities

    static func firstCapture(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let r = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let m = re.firstMatch(in: text, range: r), m.numberOfRanges > 1,
              let range = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    static func allCaptures(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let r = NSRange(text.startIndex..<text.endIndex, in: text)
        return re.matches(in: text, range: r).compactMap { m in
            guard m.numberOfRanges > 1, let range = Range(m.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let r = NSRange(text.startIndex..<text.endIndex, in: text)
        return re.matches(in: text, range: r).compactMap { m in
            Range(m.range, in: text).map { String(text[$0]) }
        }
    }

    private static func replaceMatches(_ pattern: String, in text: String, transform: (String) -> String?) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var result = text
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed()
        for m in matches {
            guard m.numberOfRanges > 1 else { continue }
            let captured = ns.substring(with: m.range(at: 1))
            if let replacement = transform(captured), let full = Range(m.range, in: result) {
                result.replaceSubrange(full, with: replacement)
            }
        }
        return result
    }
}

private extension String {
    nonisolated func replacingRegex(_ pattern: String, with template: String, caseInsensitive: Bool = false) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        let range = NSRange(startIndex..<endIndex, in: self)
        return re.stringByReplacingMatches(in: self, options: [], range: range, withTemplate: template)
    }
}
