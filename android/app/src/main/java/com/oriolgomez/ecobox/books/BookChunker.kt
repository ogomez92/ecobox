package com.oriolgomez.ecobox.books

import android.icu.text.BreakIterator
import android.icu.util.ULocale

/**
 * Pure markdown → plain spoken-text chunking.
 *
 * A direct port of the web app's `src/lib/utils/bookChunks.ts` (and the iOS
 * `BookChunker`) so every platform produces the same canonical `book.chunks.json`.
 * Sentence segmentation uses ICU's sentence `BreakIterator` — the same engine
 * behind the web's `Intl.Segmenter`.
 */
object BookChunker {
    /** Source formats that can be converted into a readable (TTS) book. */
    val bookExtensions = listOf("epub", "docx", "txt", "pdf")

    fun isBookExtension(filename: String): Boolean =
        filename.substringAfterLast('.', "").lowercase() in bookExtensions

    // --- Stripping ---------------------------------------------------------

    private val htmlComment = Regex("<!--[\\s\\S]*?-->")
    private val htmlTag = Regex("</?[a-zA-Z][^>]*>")
    private val nbsp = Regex("&nbsp;", RegexOption.IGNORE_CASE)
    private val lt = Regex("&lt;", RegexOption.IGNORE_CASE)
    private val gt = Regex("&gt;", RegexOption.IGNORE_CASE)
    private val quot = Regex("&quot;", RegexOption.IGNORE_CASE)
    private val apos = Regex("&#0*39;|&apos;", RegexOption.IGNORE_CASE)
    private val amp = Regex("&amp;", RegexOption.IGNORE_CASE)

    /** Strip raw HTML tags/comments and decode the common entities pandoc may emit. */
    fun stripHtml(text: String): String {
        var s = text
        s = htmlComment.replace(s, " ")
        s = htmlTag.replace(s, " ")
        s = nbsp.replace(s, " ")
        s = lt.replace(s, "<")
        s = gt.replace(s, ">")
        s = quot.replace(s, "\"")
        s = apos.replace(s, "'")
        s = amp.replace(s, "&") // decode ampersand last
        return s
    }

    private val mdImage = Regex("!\\[([^\\]]*)\\]\\([^)]*\\)")
    private val mdLink = Regex("\\[([^\\]]*)\\]\\([^)]*\\)")
    private val mdRefLink = Regex("\\[([^\\]]*)\\]\\[[^\\]]*\\]")
    private val mdEmphasis = Regex("[`*]")
    private val mdEscape = Regex("\\\\([\\\\`*_{}\\[\\]()#+\\-.!>])")

    /** Strip inline markdown (links, images, emphasis, code, escapes) to plain text. */
    fun stripInline(text: String): String {
        var s = text
        s = mdImage.replace(s, "$1")    // image -> alt text
        s = mdLink.replace(s, "$1")     // inline link -> text
        s = mdRefLink.replace(s, "$1")  // reference link -> text
        s = mdEmphasis.replace(s, "")   // emphasis / inline-code markers
        s = mdEscape.replace(s, "$1")   // un-escape backslash escapes
        return s
    }

    private val headingPrefix = Regex("^\\s*#{1,6}\\s*")
    private val headingSuffix = Regex("\\s*#+\\s*$")
    private val quotePrefix = Regex("^\\s*>+\\s?")
    private val bulletPrefix = Regex("^\\s*[-*+]\\s+")
    private val orderedPrefix = Regex("^\\s*\\d+[.)]\\s+")
    private val ruleOnly = Regex("^[\\s>|:*_+=-]*$")
    private val whitespaceRun = Regex("\\s+")

    /** Strip one markdown block (paragraph, heading, list, quote, table row) to plain text. */
    fun stripBlockToPlain(block: String, isHeading: Boolean): String {
        val lines = block.split("\n")
            .map { line ->
                var l = line
                if (isHeading) {
                    l = headingPrefix.replace(l, "")
                    l = headingSuffix.replace(l, "")
                }
                l = quotePrefix.replace(l, "")
                l = bulletPrefix.replace(l, "")
                l = orderedPrefix.replace(l, "")
                l
            }
            // Drop rule/table-separator-only lines (e.g. "---", "|---|:--|").
            .filterNot { ruleOnly.containsMatchIn(it) }

        var text = lines.joinToString(" ").replace("|", " ")
        text = stripHtml(text)
        text = stripInline(text)
        return whitespaceRun.replace(text, " ").trim()
    }

    private val fenceBacktick = Regex("```[\\s\\S]*?```")
    private val fenceTilde = Regex("~~~[\\s\\S]*?~~~")
    private val blankRun = Regex("\\n{2,}")

    fun splitBlocks(markdown: String): List<String> {
        // Drop fenced code blocks entirely — we don't read code aloud.
        var noCode = markdown
        noCode = fenceBacktick.replace(noCode, "\n\n")
        noCode = fenceTilde.replace(noCode, "\n\n")
        noCode = blankRun.replace(noCode, "\n\n")
        return noCode.split("\n\n").map { it.trim() }.filter { it.isNotEmpty() }
    }

    private val headingLine = Regex("^#{1,6}\\s+")
    private val headingOnly = Regex("^#{1,6}$")

    /**
     * Split markdown into the canonical chunk list. Each non-heading block is
     * sentence-segmented; headings are kept whole. `para` increments per source block;
     * `i` is a global running index.
     */
    fun splitIntoChunks(markdown: String, locale: String): List<Chunk> {
        val chunks = ArrayList<Chunk>()
        var i = 0
        var para = 0
        for (block in splitBlocks(markdown)) {
            val isHeading = headingLine.containsMatchIn(block) || headingOnly.containsMatchIn(block)
            val plain = stripBlockToPlain(block, isHeading)
            if (plain.isEmpty()) continue

            if (isHeading) {
                chunks.add(Chunk(i, plain, para, ChunkType.HEADING))
                i++
            } else {
                for (sentence in segmentSentences(plain, locale)) {
                    val text = sentence.trim()
                    if (text.isNotEmpty()) {
                        chunks.add(Chunk(i, text, para, ChunkType.PARAGRAPH))
                        i++
                    }
                }
            }
            para++
        }
        return chunks
    }

    /** Locale-aware sentence segmentation (the `Intl.Segmenter` analogue). */
    private fun segmentSentences(text: String, locale: String): List<String> {
        val base = locale.split('-', '_').firstOrNull()?.lowercase().orEmpty()
        val iterator = BreakIterator.getSentenceInstance(
            if (base.isNotEmpty()) ULocale(base) else ULocale.ROOT
        )
        iterator.setText(text)
        val result = ArrayList<String>()
        var start = iterator.first()
        var end = iterator.next()
        while (end != BreakIterator.DONE) {
            result.add(text.substring(start, end))
            start = end
            end = iterator.next()
        }
        return if (result.isEmpty()) listOf(text) else result
    }
}
