package com.oriolgomez.ecobox.remote

import com.google.gson.annotations.SerializedName
import com.oriolgomez.ecobox.recent.RecentKind

data class RemoteServerConfig(val baseUrl: String, val username: String?) {
    companion object {
        /**
         * Username sent in HTTP Basic auth when the user supplies only a password (the
         * server's app-password gate checks the password and ignores the username, but
         * Basic auth still needs a non-empty user component). Same value as iOS.
         */
        const val DEFAULT_BASIC_AUTH_USER = "ecobox"

        /**
         * The effective Basic-auth username: the user-supplied one if present, otherwise
         * the default — but only when there's a password to send. Null when there are
         * no credentials at all (server requires no auth).
         */
        fun effectiveUsername(username: String?, password: String?): String? = when {
            !username.isNullOrEmpty() -> username
            !password.isNullOrEmpty() -> DEFAULT_BASIC_AUTH_USER
            else -> null
        }
    }
}

/**
 * A remembered server. Its password (if any) lives in encrypted storage keyed by
 * [baseURL]; only the URL and username are stored here. JSON keys match iOS
 * `SavedRemoteSession`.
 */
data class SavedRemoteSession(
    @SerializedName("baseURL") val baseURL: String,
    @SerializedName("username") val username: String = ""
)

// --- DTOs (match the server JSON shape) ------------------------------------
// Gson ignores Kotlin nullability, so anything the server may omit is nullable.

data class RemoteFileEntry(
    val name: String,
    val path: String,
    val isDirectory: Boolean,
    val size: Long? = null,
    val modifiedAt: String? = null,
    val duration: Double? = null,
    val isChapteredFolder: Boolean? = null,
    val isDaisyBook: Boolean? = null,
    val isRadioFile: Boolean? = null,
    val isProtected: Boolean? = null,
    /** A converted book folder (book.md + book.chunks.json + .BOOK marker). */
    val isBookFolder: Boolean? = null,
    /** false when the conversion only loosely passed verify. */
    val bookVerified: Boolean? = null,
    /** A raw, not-yet-converted book source file that can be converted server-side. */
    val isRawBook: Boolean? = null,
    /**
     * Epoch **milliseconds** of the last time this entry was opened/played; absent = never.
     * For a directory it is the newest thing played *inside* it (the server's `lastPlayed.ts`).
     */
    val lastPlayedAt: Double? = null
) {
    val isChapteredResolved: Boolean
        get() = (isChapteredFolder ?: false) || (isDaisyBook ?: false)

    /** [lastPlayedAt] as epoch ms, or null when never played / not a usable number. */
    val lastPlayedMs: Long?
        get() = lastPlayedAt?.takeIf { it.isFinite() && it > 0 }?.toLong()

    val isBookFolderResolved: Boolean get() = isBookFolder ?: false
}

data class RemoteFilesResponse(
    val files: List<RemoteFileEntry>? = null,
    val unlocked: Boolean? = null
)

/** `GET /api/search` — name search scoped to a folder and everything below it. */
data class RemoteSearchResponse(
    val results: List<RemoteFileEntry>? = null,
    /** Real match count; `results` is capped by the server (default 200). */
    val total: Int? = null
)

/** Where a recent entry opens **now** (the nearest existing ancestor when the original is gone). */
data class RemoteRecentTarget(
    /** Nearest existing path — equal to the entry's `path` when it exists; "" = media root. */
    val path: String? = null,
    val kind: String? = null,
    /** Display name ("" when the target is the media root). */
    val name: String? = null
) {
    /** An unknown kind (newer server) still has to open somewhere: the folder browser. */
    val recentKind: RecentKind get() = RecentKind.fromRaw(kind) ?: RecentKind.FOLDER
}

/**
 * One row of `GET /api/recent`. `path`/`name`/`kind` describe what was opened *at the
 * time it was opened*; [target] is where it opens now.
 */
data class RemoteRecentEntry(
    val path: String,
    val name: String? = null,
    val kind: String? = null,
    /** `toISOString()` output (with milliseconds). */
    val accessedAt: String? = null,
    val exists: Boolean? = null,
    val target: RemoteRecentTarget? = null
) {
    /** An unknown kind still lists; "file" is the label of last resort. */
    val recentKind: RecentKind get() = RecentKind.fromRaw(kind) ?: RecentKind.FILE
    val existsResolved: Boolean get() = exists ?: true
    val displayName: String get() = name?.takeIf { it.isNotEmpty() } ?: path.substringAfterLast('/')
    val accessedAtMs: Long get() = parseIsoMillis(accessedAt) ?: 0L
    /** Where the row opens: the server's target, or the entry itself if the server sent none. */
    val targetPath: String get() = target?.path ?: if (existsResolved) path else ""
    val targetKind: RecentKind get() = target?.recentKind ?: if (existsResolved) recentKind else RecentKind.FOLDER

    companion object {
        /** Parses ISO-8601 with or without fractional seconds ("2026-11-21T04:41:02.669Z"). */
        fun parseIsoMillis(raw: String?): Long? {
            if (raw.isNullOrBlank()) return null
            return try {
                java.time.OffsetDateTime.parse(raw).toInstant().toEpochMilli()
            } catch (_: Exception) {
                try { java.time.Instant.parse(raw).toEpochMilli() } catch (_: Exception) { null }
            }
        }
    }
}

data class RemoteRecentResponse(val recent: List<RemoteRecentEntry>? = null)

data class RemoteProtectResponse(val protected: Boolean? = null)

data class RemoteStorage(val used: Long, val free: Long, val total: Long)

data class RemoteServerMetadata(
    val path: String? = null,
    val lastPlayedPosition: Double? = null,
    val duration: Double? = null,
    val isFavorite: Boolean? = null,
    val lastPlayedDate: String? = null
)

data class RemoteBookMetadata(
    val currentChunkIndex: Int? = null,
    val totalChunks: Int? = null,
    val isFavorite: Boolean? = null
)

data class RemoteConvertResult(
    /** "verified" | "unverified" | "failed" */
    val status: String? = null,
    val folderPath: String? = null,
    val reason: String? = null
)

data class RemoteBookmark(
    val id: Int,
    val mediaPath: String? = null,
    val time: Double,
    val label: String? = null
)

data class RemoteChapter(
    val title: String? = null,
    /** Book-timeline position for a multi-file book; the in-file offset for a single file. */
    val startTime: Double = 0.0,
    val endTime: Double? = null,
    val filePath: String? = null,
    /** Offset *within* [filePath] — what to seek to once that file is loaded. */
    val fileStartTime: Double? = null,
    /** DAISY heading depth (1–6). */
    val level: Int? = null
)

data class RemoteChaptersResponse(
    /** "id3" | "mp4" | "daisy" | "chaptered" | "none" */
    val type: String? = null,
    val chapters: List<RemoteChapter>? = null,
    val title: String? = null,
    val totalDuration: Double? = null
)

/** One audio file of a multi-file book, with its place on the book's timeline. */
data class RemoteChapteredFile(
    val path: String,
    val duration: Double = 0.0,
    val startTime: Double = 0.0
)

data class RemoteChapteredBookmark(
    val id: Int,
    val folderPath: String? = null,
    val filePath: String,
    val time: Double,
    val label: String? = null
)

data class RemoteChapteredPosition(
    val currentFilePath: String? = null,
    val currentFilePosition: Double? = null,
    val totalDuration: Double? = null
)

/** Everything needed to open a multi-file book (`GET /api/chaptered/book`). */
data class RemoteChapteredBook(
    /** "daisy" | "chaptered" | "file" (the path is a plain audio file). */
    val type: String? = null,
    val title: String? = null,
    val author: String? = null,
    val totalDuration: Double? = null,
    val files: List<RemoteChapteredFile>? = null,
    val chapters: List<RemoteChapter>? = null,
    val metadata: RemoteChapteredPosition? = null,
    val bookmarks: List<RemoteChapteredBookmark>? = null
) {
    val isBook: Boolean get() = type == "daisy" || type == "chaptered"
}

data class UnlockResponse(val unlocked: Boolean)

// --- Request bodies (Gson omits null fields, like Swift's encodeIfPresent) ----

data class PutMetadataBody(
    val path: String,
    val lastPlayedPosition: Double,
    val duration: Double?,
    val isFavorite: Boolean
)

data class AddBookmarkBody(val mediaPath: String, val time: Double, val label: String?)

data class UnlockBody(val key: String)

data class PutChapteredMetadataBody(
    val folderPath: String,
    val currentFilePath: String,
    val currentFilePosition: Double,
    val totalDuration: Double?
)

data class AddChapteredBookmarkBody(
    val folderPath: String,
    val filePath: String,
    val time: Double,
    val label: String?
)

data class PutBookMetadataBody(
    val bookFolderPath: String,
    val currentChunkIndex: Int,
    val totalChunks: Int
)

data class AddBookBookmarkBody(val bookFolderPath: String, val chunkIndex: Int, val label: String?)

data class ConvertBookBody(val path: String)

data class CreateFolderBody(val path: String, val name: String)

data class ProtectBody(val path: String)

/** [kind] null is omitted (Gson skips nulls), so the server classifies the path itself. */
data class RecordRecentBody(val path: String, val kind: String?)

/** API error categories. */
sealed class RemoteApiException(message: String) : Exception(message) {
    class Unauthorized : RemoteApiException("Invalid credentials")
    class NotFound : RemoteApiException("Not found")
    class Forbidden : RemoteApiException("Access denied")
    class Network(val cause0: Throwable) : RemoteApiException(cause0.localizedMessage ?: "Network error")
    class BadResponse(val code: Int) : RemoteApiException("Unexpected server response ($code)")
    class Unsupported : RemoteApiException("Operation not available for remote library")
}
