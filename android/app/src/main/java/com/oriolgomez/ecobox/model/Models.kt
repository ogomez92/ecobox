package com.oriolgomez.ecobox.model

import java.io.File

/** Media kind: distinguishes local audiobook, remote streamed audiobook, live radio. */
enum class MediaKind { AUDIOBOOK_LOCAL, AUDIOBOOK_REMOTE, RADIO }

/** Per-file listening metadata. Mirrors iOS MediaMetadata. */
data class MediaMetadata(
    val path: String,
    val lastPlayedPosition: Double = 0.0,
    val duration: Double? = null,
    val isFavorite: Boolean = false,
    val updatedAt: Long = System.currentTimeMillis(),
    val lastPlayedDate: Long? = null,
    val bookmarks: List<Double> = emptyList()
)

/**
 * How an entry is rendered. Classified **once** when the directory is listed (the
 * classifiers hit disk), like iOS `FileSystemEntry.Kind`. Book folder wins over
 * chaptered; radio over raw book.
 */
enum class EntryKind { FOLDER, BOOK_FOLDER, CHAPTERED, RADIO, RAW_BOOK, FILE }

/** A directory entry in the file browser. */
data class FileSystemEntry(
    val file: File,
    val isDirectory: Boolean,
    val kind: EntryKind = EntryKind.FILE
) {
    val name: String get() = file.name
    val path: String get() = file.absolutePath
}

/** A chapter inside a file or chaptered folder. */
data class Chapter(
    val start: Double,
    val title: String?
)

/** Supported audio file extensions (lowercased). */
val AUDIO_EXTENSIONS = setOf("mp3", "m4b", "m4a", "wav", "aac", "flac", "aiff", "caf", "alac", "ogg", "opus")

fun File.isAudio(): Boolean = extension.lowercase() in AUDIO_EXTENSIONS
fun File.isRadio(): Boolean = extension.lowercase() == "radio"
