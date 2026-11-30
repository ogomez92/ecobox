package com.oriolgomez.ecobox.books

import com.google.gson.Gson
import java.io.File

/**
 * Utilities for converted **book folders** — the TTS counterpart of `ChapteredFolder`.
 * A book folder is a directory holding a `.BOOK` marker plus `book.md` and
 * `book.chunks.json`, produced by [BookImportService] (local) or the server's
 * `bookConvert.ts` (remote). It is read aloud by [BookReaderController].
 */
object BookFolder {
    const val MARKER_FILE_NAME = ".BOOK"
    const val CHUNKS_FILE_NAME = "book.chunks.json"
    const val MARKDOWN_FILE_NAME = "book.md"

    private val gson = Gson()

    /** True when the directory carries the `.BOOK` marker. */
    fun isBookFolder(folder: File): Boolean =
        folder.isDirectory && File(folder, MARKER_FILE_NAME).exists()

    /** Read and parse the `.BOOK` marker, or null if absent/unreadable. */
    fun readMarker(folder: File): BookMarker? = try {
        val f = File(folder, MARKER_FILE_NAME)
        if (!f.exists()) null else gson.fromJson(f.readText(), BookMarker::class.java)
    } catch (_: Exception) {
        null
    }

    /** `verified` flag from the marker; true if the marker is legacy/unparsable. */
    fun isVerified(folder: File): Boolean = readMarker(folder)?.verified ?: true

    /** Read & decode the chunk list (`{ title, locale, chunks }`). */
    fun loadContent(folder: File): BookContent =
        parseContent(File(folder, CHUNKS_FILE_NAME).readText())

    /**
     * Decode a `{ title, locale, chunks }` payload defensively: Gson ignores Kotlin
     * nullability, so a chunk missing `text`/`type` would otherwise surface as a
     * null in a non-null field and crash later.
     */
    fun parseContent(json: String): BookContent {
        val raw = gson.fromJson(json, RawContent::class.java)
            ?: throw IllegalStateException("Empty book content")
        val chunks = raw.chunks.orEmpty().mapNotNull { c ->
            val text = c?.text ?: return@mapNotNull null
            Chunk(
                i = c.i ?: return@mapNotNull null,
                text = text,
                para = c.para ?: 0,
                type = c.type ?: ChunkType.PARAGRAPH
            )
        }
        return BookContent(title = raw.title.orEmpty(), locale = raw.locale.orEmpty(), chunks = chunks)
    }

    private class RawChunk(val i: Int?, val text: String?, val para: Int?, val type: ChunkType?)
    private class RawContent(val title: String?, val locale: String?, val chunks: List<RawChunk?>?)
}
