package com.oriolgomez.ecobox.data

import com.oriolgomez.ecobox.model.MediaMetadata

/** Saved state for a chaptered folder. */
data class ChapteredInfo(
    val currentFilePath: String,
    val currentFilePosition: Double,
    val totalDuration: Double,
    val updatedAt: Long
)

/** [remoteId] is the server row id for remote books (null for local ones). */
data class ChapteredBookmark(val filePath: String, val time: Double, val remoteId: Int? = null)

/**
 * Protocol over every metadata operation the playback screen performs.
 * Local (Room) and remote (HTTP) implementations conform.
 */
interface MetadataProvider {
    suspend fun getMetadata(path: String): MediaMetadata?
    suspend fun upsertMetadata(m: MediaMetadata, replaceBookmarks: Boolean = false)
    suspend fun deleteMetadata(path: String)

    suspend fun getChapteredMetadata(folderPath: String): ChapteredInfo?
    suspend fun upsertChapteredMetadata(
        folderPath: String,
        currentFilePath: String,
        currentFilePosition: Double,
        totalDuration: Double
    )
    suspend fun deleteChapteredMetadata(folderPath: String)

    suspend fun getChapteredBookmarks(folderPath: String): List<ChapteredBookmark>
    suspend fun addChapteredBookmark(folderPath: String, filePath: String, time: Double)
    suspend fun deleteChapteredBookmark(folderPath: String, filePath: String, time: Double)
}

class RemoteUnsupportedException : Exception("Operation not available for remote library")
