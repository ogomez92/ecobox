import Foundation
import NaturalLanguage

/// Pure markdown → plain spoken-text chunking.
///
/// A direct port of the web app's `src/lib/utils/bookChunks.ts` so the iOS
/// converter and the SvelteKit server produce the *same* canonical
/// `book.chunks.json`. The only platform difference: sentence segmentation uses
/// `NLTokenizer(unit: .sentence)` here in place of the web's `Intl.Segmenter`.
nonisolated enum BookChunker {
    /// Source formats that can be converted into a readable (TTS) book.
    static let bookExtensions = ["epub", "docx", "txt", "pdf"]

    static func isBookExtension(_ filename: String) -> Bool {
        bookExtensions.contains((filename as NSString).pathExtension.lowercased())
    }

    // MARK: - Stripping

    /// Strip raw HTML tags/comments and decode the common entities pandoc may emit.
    /// EPUBs routinely carry inline HTML that would otherwise be read aloud verbatim.
    static func stripHtml(_ text: String) -> String {
        var s = text
        s = s.replacingRegex("<!--[\\s\\S]*?-->", with: " ")        // HTML comments
        s = s.replacingRegex("</?[a-zA-Z][^>]*>", with: " ")        // open / close / self-closing tags
        s = s.replacingRegex("&nbsp;", with: " ", caseInsensitive: true)
        s = s.replacingRegex("&lt;", with: "<", caseInsensitive: true)
        s = s.replacingRegex("&gt;", with: ">", caseInsensitive: true)
        s = s.replacingRegex("&quot;", with: "\"", caseInsensitive: true)
        s = s.replacingRegex("&#0*39;|&apos;", with: "'", caseInsensitive: true)
        s = s.replacingRegex("&amp;", with: "&", caseInsensitive: true) // decode ampersand last
        return s
    }

    /// Strip inline markdown (links, images, emphasis, code, escapes) to plain text.
    static func stripInline(_ text: String) -> String {
        var s = text
        s = s.replacingRegex("!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1") // image -> alt text
        s = s.replacingRegex("\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1")  // inline link -> text
        s = s.replacingRegex("\\[([^\\]]*)\\]\\[[^\\]]*\\]", with: "$1") // reference link -> text
        s = s.replacingRegex("[`*]", with: "")                           // emphasis / inline-code markers
        s = s.replacingRegex("\\\\([\\\\`*_{}\\[\\]()#+\\-.!>])", with: "$1") // un-escape backslash escapes
        return s
    }

    /// Strip one markdown block (paragraph, heading, list, quote, table row) to plain text.
    static func stripBlockToPlain(_ block: String, isHeading: Bool) -> String {
        let lines = block
            .components(separatedBy: "\n")
            .map { line -> String in
                var l = line
                if isHeading {
                    l = l.replacingRegex("^\\s*#{1,6}\\s*", with: "")
                    l = l.replacingRegex("\\s*#+\\s*$", with: "")
                }
                l = l.replacingRegex("^\\s*>+\\s?", with: "")    // blockquote
                l = l.replacingRegex("^\\s*[-*+]\\s+", with: "") // bullet list
                l = l.replacingRegex("^\\s*\\d+[.)]\\s+", with: "") // ordered list
                return l
            }
            // Drop rule/table-separator-only lines (e.g. "---", "|---|:--|").
            .filter { !$0.matchesRegex("^[\\s>|:*_+=-]*$") }

        var text = lines.joined(separator: " ").replacingOccurrences(of: "|", with: " ")
        text = stripHtml(text)
        text = stripInline(text)
        return text.replacingRegex("\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func splitBlocks(_ markdown: String) -> [String] {
        // Drop fenced code blocks entirely — we don't read code aloud.
        var noCode = markdown
        noCode = noCode.replacingRegex("```[\\s\\S]*?```", with: "\n\n")
        noCode = noCode.replacingRegex("~~~[\\s\\S]*?~~~", with: "\n\n")
        noCode = noCode.replacingRegex("\\n{2,}", with: "\n\n")
        return noCode
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Whole-document plain text (used by tests / debugging).
    static func stripMarkdownToPlain(_ markdown: String) -> String {
        splitBlocks(markdown)
            .map { stripBlockToPlain($0, isHeading: $0.matchesRegex("^#{1,6}\\s+")) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    // MARK: - Chunking

    /// Split markdown into the canonical chunk list. Each non-heading block is
    /// sentence-segmented; headings are kept whole (chapter titles read as one chunk).
    /// `para` increments per source block; `i` is a global running index.
    static func splitIntoChunks(_ markdown: String, locale: String) -> [Chunk] {
        var chunks: [Chunk] = []
        var i = 0
        var para = 0

        for block in splitBlocks(markdown) {
            let isHeading = block.matchesRegex("^#{1,6}\\s+") || block.matchesRegex("^#{1,6}$")
            let plain = stripBlockToPlain(block, isHeading: isHeading)
            if plain.isEmpty { continue }

            if isHeading {
                chunks.append(Chunk(i: i, text: plain, para: para, type: .heading))
                i += 1
            } else {
                for sentence in segmentSentences(plain, locale: locale) {
                    let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        chunks.append(Chunk(i: i, text: text, para: para, type: .paragraph))
                        i += 1
                    }
                }
            }
            para += 1
        }

        return chunks
    }

    /// Locale-aware sentence segmentation (the `Intl.Segmenter` analogue).
    private static func segmentSentences(_ text: String, locale: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        // Hint the language from the book locale (e.g. "es-ES" -> "es"). NLTokenizer
        // treats this as a hint and falls back gracefully on an unknown language.
        let base = locale.split(separator: "-").first.map(String.init) ?? locale
        if !base.isEmpty {
            tokenizer.setLanguage(NLLanguage(base.lowercased()))
        }
        tokenizer.string = text
        var result: [String] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            result.append(String(text[range]))
            return true
        }
        return result.isEmpty ? [text] : result
    }
}

// MARK: - Regex helpers (ICU, matching JS semantics closely enough for this pipeline)

private extension String {
    nonisolated func replacingRegex(_ pattern: String, with template: String, caseInsensitive: Bool = false) -> String {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return self }
        let range = NSRange(startIndex..<endIndex, in: self)
        return re.stringByReplacingMatches(in: self, options: [], range: range, withTemplate: template)
    }

    nonisolated func matchesRegex(_ pattern: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(startIndex..<endIndex, in: self)
        return re.firstMatch(in: self, options: [], range: range) != nil
    }
}
