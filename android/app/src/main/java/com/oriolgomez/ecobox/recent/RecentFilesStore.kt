package com.oriolgomez.ecobox.recent

import android.content.Context
import android.text.format.DateUtils
import com.google.gson.Gson
import com.google.gson.annotations.SerializedName
import com.google.gson.reflect.TypeToken
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.chaptered.ChapteredFolder
import com.oriolgomez.ecobox.fs.FileSystemService
import com.oriolgomez.ecobox.model.EntryKind
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.io.File
import java.text.DateFormat
import java.util.Date

/**
 * What a recently-opened path *is*, which decides both its icon and where it opens.
 *
 * The raw values are the server's `RecentKind` strings, so the same enum describes
 * `GET /api/recent` rows for the remote library and is what `POST /api/recent` is fed.
 */
enum class RecentKind(val raw: String) {
    FILE("file"), RADIO("radio"), CHAPTERED("chaptered"), DAISY("daisy"),
    BOOK("book"), RAWBOOK("rawbook"), FOLDER("folder");

    /** Whether the kind opens in the audio player (as opposed to the reader or the browser). */
    val opensInPlayer: Boolean get() = this == FILE || this == RADIO || this == CHAPTERED || this == DAISY

    /** Short type label for the row's spoken text. */
    fun label(ctx: Context): String = ctx.getString(
        when (this) {
            FILE -> R.string.recent_kind_file
            RADIO -> R.string.internet_radio
            CHAPTERED -> R.string.chaptered_book
            DAISY -> R.string.recent_kind_daisy
            BOOK -> R.string.book
            RAWBOOK -> R.string.unconverted_book
            FOLDER -> R.string.folder
        }
    )

    companion object {
        fun fromRaw(raw: String?): RecentKind? = entries.firstOrNull { it.raw == raw }

        /** Classify a local path the way the explorer would render it. */
        fun classify(file: File, isDirectory: Boolean): RecentKind =
            when (FileSystemService.classify(file, isDirectory)) {
                EntryKind.FOLDER -> FOLDER
                EntryKind.BOOK_FOLDER -> BOOK
                EntryKind.CHAPTERED -> if (ChapteredFolder.isDaisyBook(file)) DAISY else CHAPTERED
                EntryKind.RADIO -> RADIO
                EntryKind.RAW_BOOK -> RAWBOOK
                EntryKind.FILE -> FILE
            }
    }
}

/**
 * One row of the local "recently opened" log. [relativePath] is relative to the library
 * root (never absolute, so a moved storage path doesn't orphan every entry). JSON keys
 * match the iOS `RecentRecord`; [accessedAt] is epoch milliseconds.
 */
data class RecentRecord(
    @SerializedName("relativePath") val relativePath: String,
    @SerializedName("name") val name: String,
    @SerializedName("kind") val kind: String,
    @SerializedName("accessedAt") val accessedAt: Long
) {
    val recentKind: RecentKind get() = RecentKind.fromRaw(kind) ?: RecentKind.FILE
}

/**
 * A recent entry resolved against the file system *now*: where it opens, and whether
 * the original path still exists. Mirrors the server's `RecentEntry.target`.
 */
data class ResolvedRecentEntry(
    val record: RecentRecord,
    /** Whether `record.relativePath` itself still exists. */
    val exists: Boolean,
    /** Nearest existing path (the original when [exists]). */
    val target: File,
    /** Kind of the target as it is on disk right now. */
    val targetKind: RecentKind,
    /** Display name of the target; empty when the target is the library root. */
    val targetName: String
)

/**
 * The "recently opened" log behind the local Recents screen — port of iOS
 * `RecentFilesStore` (itself the twin of the web app's `recent_files` table).
 *
 * Only playable / readable units are recorded (an audio file, a radio station, a DAISY
 * or `.CHAPTERED` folder, a converted book) — browsing a folder is not, since the list
 * answers "what was I listening to". Re-opening a path moves it to the top.
 *
 * Rows are deliberately kept when the file disappears: [resolve] falls back to the
 * nearest ancestor folder that still exists, so an entry never dead-ends.
 *
 * Persisted as JSON in the app's private files dir — outside the library root so it
 * never shows up over USB or in the web server's listing.
 */
class RecentFilesStore(private val root: File, storageDir: File) {
    private val file = File(storageDir, "recent.json")
    private val gson = Gson()
    private val _records = MutableStateFlow<List<RecentRecord>>(emptyList())
    /** Newest first. */
    val records: StateFlow<List<RecentRecord>> = _records

    init { load() }

    /** Record that [f] was opened. Best-effort: bookkeeping never fails playback. */
    @Synchronized
    fun record(f: File, kind: RecentKind) {
        val rel = relativePath(f)?.takeIf { it.isNotEmpty() } ?: return
        val rec = RecentRecord(rel, rel.substringAfterLast('/'), kind.raw, System.currentTimeMillis())
        _records.value = (listOf(rec) + _records.value.filter { it.relativePath != rel }).take(MAX_RECORDS)
        save()
    }

    @Synchronized
    fun remove(record: RecentRecord) {
        _records.value = _records.value.filter { it.relativePath != record.relativePath }
        save()
    }

    @Synchronized
    fun removeAll() {
        _records.value = emptyList()
        save()
    }

    /** Last-access times (epoch ms) keyed by canonical absolute path, for the "recent" sort. */
    fun accessTimesByCanonicalPath(): Map<String, Long> =
        _records.value.associate { canonical(absoluteFile(it.relativePath)) to it.accessedAt }

    /** Every record resolved to a target that exists, newest first. */
    fun resolved(): List<ResolvedRecentEntry> = _records.value.map { resolve(it) }

    /**
     * Deleting `Show/Season 01/ep08.mp3` makes its entry open `Show/Season 01`; deleting
     * that folder too makes it open `Show`; with nothing left it opens the library root.
     */
    fun resolve(record: RecentRecord): ResolvedRecentEntry {
        val parts = record.relativePath.split('/').filter { it.isNotEmpty() }.toMutableList()
        var original = true
        while (true) {
            val rel = parts.joinToString("/")
            val f = absoluteFile(rel)
            if (f.exists()) {
                val kind = if (rel.isEmpty()) RecentKind.FOLDER else RecentKind.classify(f, f.isDirectory)
                return ResolvedRecentEntry(record, original, f, kind, if (rel.isEmpty()) "" else f.name)
            }
            if (parts.isEmpty()) break
            parts.removeAt(parts.size - 1)
            original = false
        }
        return ResolvedRecentEntry(record, false, root, RecentKind.FOLDER, "")
    }

    fun absoluteFile(relativePath: String): File =
        if (relativePath.isEmpty()) root else File(root, relativePath)

    /** [f] relative to the library root, or null when it lives outside it. */
    fun relativePath(f: File): String? {
        val candidates = listOf(f.absolutePath to root.absolutePath, canonical(f) to canonical(root))
        for ((path, base) in candidates) {
            if (path == base) return ""
            val sep = File.separator
            val prefix = if (base.endsWith(sep)) base else base + sep
            // Stored with '/' whatever the platform separator is.
            if (path.startsWith(prefix)) return path.removePrefix(prefix).replace(File.separatorChar, '/')
        }
        return null
    }

    private fun load() {
        try {
            if (!file.exists()) return
            val type = object : TypeToken<List<RecentRecord>>() {}.type
            val list: List<RecentRecord>? = gson.fromJson(file.readText(), type)
            _records.value = list.orEmpty()
                .filter { !it.relativePath.isNullOrEmpty() }
                .sortedByDescending { it.accessedAt }
        } catch (_: Exception) {
            // A corrupt log just starts over.
        }
    }

    private fun save() {
        try {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(gson.toJson(_records.value))
            if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
        } catch (_: Exception) {
            // Best-effort: the list simply lasts for this process.
        }
    }

    companion object {
        /** Cap on retained rows; the oldest fall off automatically. */
        const val MAX_RECORDS = 100

        fun canonical(f: File): String = try { f.canonicalPath } catch (_: Exception) { f.absolutePath }

        /** Parent folder of a relative path; empty for a top-level entry. */
        fun parentPath(relativePath: String): String =
            relativePath.trim('/').substringBeforeLast('/', "")
    }
}

/**
 * Relative-time label for Recents rows ("3 min ago", "yesterday"), falling back to a
 * short date past a week — the web app's `formatRelativeTime`. Localized by the system.
 */
fun formatRelativeAccessTime(timeMs: Long, now: Long = System.currentTimeMillis()): String {
    if (timeMs <= 0) return ""
    if (kotlin.math.abs(now - timeMs) >= 7 * DateUtils.DAY_IN_MILLIS) {
        return DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(timeMs))
    }
    return DateUtils.getRelativeTimeSpanString(
        timeMs, now, DateUtils.MINUTE_IN_MILLIS, DateUtils.FORMAT_ABBREV_RELATIVE
    ).toString()
}
