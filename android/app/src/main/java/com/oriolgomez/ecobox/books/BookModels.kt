package com.oriolgomez.ecobox.books

import com.google.gson.annotations.SerializedName

/**
 * One spoken unit of a converted book — a single sentence, or a heading line.
 *
 * Mirrors the web app's `Chunk` (and iOS `Chunk`) exactly so `book.chunks.json`
 * round-trips between the phone and the SvelteKit server. The JSON keys
 * (`i`, `text`, `para`, `type`) must not change.
 */
data class Chunk(
    /** Global, stable, zero-based index across the whole book (the position key). */
    val i: Int,
    /** Plain spoken text (markdown stripped). */
    val text: String,
    /** Source block index (heading or paragraph) — used for paragraph jumps. */
    val para: Int,
    val type: ChunkType
)

enum class ChunkType {
    @SerializedName("heading") HEADING,
    @SerializedName("paragraph") PARAGRAPH
}

/** Payload stored in `book.chunks.json` (and returned by `GET /api/books/content`). */
data class BookContent(
    val title: String,
    val locale: String,
    val chunks: List<Chunk>
)

/** A saved chunk (sentence) index with an optional label. */
data class BookBookmark(
    val chunkIndex: Int,
    val label: String? = null
)

/** Contents of the `.BOOK` marker file (JSON). Mirrors the server's `BookMarker`. */
data class BookMarker(
    val verified: Boolean,
    val sourceWords: Int,
    val mdWords: Int,
    val totalChunks: Int,
    val locale: String,
    /** ISO-8601 timestamp string (matches the server's `convertedAt`). */
    val convertedAt: String
)
