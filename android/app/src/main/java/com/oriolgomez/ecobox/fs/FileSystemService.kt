package com.oriolgomez.ecobox.fs

import android.os.StatFs
import com.oriolgomez.ecobox.books.BookChunker
import com.oriolgomez.ecobox.books.BookFolder
import com.oriolgomez.ecobox.chaptered.ChapteredFolder
import com.oriolgomez.ecobox.model.AUDIO_EXTENSIONS
import com.oriolgomez.ecobox.model.EntryKind
import com.oriolgomez.ecobox.model.FileSystemEntry
import java.io.File
import java.text.Collator

/** Directory listing + sizing. Mirrors iOS FileSystemService. */
object FileSystemService {

    /** Locale-aware, case- and accent-tolerant name order (iOS localizedCaseInsensitiveCompare). */
    val nameCollator: Collator get() = Collator.getInstance().apply { strength = Collator.SECONDARY }

    /** Lists a directory: directories first, then files, both by localized name. */
    fun listDirectory(dir: File, classify: Boolean = true): List<FileSystemEntry> {
        val children = dir.listFiles() ?: return emptyList()
        val collator = nameCollator
        return children
            .filter { !it.isHidden && it.extension.lowercase() != "transcript" }
            .map { f ->
                val isDir = f.isDirectory
                FileSystemEntry(f, isDir, if (classify) classify(f, isDir) else
                    if (isDir) EntryKind.FOLDER else EntryKind.FILE)
            }
            .sortedWith(compareByDescending<FileSystemEntry> { it.isDirectory }
                .thenComparator { a, b -> collator.compare(a.name, b.name) })
    }

    /** Resolve the render kind by inspecting the file system — once, at list time. */
    fun classify(f: File, isDirectory: Boolean): EntryKind = when {
        isDirectory && BookFolder.isBookFolder(f) -> EntryKind.BOOK_FOLDER
        isDirectory && ChapteredFolder.isChaptered(f) -> EntryKind.CHAPTERED
        isDirectory -> EntryKind.FOLDER
        f.extension.lowercase() == "radio" -> EntryKind.RADIO
        BookChunker.isBookExtension(f.name) -> EntryKind.RAW_BOOK
        else -> EntryKind.FILE
    }

    /** Recursive size of all regular files under [dir], in bytes. */
    fun directorySizeBytes(dir: File): Long {
        var total = 0L
        dir.walkTopDown().forEach { f ->
            if (f.isFile && !f.isHidden && f.extension.lowercase() != "transcript") {
                total += f.length()
            }
        }
        return total
    }

    fun freeBytes(dir: File): Long = try {
        val stat = StatFs(dir.absolutePath)
        stat.availableBytes
    } catch (_: Exception) {
        0L
    }
}

/** Determines the next/previous playable file within the same folder. */
object FolderPlaybackQueue {
    private fun isAudio(f: File) = f.extension.lowercase() in AUDIO_EXTENSIONS

    private fun audioFiles(dir: File): List<File> =
        FileSystemService.listDirectory(dir, classify = false)
            .filter { !it.isDirectory && isAudio(it.file) }
            .map { it.file }

    fun next(current: File): File? {
        val files = audioFiles(current.parentFile ?: return null)
        val idx = files.indexOfFirst { it.absolutePath == current.absolutePath }
        return if (idx >= 0 && idx + 1 < files.size) files[idx + 1] else null
    }

    fun previous(current: File): File? {
        val files = audioFiles(current.parentFile ?: return null)
        val idx = files.indexOfFirst { it.absolutePath == current.absolutePath }
        return if (idx > 0) files[idx - 1] else null
    }
}
