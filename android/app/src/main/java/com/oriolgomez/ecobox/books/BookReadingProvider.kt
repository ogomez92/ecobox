package com.oriolgomez.ecobox.books

import com.oriolgomez.ecobox.data.LocalMetadataRepository
import com.oriolgomez.ecobox.remote.RemoteApiClient
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * The book operations [BookReaderController] performs, so the reader doesn't care
 * where the book lives — one Room-backed local implementation and one HTTP-backed
 * remote implementation, like iOS `BookReadingProvider`.
 */
interface BookReadingProvider {
    /** Stable identity for the book (used to scope the reader). */
    val id: String
    suspend fun loadContent(): BookContent
    /** Saved reading position as a chunk index (0 if none). */
    suspend fun loadPosition(): Int
    /** Persist the current chunk index (best-effort; never throws). */
    suspend fun savePosition(chunkIndex: Int, totalChunks: Int)
    /** Bookmarks (chunk-indexed). Best-effort; empty on failure. */
    suspend fun loadBookmarks(): List<BookBookmark>
    suspend fun addBookmark(chunkIndex: Int, label: String?)
    suspend fun deleteBookmark(chunkIndex: Int)
    /** Log that the book was opened, for the Recents list (local log or server). Best-effort. */
    suspend fun recordRecentAccess()
}

/** Local books: read the folder's `book.chunks.json`; persist position in Room. */
class LocalBookReadingService(
    private val folder: File,
    private val metadata: LocalMetadataRepository
) : BookReadingProvider {
    override val id: String get() = "local:" + folder.absolutePath

    override suspend fun loadContent(): BookContent =
        withContext(Dispatchers.IO) { BookFolder.loadContent(folder) }

    override suspend fun loadPosition(): Int =
        try { metadata.getBookPosition(folder.absolutePath)?.first ?: 0 } catch (_: Exception) { 0 }

    override suspend fun savePosition(chunkIndex: Int, totalChunks: Int) {
        try { metadata.upsertBookPosition(folder.absolutePath, chunkIndex, totalChunks) } catch (_: Exception) {}
    }

    override suspend fun loadBookmarks(): List<BookBookmark> =
        try { metadata.getBookBookmarks(folder.absolutePath) } catch (_: Exception) { emptyList() }

    override suspend fun addBookmark(chunkIndex: Int, label: String?) {
        try { metadata.addBookBookmark(folder.absolutePath, chunkIndex, label) } catch (_: Exception) {}
    }

    override suspend fun deleteBookmark(chunkIndex: Int) {
        try { metadata.deleteBookBookmark(folder.absolutePath, chunkIndex) } catch (_: Exception) {}
    }

    override suspend fun recordRecentAccess() {
        try {
            com.oriolgomez.ecobox.ServiceLocator.recentFiles.record(folder, com.oriolgomez.ecobox.recent.RecentKind.BOOK)
        } catch (_: Exception) {}
    }
}

/** Remote books: chunks + position over the server's `/api/books/…` endpoints. */
class RemoteBookReadingService(
    private val client: RemoteApiClient,
    /** Server-relative path of the book folder. */
    private val path: String
) : BookReadingProvider {
    override val id: String get() = "remote:${client.baseUrl}/$path"

    override suspend fun loadContent(): BookContent = client.bookContent(path)

    override suspend fun loadPosition(): Int =
        try { client.bookMetadata(path).currentChunkIndex ?: 0 } catch (_: Exception) { 0 }

    override suspend fun savePosition(chunkIndex: Int, totalChunks: Int) {
        try { client.putBookMetadata(path, chunkIndex, totalChunks) } catch (_: Exception) {}
    }

    override suspend fun loadBookmarks(): List<BookBookmark> =
        try { client.bookBookmarks(path) } catch (_: Exception) { emptyList() }

    override suspend fun addBookmark(chunkIndex: Int, label: String?) {
        try { client.addBookBookmark(path, chunkIndex, label) } catch (_: Exception) {}
    }

    override suspend fun deleteBookmark(chunkIndex: Int) {
        try { client.deleteBookBookmark(path, chunkIndex) } catch (_: Exception) {}
    }

    override suspend fun recordRecentAccess() {
        try { client.recordRecent(path, com.oriolgomez.ecobox.recent.RecentKind.BOOK) } catch (_: Exception) {}
    }
}
