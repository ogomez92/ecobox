package com.oriolgomez.ecobox.fs

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.documentfile.provider.DocumentFile
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.chaptered.ChapteredFolder
import com.oriolgomez.ecobox.model.AUDIO_EXTENSIONS
import com.oriolgomez.ecobox.model.MediaMetadata
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.util.zip.ZipInputStream
import kotlin.coroutines.coroutineContext

/** Imports user-selected files / ZIPs into the library. Mirrors iOS FileImportService. */
object FileImportService {

    data class Progress(val total: Int, val completed: Int, val currentFileName: String?) {
        val fraction: Double get() = if (total > 0) completed.toDouble() / total else 0.0
    }

    /** Imports content:// URIs into [destDir], extracting ZIPs. */
    suspend fun importUris(
        context: Context,
        uris: List<Uri>,
        destDir: File,
        onProgress: ((Progress) -> Unit)? = null
    ) = withContext(Dispatchers.IO) {
        if (uris.isEmpty()) return@withContext
        val created = ArrayList<File>()
        try {
            val total = uris.size
            uris.forEachIndexed { index, uri ->
                coroutineContext.ensureActive()
                val name = displayName(context, uri)
                onProgress?.invoke(Progress(total, index, name))
                if (name.lowercase().endsWith(".zip")) {
                    val target = uniqueDestination(File(destDir, name.removeSuffix(".zip").removeSuffix(".ZIP")))
                    target.mkdirs()
                    created.add(target)
                    context.contentResolver.openInputStream(uri)?.use { extractZip(it, target) }
                    collapseWrapperFolder(target)
                    recordMetadataForTree(target)
                } else {
                    val dest = uniqueDestination(File(destDir, name))
                    context.contentResolver.openInputStream(uri)?.use { input ->
                        dest.outputStream().use { out -> input.copyTo(out, 64 * 1024) }
                    }
                    created.add(dest)
                    maybeStoreInitialMetadata(dest)
                }
                onProgress?.invoke(Progress(total, index + 1, null))
            }
            ServiceLocator.notifyLibraryChanged()
        } catch (e: Throwable) {
            // Roll back created items on cancellation / error.
            created.reversed().forEach { it.deleteRecursively() }
            throw e
        }
    }

    /**
     * Imports a folder picked via SAF `OpenDocumentTree`, reconstructing its subdirectory
     * structure under [destDir]. Mirrors iOS folder import, which preserves the full tree
     * (including DAISY navigation/SMIL/sidecar files), so DAISY books import in one step
     * instead of requiring the user to zip them first.
     */
    suspend fun importTree(
        context: Context,
        treeUri: Uri,
        destDir: File,
        onProgress: ((Progress) -> Unit)? = null
    ) = withContext(Dispatchers.IO) {
        val root = DocumentFile.fromTreeUri(context, treeUri) ?: return@withContext
        val rootName = (root.name ?: "folder").replace('/', '_').ifBlank { "folder" }
        val targetRoot = uniqueDestination(File(destDir, rootName))
        targetRoot.mkdirs()
        try {
            // Collect (source doc, destination file) pairs, recreating directories as we walk.
            val jobs = ArrayList<Pair<DocumentFile, File>>()
            fun walk(doc: DocumentFile, dest: File) {
                doc.listFiles().forEach { child ->
                    val name = child.name ?: return@forEach
                    val childDest = File(dest, name)
                    if (child.isDirectory) {
                        childDest.mkdirs()
                        walk(child, childDest)
                    } else {
                        jobs.add(child to childDest)
                    }
                }
            }
            walk(root, targetRoot)
            val total = jobs.size
            jobs.forEachIndexed { i, (src, dest) ->
                coroutineContext.ensureActive()
                onProgress?.invoke(Progress(total, i, dest.name))
                dest.parentFile?.mkdirs()
                context.contentResolver.openInputStream(src.uri)?.use { input ->
                    dest.outputStream().use { out -> input.copyTo(out, 64 * 1024) }
                }
                onProgress?.invoke(Progress(total, i + 1, null))
            }
            recordMetadataForTree(targetRoot)
            ServiceLocator.notifyLibraryChanged()
        } catch (e: Throwable) {
            targetRoot.deleteRecursively()
            throw e
        }
    }

    /** Imports plain files already on disk (incoming share directory). */
    suspend fun importFiles(files: List<File>, destDir: File) = withContext(Dispatchers.IO) {
        for (f in files) {
            if (!f.exists()) continue
            if (f.extension.equals("zip", true)) {
                val target = uniqueDestination(File(destDir, f.nameWithoutExtension))
                target.mkdirs()
                extractZipFile(f, target)
                collapseWrapperFolder(target)
                recordMetadataForTree(target)
            } else {
                val dest = uniqueDestination(File(destDir, f.name))
                f.copyTo(dest, overwrite = false)
                maybeStoreInitialMetadata(dest)
            }
        }
        ServiceLocator.notifyLibraryChanged()
    }

    private fun displayName(context: Context, uri: Uri): String {
        var name: String? = null
        context.contentResolver.query(uri, null, null, null, null)?.use { c ->
            val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
            if (idx >= 0 && c.moveToFirst()) name = c.getString(idx)
        }
        return name ?: uri.lastPathSegment?.substringAfterLast('/') ?: "import_${System.currentTimeMillis()}"
    }

    fun uniqueDestination(url: File): File {
        if (!url.exists()) return url
        val parent = url.parentFile ?: return url
        val base = url.nameWithoutExtension
        val ext = url.extension
        var i = 1
        while (true) {
            val candidate = if (ext.isEmpty()) File(parent, "$base ($i)")
            else File(parent, "$base ($i).$ext")
            if (!candidate.exists()) return candidate
            i++
        }
    }

    /** Extracts a zip stream into [target] (spooled to a temp file so it can be retried). */
    fun extractZip(input: java.io.InputStream, target: File) {
        val spool = File(ServiceLocator.appContext.cacheDir, "spool_" + java.util.UUID.randomUUID() + ".zip")
        try {
            spool.outputStream().use { input.copyTo(it, 64 * 1024) }
            extractZipFile(spool, target)
        } finally {
            spool.delete()
        }
    }

    /**
     * Most audiobook zips ("Title.zip") hold a single top-level "Title/" folder. Extracting
     * into a folder named after the zip then yields "Title/Title/<files>": an outer folder
     * with nothing in it but another folder. Hoist the inner folder's contents up so the
     * files land directly in [folder]. Also drops `__MACOSX` / `.DS_Store` junk. Port of
     * iOS `collapseWrapperFolder`.
     */
    fun collapseWrapperFolder(folder: File) {
        val junk = setOf("__MACOSX", ".DS_Store")
        // Loop so "Title/Title/Title/<files>" collapses too; bounded for safety.
        repeat(8) {
            val all = folder.listFiles() ?: return
            all.filter { it.name in junk }.forEach { it.deleteRecursively() }
            val contents = all.filter { it.name !in junk }
            val inner = contents.singleOrNull() ?: return
            if (!inner.isDirectory) return
            // Rename first so a child with the same name as the wrapper can't collide.
            val staging = File(folder, ".unwrap-" + java.util.UUID.randomUUID())
            if (!inner.renameTo(staging)) return
            val children = staging.listFiles().orEmpty()
            for (child in children) {
                if (!child.renameTo(File(folder, child.name))) {
                    // Leave whatever is left reachable under its original name rather than hidden.
                    staging.renameTo(inner)
                    return
                }
            }
            staging.delete()
        }
    }

    /** UTF-8 names first; archives from Windows tools often use CP437 instead. */
    fun extractZipFile(zip: File, target: File) {
        try {
            zip.inputStream().buffered().use { extractZipBytes(it, target, Charsets.UTF_8) }
        } catch (e: IllegalArgumentException) {
            target.listFiles()?.forEach { it.deleteRecursively() }
            zip.inputStream().buffered().use {
                extractZipBytes(it, target, java.nio.charset.Charset.forName("IBM437"))
            }
        }
    }

    private fun extractZipBytes(input: java.io.InputStream, target: File, charset: java.nio.charset.Charset) {
        ZipInputStream(input, charset).use { zis ->
            var entry = zis.nextEntry
            val canonicalTarget = target.canonicalPath + File.separator
            while (entry != null) {
                val name = entry.name
                val outFile = File(target, name)
                val skip = name.startsWith("__MACOSX/") || name.substringAfterLast('/').startsWith("._")
                // Zip-slip guard.
                if (skip || !(outFile.canonicalPath + File.separator).startsWith(canonicalTarget)) {
                    entry = zis.nextEntry
                    continue
                }
                if (entry.isDirectory) {
                    outFile.mkdirs()
                } else {
                    outFile.parentFile?.mkdirs()
                    outFile.outputStream().use { zis.copyTo(it, 64 * 1024) }
                }
                zis.closeEntry()
                entry = zis.nextEntry
            }
        }
    }

    /**
     * Imports a folder downloaded from the remote server as a zip, like iOS: the server
     * may wrap the contents in a top-level `<folder>/` — a single top-level directory is
     * moved in as-is; flat contents go into a container named [folderName].
     */
    suspend fun importDownloadedFolderZip(zip: File, folderName: String, destDir: File) =
        withContext(Dispatchers.IO) {
            val tmp = File(ServiceLocator.appContext.cacheDir, "unzip_" + java.util.UUID.randomUUID())
            try {
                tmp.mkdirs()
                extractZipFile(zip, tmp)
                val contents = tmp.listFiles()?.filter { !it.isHidden }.orEmpty()
                val result = if (contents.size == 1 && contents[0].isDirectory) {
                    val dest = uniqueDestination(File(destDir, contents[0].name))
                    if (!contents[0].renameTo(dest)) {
                        contents[0].copyRecursively(dest, overwrite = false)
                    }
                    dest
                } else {
                    val dest = uniqueDestination(File(destDir, folderName))
                    dest.mkdirs()
                    contents.forEach { item ->
                        val to = File(dest, item.name)
                        if (!item.renameTo(to)) item.copyRecursively(to, overwrite = false)
                    }
                    dest
                }
                recordMetadataForTree(result)
                result
            } finally {
                tmp.deleteRecursively()
            }
        }

    private suspend fun recordMetadataForTree(dir: File) {
        dir.walkTopDown().forEach { f ->
            if (f.isFile && f.extension.lowercase() in AUDIO_EXTENSIONS) {
                maybeStoreInitialMetadata(f)
            }
        }
    }

    suspend fun maybeStoreInitialMetadata(file: File) {
        if (file.extension.lowercase() !in AUDIO_EXTENSIONS) return
        val existing = ServiceLocator.metadataRepo.getMetadata(file.absolutePath)
        if (existing != null) return
        val duration = ChapteredFolder.audioDuration(file)
        ServiceLocator.metadataRepo.upsertMetadata(
            MediaMetadata(
                path = file.absolutePath,
                lastPlayedPosition = 0.0,
                duration = if (duration > 0) duration else null,
                isFavorite = false
            )
        )
    }
}
