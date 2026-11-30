package com.oriolgomez.ecobox.books

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import com.google.android.gms.tasks.Tasks
import com.google.gson.GsonBuilder
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import com.tom_roush.pdfbox.android.PDFBoxResourceLoader
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.text.PDFTextStripper
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.net.URLDecoder
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.util.zip.ZipFile
import kotlin.math.min

/**
 * On-device book conversion: source file (`.epub` / `.docx` / `.txt` / `.pdf`) →
 * markdown → canonical chunk list → a `.BOOK` folder (`book.md` + `book.chunks.json`
 * + `.BOOK`). The Android counterpart of iOS `BookImportService` and the server's
 * `bookConvert.ts`, so books round-trip between phone, iPhone and server.
 *
 * PDFs use the embedded text layer (PDFBox) when present and fall back to on-device
 * OCR (ML Kit) only for pages with no extractable text (scanned pages).
 *
 * Once a book folder is written the original is **always deleted**; only an outright
 * extraction failure leaves it untouched. The verify gate (md words ≥ 90% of an
 * independently-measured source count) only records confidence in the marker's
 * `verified` flag.
 */
class BookImportService(private val context: Context) {

    data class ConvertResult(
        val status: Status,
        val folder: File?,
        val mdWords: Int,
        val sourceWords: Int,
        val totalChunks: Int,
        val reason: String?
    ) {
        enum class Status { VERIFIED, UNVERIFIED, FAILED }
    }

    private class RawConversion(
        val markdown: String,
        val locale: String,
        val ok: Boolean,
        /** False for OCR output (the OCR *is* the extraction), so it is never `verified`. */
        val canVerify: Boolean = true
    )

    private val gson = GsonBuilder().disableHtmlEscaping().create()

    /**
     * Convert a raw book file into a sibling book folder. Never throws — failures are
     * reported as FAILED with the original left untouched. [languageOverride] (a
     * 2-letter code) wins over any detected/metadata language; null = detect.
     */
    suspend fun convert(file: File, nowIso8601: String, languageOverride: String? = null): ConvertResult =
        withContext(Dispatchers.IO) {
            try {
                convertInternal(file, nowIso8601, languageOverride)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                ConvertResult(ConvertResult.Status.FAILED, null, 0, 0, 0, e.message)
            }
        }

    private fun convertInternal(file: File, nowIso8601: String, languageOverride: String?): ConvertResult {
        val ext = file.extension.lowercase()
        val title = file.nameWithoutExtension

        // 1. Source -> markdown (+ locale). Fails safe: ok=false leaves the original alone.
        val raw = when (ext) {
            "txt" -> convertTxt(file)
            "epub" -> convertEpub(file)
            "docx" -> convertDocx(file)
            "pdf" -> convertPdf(file)
            else -> return ConvertResult(ConvertResult.Status.FAILED, null, 0, 0, 0, "Unsupported format .$ext")
        }
        if (!raw.ok) return ConvertResult(ConvertResult.Status.FAILED, null, 0, 0, 0, "extraction failed")

        // The user's chosen language wins over whatever the converter detected.
        val locale = languageOverride ?: raw.locale
        val chunks = BookChunker.splitIntoChunks(raw.markdown, locale)
        val mdWords = chunks.sumOf { countWords(it.text) }
        val sourceWords = sourceWordCount(file, ext)
        val passed = raw.canVerify && verifyPass(mdWords, sourceWords, raw.ok)

        // 2. Build the book folder: same directory, name = source basename without extension.
        val folder = File(file.parentFile, title)
        try {
            folder.mkdirs()
            if (!folder.isDirectory) throw IllegalStateException("Cannot create ${folder.name}")
            File(folder, BookFolder.MARKDOWN_FILE_NAME).writeText(raw.markdown)
            File(folder, BookFolder.CHUNKS_FILE_NAME)
                .writeText(gson.toJson(BookContent(title, locale, chunks)))
            File(folder, BookFolder.MARKER_FILE_NAME).writeText(
                gson.toJson(BookMarker(passed, sourceWords, mdWords, chunks.size, locale, nowIso8601))
            )
        } catch (e: Exception) {
            return ConvertResult(ConvertResult.Status.FAILED, null, mdWords, sourceWords, chunks.size, e.message)
        }

        // 3. The book folder is now the source of truth — always remove the original.
        file.delete()

        return ConvertResult(
            if (passed) ConvertResult.Status.VERIFIED else ConvertResult.Status.UNVERIFIED,
            folder, mdWords, sourceWords, chunks.size,
            if (passed) null else "weak conversion"
        )
    }

    // --- Source -> markdown converters --------------------------------------

    private fun convertTxt(file: File): RawConversion {
        val text = readText(file) ?: return RawConversion("", "en", false)
        return RawConversion(text.replace("\r\n", "\n"), "en", true)
    }

    private fun convertEpub(file: File): RawConversion {
        val zip = try { ZipFile(file) } catch (_: Exception) { return RawConversion("", "en", false) }
        zip.use { archive ->
            // container.xml -> OPF rootfile path.
            val containerXml = entryText("META-INF/container.xml", archive)
                ?: return RawConversion("", "en", false)
            val opfPath = firstCapture("full-path=\"([^\"]+)\"", containerXml)?.let(::percentDecode)
                ?: return RawConversion("", "en", false)
            val opfXml = entryText(opfPath, archive) ?: return RawConversion("", "en", false)

            val locale = firstCapture("<dc:language[^>]*>\\s*([^<\\s]+)", opfXml)?.trim() ?: "en"
            val opfDir = opfPath.substringBeforeLast('/', "")

            // manifest: id -> (href, mediaType)
            val manifest = HashMap<String, Pair<String, String>>()
            for (m in allMatches("<item\\b[^>]*>", opfXml)) {
                val id = firstCapture("id=\"([^\"]+)\"", m) ?: continue
                val href = firstCapture("href=\"([^\"]+)\"", m) ?: continue
                val type = firstCapture("media-type=\"([^\"]+)\"", m) ?: ""
                manifest[id] = href to type
            }
            // spine: itemref idref order
            val parts = ArrayList<String>()
            for (ref in allMatches("<itemref\\b[^>]*>", opfXml)) {
                val idref = firstCapture("idref=\"([^\"]+)\"", ref) ?: continue
                val (href, type) = manifest[idref] ?: continue
                val isContent = type.contains("html") || href.lowercase().endsWith("html")
                if (!isContent) continue
                val doc = entryText(resolveZipPath(opfDir, href), archive) ?: continue
                parts.add(xhtmlToMarkdown(doc))
            }
            val markdown = parts.joinToString("\n\n")
            return RawConversion(markdown, locale, markdown.isNotBlank())
        }
    }

    private fun convertDocx(file: File): RawConversion {
        val xml = try {
            ZipFile(file).use { entryText("word/document.xml", it) }
        } catch (_: Exception) { null } ?: return RawConversion("", "en", false)
        val markdown = docxToMarkdown(xml)
        return RawConversion(markdown, "en", markdown.isNotBlank())
    }

    /**
     * PDF → markdown. Prefers the embedded text layer and only OCRs pages that carry no
     * extractable text, so a digital PDF never pays the OCR cost. If any page needed
     * OCR the conversion is unverifiable.
     */
    private fun convertPdf(file: File): RawConversion {
        PDFBoxResourceLoader.init(context.applicationContext)
        val layers: List<String>? = try {
            PDDocument.load(file).use { doc ->
                val stripper = PDFTextStripper()
                (1..doc.numberOfPages).map { page ->
                    stripper.startPage = page
                    stripper.endPage = page
                    try { stripper.getText(doc) } catch (_: Exception) { "" }
                }
            }
        } catch (_: Exception) {
            null // unreadable by PDFBox — every page goes through OCR below
        }

        val parts = ArrayList<String>()
        var ocrUsed = false
        val pageCount = layers?.size ?: pdfPageCount(file)
        if (pageCount <= 0) return RawConversion("", "en", false)

        val needsOcr = (0 until pageCount).filter { countWords(layers?.getOrNull(it).orEmpty()) == 0 }
        val ocr: Map<Int, String> = if (needsOcr.isEmpty()) emptyMap() else ocrPages(file, needsOcr)

        for (i in 0 until pageCount) {
            val layer = layers?.getOrNull(i).orEmpty()
            if (countWords(layer) > 0) {
                parts.add(layer.replace("\r\n", "\n"))           // real text layer
            } else {
                val text = ocr[i]
                if (text != null && countWords(text) > 0) {      // scanned page → OCR
                    parts.add(text)
                    ocrUsed = true
                }
            }
        }
        val markdown = parts.joinToString("\n\n")
        if (markdown.isBlank()) return RawConversion("", "en", false)
        val locale = LanguageGuesser.detect(markdown) ?: "en"
        return RawConversion(markdown, locale, true, canVerify = !ocrUsed)
    }

    private fun pdfPageCount(file: File): Int = try {
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
            PdfRenderer(fd).use { it.pageCount }
        }
    } catch (_: Exception) { 0 }

    /** Rasterize the given pages (~144 dpi) and recognize their text on-device. */
    private fun ocrPages(file: File, pages: List<Int>): Map<Int, String> {
        val out = HashMap<Int, String>()
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        try {
            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
                PdfRenderer(fd).use { renderer ->
                    for (index in pages) {
                        if (index >= renderer.pageCount) continue
                        renderer.openPage(index).use { page ->
                            if (page.width <= 1 || page.height <= 1) return@use
                            // 2x points ≈ 144 dpi; cap the long edge to keep memory bounded.
                            val scale = min(2.0f, 3000f / maxOf(page.width, page.height))
                            val w = (page.width * scale).toInt().coerceAtLeast(1)
                            val h = (page.height * scale).toInt().coerceAtLeast(1)
                            val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
                            try {
                                bmp.eraseColor(Color.WHITE)
                                val m = Matrix().apply { setScale(scale, scale) }
                                page.render(bmp, null, m, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                                val result = Tasks.await(recognizer.process(InputImage.fromBitmap(bmp, 0)))
                                val lines = result.textBlocks.flatMap { b -> b.lines.map { it.text } }
                                if (lines.isNotEmpty()) out[index] = lines.joinToString("\n")
                            } catch (_: Exception) {
                                // recognition failure for this page: skip it
                            } finally {
                                bmp.recycle()
                            }
                        }
                    }
                }
            }
        } catch (_: Exception) {
            // renderer failure: return whatever was recognized
        } finally {
            recognizer.close()
        }
        return out
    }

    // --- Independent source word count (the verify gate's ground truth) -----

    private fun sourceWordCount(file: File, ext: String): Int = when (ext) {
        "txt" -> countWords(readText(file).orEmpty())
        "docx" -> try {
            ZipFile(file).use { zip ->
                val xml = entryText("word/document.xml", zip) ?: return@use 0
                countWords(stripHtmlForCount(allCaptures(DOCX_TEXT_RUN, xml).joinToString(" ")))
            }
        } catch (_: Exception) { 0 }
        "epub" -> try {
            ZipFile(file).use { zip ->
                var total = 0
                for (entry in zip.entries()) {
                    val lower = entry.name.lowercase()
                    if (!Regex("\\.(x?html?|xml)$").containsMatchIn(lower)) continue
                    if (lower.endsWith("container.xml") || lower.endsWith(".opf")) continue
                    val xml = entryText(entry.name, zip) ?: continue
                    total += countWords(stripHtmlForCount(xml))
                }
                total
            }
        } catch (_: Exception) { 0 }
        // Ground truth is the embedded text layer only; OCR'd PDFs never verify anyway.
        "pdf" -> try {
            PDDocument.load(file).use { countWords(PDFTextStripper().getText(it)) }
        } catch (_: Exception) { 0 }
        else -> 0
    }

    // --- Zip + text helpers -------------------------------------------------

    private fun entryText(path: String, zip: ZipFile): String? = try {
        val entry = zip.getEntry(path) ?: return null
        decodeString(zip.getInputStream(entry).use { it.readBytes() })
    } catch (_: Exception) { null }

    private fun readText(file: File): String? = try {
        decodeString(file.readBytes())
    } catch (_: Exception) { null }

    /** Resolve a spine href (relative to the OPF dir) into a zip entry path, collapsing `.`/`..`. */
    private fun resolveZipPath(base: String, href: String): String {
        val decoded = percentDecode(href.substringBefore('#'))
        val combined = if (base.isEmpty()) decoded else "$base/$decoded"
        val out = ArrayDeque<String>()
        for (seg in combined.split('/')) {
            when (seg) {
                "", "." -> {}
                ".." -> if (out.isNotEmpty()) out.removeLast()
                else -> out.addLast(seg)
            }
        }
        return out.joinToString("/")
    }

    private fun percentDecode(s: String): String = try {
        // URLDecoder treats '+' as space; zip paths keep literal pluses.
        URLDecoder.decode(s.replace("+", "%2B"), "UTF-8")
    } catch (_: Exception) { s }

    companion object {
        /** Minimum ratio of markdown words to source words for a conversion to be trusted. */
        const val VERIFY_MIN_RATIO = 0.9

        /** A `<w:t>` run (and only that — not `<w:tab/>`, `<w:tbl>`, `<w:tc>`...). */
        private const val DOCX_TEXT_RUN = "<w:t(?:\\s[^>]*)?>([\\s\\S]*?)</w:t>"

        private val wordRe = Regex("[\\p{L}\\p{N}]+")

        /** Count word-like tokens (Unicode letters/numbers), language-agnostic. */
        fun countWords(text: String): Int = wordRe.findAll(text).count()

        fun verifyPass(mdWords: Int, sourceWords: Int, ok: Boolean): Boolean {
            if (!ok || mdWords <= 0 || sourceWords <= 0) return false
            return mdWords >= VERIFY_MIN_RATIO * sourceWords
        }

        /** UTF-8 when valid (BOM dropped), else ISO-8859-1. */
        fun decodeString(bytes: ByteArray): String {
            val utf8 = try {
                Charsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(bytes)).toString()
            } catch (_: CharacterCodingException) {
                null
            }
            return (utf8 ?: String(bytes, Charsets.ISO_8859_1)).removePrefix("﻿")
        }

        // --- XHTML / DOCX -> markdown --------------------------------------

        /**
         * Convert an XHTML content document to pandoc-style markdown: headings as `#…`,
         * block boundaries as blank lines, inline HTML left for [BookChunker] to strip.
         */
        fun xhtmlToMarkdown(html: String): String {
            var s = html
            firstCapture("<body[^>]*>([\\s\\S]*?)</body>", s)?.let { s = it }
            s = Regex("<!--[\\s\\S]*?-->").replace(s, " ")
            s = Regex("<script[^>]*>[\\s\\S]*?</script>", RegexOption.IGNORE_CASE).replace(s, " ")
            s = Regex("<style[^>]*>[\\s\\S]*?</style>", RegexOption.IGNORE_CASE).replace(s, " ")
            for (level in 1..6) {
                val hashes = "#".repeat(level)
                s = Regex("<h$level\\b[^>]*>", RegexOption.IGNORE_CASE).replace(s, "\n\n$hashes ")
                s = Regex("</h$level>", RegexOption.IGNORE_CASE).replace(s, "\n\n")
            }
            s = Regex("<br\\s*/?>", RegexOption.IGNORE_CASE).replace(s, "\n")
            for (tag in listOf("p", "div", "li", "blockquote", "tr", "section", "article", "td", "h7")) {
                s = Regex("</$tag>", RegexOption.IGNORE_CASE).replace(s, "\n\n")
            }
            return decodeEntities(s)
        }

        /** DOCX `word/document.xml` → markdown: one block per `<w:p>`, headings from `w:pStyle`. */
        fun docxToMarkdown(xml: String): String {
            val blocks = ArrayList<String>()
            for (para in allCaptures("<w:p\\b[^>]*>([\\s\\S]*?)</w:p>", xml)) {
                val text = allCaptures(DOCX_TEXT_RUN, para).joinToString("")
                val plain = decodeEntities(text).trim()
                if (plain.isEmpty()) continue
                val style = firstCapture("<w:pStyle\\b[^>]*w:val=\"([^\"]+)\"", para)
                val level = style?.let(::headingLevel)
                blocks.add(if (level != null) "${"#".repeat(level)} $plain" else plain)
            }
            return blocks.joinToString("\n\n")
        }

        private fun headingLevel(style: String): Int? {
            if (!Regex("(?i)heading|t[íi]tulo|title").containsMatchIn(style)) return null
            val n = firstCapture("(\\d)", style)?.toIntOrNull()
            return if (n != null && n in 1..6) n else 1
        }

        private fun stripHtmlForCount(html: String): String {
            var s = html
            s = Regex("<script[^>]*>[\\s\\S]*?</script>", RegexOption.IGNORE_CASE).replace(s, " ")
            s = Regex("<style[^>]*>[\\s\\S]*?</style>", RegexOption.IGNORE_CASE).replace(s, " ")
            s = Regex("<[^>]+>").replace(s, " ")
            s = Regex("&[a-zA-Z]+;").replace(s, " ")
            return s
        }

        private val namedEntities = linkedMapOf(
            "&nbsp;" to " ", "&lt;" to "<", "&gt;" to ">", "&quot;" to "\"",
            "&apos;" to "'", "&mdash;" to "—", "&ndash;" to "–", "&hellip;" to "…",
            "&lsquo;" to "‘", "&rsquo;" to "’", "&ldquo;" to "“", "&rdquo;" to "”",
            "&laquo;" to "«", "&raquo;" to "»", "&copy;" to "©", "&deg;" to "°", "&euro;" to "€",
            "&amp;" to "&" // last, so "&amp;lt;" stays "&lt;"
        )

        /** Decode numeric HTML entities and a modest set of common named ones. */
        fun decodeEntities(text: String): String {
            var s = text
            s = Regex("&#x([0-9a-fA-F]+);").replace(s) { m ->
                m.groupValues[1].toIntOrNull(16)?.takeIf { Character.isValidCodePoint(it) }
                    ?.let { String(Character.toChars(it)) } ?: m.value
            }
            s = Regex("&#([0-9]+);").replace(s) { m ->
                m.groupValues[1].toIntOrNull()?.takeIf { Character.isValidCodePoint(it) }
                    ?.let { String(Character.toChars(it)) } ?: m.value
            }
            for ((k, v) in namedEntities) s = s.replace(k, v)
            return s
        }

        // --- Regex utilities -----------------------------------------------

        fun firstCapture(pattern: String, text: String): String? =
            Regex(pattern).find(text)?.groupValues?.getOrNull(1)

        fun allCaptures(pattern: String, text: String): List<String> =
            Regex(pattern).findAll(text).mapNotNull { it.groupValues.getOrNull(1) }.toList()

        fun allMatches(pattern: String, text: String): List<String> =
            Regex(pattern).findAll(text).map { it.value }.toList()
    }
}
