package com.oriolgomez.ecobox.remote

import com.oriolgomez.ecobox.data.ChapteredBookmark
import com.oriolgomez.ecobox.data.ChapteredInfo
import com.oriolgomez.ecobox.data.MetadataProvider
import com.oriolgomez.ecobox.data.RemoteUnsupportedException
import com.oriolgomez.ecobox.model.MediaMetadata
import kotlin.math.abs

/**
 * Metadata provider backed by the remote HTTP API — the port of iOS
 * `RemoteMetadataService`. Single-file methods take the player's media URL
 * (`<base>/api/media/<rel>`) and translate it back to the server path.
 *
 * Multi-file books (DAISY / `.CHAPTERED`) use `/api/chaptered/…`: the folder comes in
 * as its media URL, and member files are the server-relative paths the book manifest
 * named — a bookmark is a file plus an offset, since a bare time is ambiguous.
 */
class RemoteMetadataService(private val client: RemoteApiClient) : MetadataProvider {

    /** Server path for a media URL (or an already-relative path). */
    private fun serverPath(mediaUrlOrPath: String): String? =
        if (mediaUrlOrPath.startsWith("http://") || mediaUrlOrPath.startsWith("https://"))
            client.serverPath(mediaUrlOrPath)
        else mediaUrlOrPath.trimStart('/')

    override suspend fun getMetadata(path: String): MediaMetadata? {
        val sp = serverPath(path) ?: return null
        val server = client.getMetadata(sp)
        val bookmarks = try { client.getBookmarks(sp).map { it.time }.sorted() } catch (_: Exception) { emptyList() }
        if (server == null) {
            if (bookmarks.isEmpty()) return null
            return MediaMetadata(path = path, bookmarks = bookmarks)
        }
        val pos = server.lastPlayedPosition ?: 0.0
        val dur = server.duration
        // The server always answers with a record; zero position + no duration + never
        // played + no bookmarks means "nothing saved yet".
        if (pos == 0.0 && dur == null && server.lastPlayedDate == null && bookmarks.isEmpty()) return null
        return MediaMetadata(
            path = path,
            lastPlayedPosition = pos,
            duration = dur,
            isFavorite = server.isFavorite ?: false,
            bookmarks = bookmarks
        )
    }

    override suspend fun upsertMetadata(m: MediaMetadata, replaceBookmarks: Boolean) {
        val sp = serverPath(m.path) ?: throw RemoteUnsupportedException()
        client.putMetadata(sp, m.lastPlayedPosition, m.duration, m.isFavorite)
        if (!replaceBookmarks) return
        // Diff against the server's set: only POST additions and DELETE removals, so
        // bookmark rows keep their stable ids.
        val existing = try { client.getBookmarks(sp) } catch (_: Exception) { emptyList() }
        for (b in existing) {
            if (m.bookmarks.none { abs(it - b.time) < 0.5 }) {
                try { client.deleteBookmark(b.id) } catch (_: Exception) {}
            }
        }
        for (t in m.bookmarks) {
            if (existing.none { abs(it.time - t) < 0.5 }) {
                try { client.addBookmark(sp, t, null) } catch (_: Exception) {}
            }
        }
    }

    override suspend fun deleteMetadata(path: String) { throw RemoteUnsupportedException() }

    // --- Chaptered (DAISY books and .CHAPTERED folders) ---------------------

    override suspend fun getChapteredMetadata(folderPath: String): ChapteredInfo? {
        val fp = serverPath(folderPath) ?: return null
        val saved = client.chapteredMetadata(fp)
        val cur = saved.currentFilePath ?: return null
        return ChapteredInfo(cur, saved.currentFilePosition ?: 0.0, saved.totalDuration ?: 0.0,
            System.currentTimeMillis())
    }

    override suspend fun upsertChapteredMetadata(
        folderPath: String, currentFilePath: String, currentFilePosition: Double, totalDuration: Double
    ) {
        val fp = serverPath(folderPath) ?: throw RemoteApiException.NotFound()
        client.putChapteredMetadata(fp, currentFilePath, currentFilePosition,
            totalDuration.takeIf { it > 0 })
    }

    override suspend fun deleteChapteredMetadata(folderPath: String) { throw RemoteUnsupportedException() }

    override suspend fun getChapteredBookmarks(folderPath: String): List<ChapteredBookmark> {
        val fp = serverPath(folderPath) ?: return emptyList()
        return client.chapteredBookmarks(fp).map { ChapteredBookmark(it.filePath, it.time, it.id) }
    }

    override suspend fun addChapteredBookmark(folderPath: String, filePath: String, time: Double) {
        val fp = serverPath(folderPath) ?: throw RemoteApiException.NotFound()
        client.addChapteredBookmark(fp, filePath, time, null)
    }

    override suspend fun deleteChapteredBookmark(folderPath: String, filePath: String, time: Double) {
        val fp = serverPath(folderPath) ?: throw RemoteApiException.NotFound()
        // Prefer deleting by id (exact); fall back to the server's (path, file, time) match.
        val row = try {
            client.chapteredBookmarks(fp).firstOrNull { it.filePath == filePath && abs(it.time - time) < 0.5 }
        } catch (_: Exception) { null }
        if (row != null) client.deleteChapteredBookmark(row.id)
        else client.deleteChapteredBookmark(fp, filePath, time)
    }
}
