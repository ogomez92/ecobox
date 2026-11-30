package com.oriolgomez.ecobox.backup

import com.google.gson.Gson
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.data.ChapteredMetadataEntity
import com.oriolgomez.ecobox.model.MediaMetadata
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Local backup of audio files + listening metadata to a shared Backup folder.
 * Replaces the iOS iCloud backup with on-device shared storage that can be
 * copied off the device.
 */
class BackupService {

    private val gson = Gson()

    private val _isWorking = MutableStateFlow(false)
    val isWorking: StateFlow<Boolean> = _isWorking

    private val _progress = MutableStateFlow("")
    val progress: StateFlow<String> = _progress

    private val _fraction = MutableStateFlow(0.0)
    val fraction: StateFlow<Double> = _fraction

    private val _lastBackup = MutableStateFlow<Long?>(null)
    val lastBackup: StateFlow<Long?> = _lastBackup

    private val backupRoot: File
        get() = File(ServiceLocator.appContext.getExternalFilesDir(null), "Backup")
    private val filesDir get() = File(backupRoot, "files")
    private val manifestFile get() = File(backupRoot, "metadata.json")

    private data class MetadataBackup(
        val files: List<MediaMetadata>,
        val createdAt: Long,
        // Nullable so older manifests (without this field) restore cleanly.
        val chaptered: List<ChapteredMetadataEntity>? = null,
        /** TTS book reading positions + bookmarks (nullable for older manifests). */
        val books: List<com.oriolgomez.ecobox.data.BookMetadataEntity>? = null
    )

    fun refreshLastBackupDate() {
        _lastBackup.value = if (manifestFile.exists()) manifestFile.lastModified() else null
    }

    suspend fun backup() = withContext(Dispatchers.IO) {
        if (_isWorking.value) return@withContext
        _isWorking.value = true
        _progress.value = ServiceLocator.appContext.getString(
            com.oriolgomez.ecobox.R.string.preparing
        )
        _fraction.value = 0.0
        try {
            filesDir.mkdirs()
            val library = ServiceLocator.libraryRoot
            val libFiles = library.walkTopDown().filter { it.isFile }.toList()
            libFiles.forEachIndexed { i, f ->
                val rel = f.canonicalPath.removePrefix(library.canonicalPath).trimStart('/')
                _progress.value = f.name
                val dest = File(filesDir, rel)
                dest.parentFile?.mkdirs()
                // Re-copy when new, size-changed, or edited since last backup (mtime) — the
                // old size-only check missed same-size edits.
                if (!dest.exists() || dest.length() != f.length() ||
                    dest.lastModified() < f.lastModified()) {
                    f.copyTo(dest, overwrite = true)
                }
                _fraction.value = (i + 1).toDouble() / libFiles.size.coerceAtLeast(1)
            }
            // Prune backup files whose source is gone (orphan cleanup, like iOS).
            val liveRel = libFiles.map {
                it.canonicalPath.removePrefix(library.canonicalPath).trimStart('/')
            }.toHashSet()
            filesDir.walkTopDown().filter { it.isFile }.forEach { bf ->
                val rel = bf.canonicalPath.removePrefix(filesDir.canonicalPath).trimStart('/')
                if (rel !in liveRel) bf.delete()
            }
            // Metadata (per-file + chaptered-folder records, like iOS backs up both)
            val all = ServiceLocator.metadataRepo.getAll()
            val chaptered = ServiceLocator.metadataRepo.getAllChaptered()
            val books = ServiceLocator.metadataRepo.getAllBooks()
            manifestFile.writeText(
                gson.toJson(MetadataBackup(all, System.currentTimeMillis(), chaptered, books))
            )
            _lastBackup.value = manifestFile.lastModified()
            _progress.value = ServiceLocator.appContext.getString(R.string.backup_complete)
        } catch (e: Exception) {
            _progress.value = e.localizedMessage ?: "error"
        } finally {
            _isWorking.value = false
        }
    }

    suspend fun restore() = withContext(Dispatchers.IO) {
        if (_isWorking.value) return@withContext
        _isWorking.value = true
        _fraction.value = 0.0
        try {
            if (!manifestFile.exists()) {
                _progress.value = ServiceLocator.appContext.getString(R.string.no_backup_found)
                return@withContext
            }
            val library = ServiceLocator.libraryRoot
            val files = filesDir.walkTopDown().filter { it.isFile }.toList()
            files.forEachIndexed { i, f ->
                val rel = f.canonicalPath.removePrefix(filesDir.canonicalPath).trimStart('/')
                _progress.value = f.name
                val dest = File(library, rel)
                if (!dest.exists()) {
                    dest.parentFile?.mkdirs()
                    f.copyTo(dest, overwrite = false)
                }
                _fraction.value = (i + 1).toDouble() / files.size.coerceAtLeast(1)
            }
            val backup = gson.fromJson(manifestFile.readText(), MetadataBackup::class.java)
            backup.files.forEach { m ->
                val existing = ServiceLocator.metadataRepo.getMetadata(m.path)
                if (existing == null || existing.updatedAt < m.updatedAt) {
                    ServiceLocator.metadataRepo.upsertMetadata(m, replaceBookmarks = true)
                }
            }
            (backup.chaptered ?: emptyList()).forEach { e ->
                ServiceLocator.metadataRepo.restoreChaptered(e)
            }
            (backup.books ?: emptyList()).forEach { e ->
                ServiceLocator.metadataRepo.restoreBook(e)
            }
            ServiceLocator.notifyLibraryChanged()
            _progress.value = ServiceLocator.appContext.getString(R.string.ok)
        } catch (e: Exception) {
            _progress.value = e.localizedMessage ?: "error"
        } finally {
            _isWorking.value = false
        }
    }

    suspend fun deleteBackup() = withContext(Dispatchers.IO) {
        if (_isWorking.value) return@withContext
        _isWorking.value = true
        try {
            backupRoot.deleteRecursively()
            _lastBackup.value = null
            _progress.value = ServiceLocator.appContext.getString(R.string.backup_deleted)
        } finally {
            _isWorking.value = false
        }
    }
}
