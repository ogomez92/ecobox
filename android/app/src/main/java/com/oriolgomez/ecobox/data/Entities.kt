package com.oriolgomez.ecobox.data

import androidx.room.Entity
import androidx.room.PrimaryKey

/** Per-file metadata, keyed by canonical absolute file path. */
@Entity(tableName = "metadata")
data class MetadataEntity(
    @PrimaryKey val path: String,
    val lastPlayedPosition: Double,
    val duration: Double?,
    val isFavorite: Boolean,
    val updatedAt: Long,
    val lastPlayedDate: Long?,
    /** Bookmark times serialized as comma-separated seconds. */
    val bookmarks: String
)

/** Per chaptered-folder metadata, keyed by canonical folder path. */
@Entity(tableName = "chaptered_metadata")
data class ChapteredMetadataEntity(
    @PrimaryKey val folderPath: String,
    val currentFilePath: String,
    val currentFilePosition: Double,
    val totalDuration: Double,
    val updatedAt: Long,
    /** Bookmarks serialized as "filePath|time" entries joined by newline. */
    val bookmarks: String
)

/** Per book-folder (TTS) reading state, keyed by canonical folder path. */
@Entity(tableName = "book_metadata")
data class BookMetadataEntity(
    @PrimaryKey val folderPath: String,
    val currentChunkIndex: Int,
    val totalChunks: Int,
    val isFavorite: Boolean,
    val updatedAt: Long,
    /** Bookmarks as a JSON array of `{chunkIndex, label}`. */
    val bookmarks: String
)
