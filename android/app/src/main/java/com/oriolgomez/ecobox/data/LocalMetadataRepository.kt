package com.oriolgomez.ecobox.data

import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import com.oriolgomez.ecobox.books.BookBookmark
import com.oriolgomez.ecobox.model.MediaMetadata
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.abs

/** Room-backed local metadata service. Keyed by canonical file path. */
class LocalMetadataRepository(private val dao: MetadataDao) : MetadataProvider {

    private fun canonical(path: String): String = try {
        File(path).canonicalPath
    } catch (_: Exception) {
        File(path).absolutePath
    }

    private fun encodeBookmarks(list: List<Double>): String =
        list.sorted().joinToString(",")

    private fun decodeBookmarks(s: String): List<Double> =
        if (s.isBlank()) emptyList()
        else s.split(",").mapNotNull { it.trim().toDoubleOrNull() }.sorted()

    override suspend fun getMetadata(path: String): MediaMetadata? = withContext(Dispatchers.IO) {
        val key = canonical(path)
        dao.get(key)?.let {
            MediaMetadata(
                path = it.path,
                lastPlayedPosition = it.lastPlayedPosition,
                duration = it.duration,
                isFavorite = it.isFavorite,
                updatedAt = it.updatedAt,
                lastPlayedDate = it.lastPlayedDate,
                bookmarks = decodeBookmarks(it.bookmarks)
            )
        }
    }

    override suspend fun upsertMetadata(m: MediaMetadata, replaceBookmarks: Boolean) =
        withContext(Dispatchers.IO) {
            val key = canonical(m.path)
            val existing = dao.get(key)
            // Defensive merge: avoid clobbering existing bookmarks with an empty list.
            val bookmarks = when {
                replaceBookmarks -> m.bookmarks
                m.bookmarks.isEmpty() && existing != null && existing.bookmarks.isNotBlank() ->
                    decodeBookmarks(existing.bookmarks)
                else -> m.bookmarks
            }
            dao.upsert(
                MetadataEntity(
                    path = key,
                    lastPlayedPosition = m.lastPlayedPosition,
                    duration = m.duration,
                    isFavorite = m.isFavorite,
                    updatedAt = m.updatedAt,
                    lastPlayedDate = m.lastPlayedDate,
                    bookmarks = encodeBookmarks(bookmarks)
                )
            )
        }

    override suspend fun deleteMetadata(path: String) = withContext(Dispatchers.IO) {
        dao.delete(canonical(path))
    }

    suspend fun getAll(): List<MediaMetadata> = withContext(Dispatchers.IO) {
        dao.getAll().map {
            MediaMetadata(
                it.path, it.lastPlayedPosition, it.duration, it.isFavorite,
                it.updatedAt, it.lastPlayedDate, decodeBookmarks(it.bookmarks)
            )
        }
    }

    /** All chaptered-folder records (incl. their bookmark blob) — for backup. */
    suspend fun getAllChaptered(): List<ChapteredMetadataEntity> = withContext(Dispatchers.IO) {
        dao.getAllChaptered()
    }

    /** Restore a chaptered record from a backup, honoring newer local data (like iOS). */
    suspend fun restoreChaptered(e: ChapteredMetadataEntity) = withContext(Dispatchers.IO) {
        val existing = dao.getChaptered(e.folderPath)
        if (existing == null || existing.updatedAt < e.updatedAt) dao.upsertChaptered(e)
    }

    // --- Chaptered ---

    private fun encodeChBookmarks(list: List<ChapteredBookmark>): String =
        list.joinToString("\n") { "${it.filePath}|${it.time}" }

    private fun decodeChBookmarks(s: String): List<ChapteredBookmark> =
        if (s.isBlank()) emptyList()
        else s.split("\n").mapNotNull { line ->
            val i = line.lastIndexOf('|')
            if (i < 0) return@mapNotNull null
            val t = line.substring(i + 1).toDoubleOrNull() ?: return@mapNotNull null
            ChapteredBookmark(line.substring(0, i), t)
        }

    override suspend fun getChapteredMetadata(folderPath: String): ChapteredInfo? =
        withContext(Dispatchers.IO) {
            dao.getChaptered(canonical(folderPath))?.let {
                ChapteredInfo(it.currentFilePath, it.currentFilePosition, it.totalDuration, it.updatedAt)
            }
        }

    override suspend fun upsertChapteredMetadata(
        folderPath: String,
        currentFilePath: String,
        currentFilePosition: Double,
        totalDuration: Double
    ) = withContext(Dispatchers.IO) {
        val key = canonical(folderPath)
        val existing = dao.getChaptered(key)
        dao.upsertChaptered(
            ChapteredMetadataEntity(
                folderPath = key,
                currentFilePath = currentFilePath,
                currentFilePosition = currentFilePosition,
                totalDuration = totalDuration,
                updatedAt = System.currentTimeMillis(),
                bookmarks = existing?.bookmarks ?: ""
            )
        )
    }

    override suspend fun deleteChapteredMetadata(folderPath: String) = withContext(Dispatchers.IO) {
        dao.deleteChaptered(canonical(folderPath))
    }

    override suspend fun getChapteredBookmarks(folderPath: String): List<ChapteredBookmark> =
        withContext(Dispatchers.IO) {
            dao.getChaptered(canonical(folderPath))?.let { decodeChBookmarks(it.bookmarks) }
                ?.sortedWith(compareBy({ it.filePath }, { it.time })) ?: emptyList()
        }

    override suspend fun addChapteredBookmark(folderPath: String, filePath: String, time: Double) =
        withContext(Dispatchers.IO) {
            val key = canonical(folderPath)
            val existing = dao.getChaptered(key)
            if (existing != null) {
                val list = decodeChBookmarks(existing.bookmarks)
                val dup = list.any { it.filePath == filePath && abs(it.time - time) < 0.5 }
                if (!dup) {
                    dao.upsertChaptered(
                        existing.copy(
                            bookmarks = encodeChBookmarks(list + ChapteredBookmark(filePath, time)),
                            updatedAt = System.currentTimeMillis()
                        )
                    )
                }
            } else {
                dao.upsertChaptered(
                    ChapteredMetadataEntity(
                        folderPath = key,
                        currentFilePath = filePath,
                        currentFilePosition = 0.0,
                        totalDuration = 0.0,
                        updatedAt = System.currentTimeMillis(),
                        bookmarks = encodeChBookmarks(listOf(ChapteredBookmark(filePath, time)))
                    )
                )
            }
        }

    override suspend fun deleteChapteredBookmark(folderPath: String, filePath: String, time: Double) =
        withContext(Dispatchers.IO) {
            val key = canonical(folderPath)
            val existing = dao.getChaptered(key) ?: return@withContext
            val list = decodeChBookmarks(existing.bookmarks)
                .filterNot { it.filePath == filePath && abs(it.time - time) < 0.5 }
            dao.upsertChaptered(
                existing.copy(bookmarks = encodeChBookmarks(list), updatedAt = System.currentTimeMillis())
            )
        }

    // --- Books (TTS reading position + chunk bookmarks) ---

    private val gson = Gson()

    private fun encodeBookBookmarks(list: List<BookBookmark>): String = gson.toJson(list)

    private fun decodeBookBookmarks(s: String): List<BookBookmark> = try {
        if (s.isBlank()) emptyList()
        else gson.fromJson<List<BookBookmark>>(s, object : TypeToken<List<BookBookmark>>() {}.type)
            .orEmpty()
    } catch (_: Exception) {
        emptyList()
    }

    /** Saved (chunk index, total chunks) for a book folder, or null. */
    suspend fun getBookPosition(folderPath: String): Pair<Int, Int>? = withContext(Dispatchers.IO) {
        dao.getBook(canonical(folderPath))?.let { it.currentChunkIndex to it.totalChunks }
    }

    suspend fun upsertBookPosition(folderPath: String, currentChunkIndex: Int, totalChunks: Int) =
        withContext(Dispatchers.IO) {
            val key = canonical(folderPath)
            val existing = dao.getBook(key)
            dao.upsertBook(
                existing?.copy(
                    currentChunkIndex = currentChunkIndex,
                    totalChunks = totalChunks,
                    updatedAt = System.currentTimeMillis()
                ) ?: BookMetadataEntity(
                    folderPath = key, currentChunkIndex = currentChunkIndex,
                    totalChunks = totalChunks, isFavorite = false,
                    updatedAt = System.currentTimeMillis(), bookmarks = ""
                )
            )
        }

    suspend fun deleteBookMetadata(folderPath: String) = withContext(Dispatchers.IO) {
        dao.deleteBook(canonical(folderPath))
    }

    suspend fun getBookBookmarks(folderPath: String): List<BookBookmark> = withContext(Dispatchers.IO) {
        dao.getBook(canonical(folderPath))?.let { decodeBookBookmarks(it.bookmarks) }
            ?.sortedBy { it.chunkIndex } ?: emptyList()
    }

    suspend fun addBookBookmark(folderPath: String, chunkIndex: Int, label: String?) =
        withContext(Dispatchers.IO) {
            val key = canonical(folderPath)
            val existing = dao.getBook(key)
            if (existing != null) {
                val list = decodeBookBookmarks(existing.bookmarks)
                if (list.none { it.chunkIndex == chunkIndex }) {
                    dao.upsertBook(existing.copy(
                        bookmarks = encodeBookBookmarks(list + BookBookmark(chunkIndex, label)),
                        updatedAt = System.currentTimeMillis()
                    ))
                }
            } else {
                dao.upsertBook(BookMetadataEntity(
                    folderPath = key, currentChunkIndex = chunkIndex, totalChunks = 0,
                    isFavorite = false, updatedAt = System.currentTimeMillis(),
                    bookmarks = encodeBookBookmarks(listOf(BookBookmark(chunkIndex, label)))
                ))
            }
        }

    suspend fun deleteBookBookmark(folderPath: String, chunkIndex: Int) = withContext(Dispatchers.IO) {
        val key = canonical(folderPath)
        val existing = dao.getBook(key) ?: return@withContext
        val list = decodeBookBookmarks(existing.bookmarks).filterNot { it.chunkIndex == chunkIndex }
        dao.upsertBook(existing.copy(
            bookmarks = encodeBookBookmarks(list), updatedAt = System.currentTimeMillis()
        ))
    }

    /** All book records — for backup. */
    suspend fun getAllBooks(): List<BookMetadataEntity> = withContext(Dispatchers.IO) { dao.getAllBooks() }

    /** Restore a book record from a backup, honoring newer local data. */
    suspend fun restoreBook(e: BookMetadataEntity) = withContext(Dispatchers.IO) {
        val existing = dao.getBook(e.folderPath)
        if (existing == null || existing.updatedAt < e.updatedAt) dao.upsertBook(e)
    }
}
