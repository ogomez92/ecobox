package com.oriolgomez.ecobox.books

import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.util.Announcer
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone

/**
 * Drives on-device book conversion for the local library: auto-converts raw book files
 * (`.epub` / `.docx` / `.txt`) when they appear, and backs the manual "Convert to book"
 * action. After each conversion it fires the library-changed event so the explorer
 * refreshes (the raw file becomes a book folder).
 *
 * Auto-conversion is attempted at most once per file per process (`attempted`) so a
 * persistently-failing file doesn't loop; the manual action bypasses that guard.
 */
object BookConversionCoordinator {
    private val _inProgress = MutableStateFlow<Set<String>>(emptySet())
    /** Canonical paths of files currently converting (drives per-row spinners). */
    val inProgress: StateFlow<Set<String>> = _inProgress

    private val attempted = HashSet<String>()

    private fun key(file: File): String = try { file.canonicalPath } catch (_: Exception) { file.absolutePath }

    fun isConverting(file: File): Boolean = key(file) in _inProgress.value

    /**
     * Auto-convert a raw book if it isn't already a book folder and hasn't been tried.
     * PDFs are excluded: their language can't be read from metadata and OCR may be
     * involved, so they wait for an explicit, language-picked conversion.
     *
     * Only runs when the user opted in (Settings → Books, off by default), because a
     * successful conversion deletes the original file. Returns true when a conversion was
     * actually started, so callers can show one-time notices.
     */
    @Synchronized
    fun autoConvertIfNeeded(file: File): Boolean {
        if (!ServiceLocator.prefs.autoConvertBooks) return false
        if (!BookChunker.isBookExtension(file.name)) return false
        if (file.extension.equals("pdf", ignoreCase = true)) return false
        if (BookFolder.isBookFolder(File(file.parentFile, file.nameWithoutExtension))) return false
        val k = key(file)
        if (k in attempted || k in _inProgress.value) return false
        attempted.add(k)
        convert(file)
        return true
    }

    /**
     * Convert a raw book file now. [language] (2-letter code) overrides the
     * detected/metadata language; null means detect automatically.
     */
    @Synchronized
    fun convert(file: File, language: String? = null) {
        val k = key(file)
        if (k in _inProgress.value) return
        _inProgress.value = _inProgress.value + k
        val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.US)
            .apply { timeZone = TimeZone.getTimeZone("UTC") }.format(Date())
        ServiceLocator.appScope.launch {
            val result = BookImportService(ServiceLocator.appContext).convert(file, iso, language)
            synchronized(this@BookConversionCoordinator) {
                _inProgress.value = _inProgress.value - k
            }
            val ctx = ServiceLocator.appContext
            val name = file.nameWithoutExtension
            Announcer.announce(
                if (result.status == BookImportService.ConvertResult.Status.FAILED)
                    ctx.getString(R.string.book_convert_failed_announce, name)
                else ctx.getString(R.string.book_ready_announce, name)
            )
            ServiceLocator.notifyLibraryChanged()
        }
    }
}
