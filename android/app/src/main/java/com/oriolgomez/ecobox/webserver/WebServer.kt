package com.oriolgomez.ecobox.webserver

import com.google.gson.Gson
import com.oriolgomez.ecobox.ServiceLocator
import fi.iki.elonen.NanoHTTPD
import fi.iki.elonen.NanoHTTPD.IHTTPSession
import fi.iki.elonen.NanoHTTPD.Method
import fi.iki.elonen.NanoHTTPD.Response
import java.io.File
import java.io.FileInputStream
import java.net.NetworkInterface
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Embedded HTTP server letting a desktop browser upload/download media.
 * Port of iOS WebServerManager (Hummingbird). Android cannot bind port 80
 * without root, so it uses 8080.
 */
class WebServer(private val port: Int = 8080) : NanoHTTPD(port) {

    private val gson = Gson()
    private val root: File get() = ServiceLocator.libraryRoot

    private fun safeResolve(rel: String): File? {
        val rootPath = root.canonicalPath
        val target = File(root, rel).canonicalFile
        // Separator-terminated prefix, so a sibling like "Library2" can't pass.
        return if (target.canonicalPath == rootPath || target.canonicalPath.startsWith(rootPath + File.separator))
            target else null
    }

    override fun serve(session: IHTTPSession): Response {
        return try {
            val uri = session.uri
            when {
                uri == "/" || uri == "/index.html" -> html()
                uri == "/api/files" -> listFiles(session)
                uri == "/api/files-recursive" -> listFilesRecursive(session)
                uri == "/api/download" -> downloadFile(session)
                uri == "/api/download-zip" -> downloadZip(session)
                uri == "/api/upload" && session.method == Method.POST -> upload(session)
                uri == "/api/upload/negotiate" && session.method == Method.POST -> negotiate(session)
                uri == "/api/upload-stream" && session.method == Method.POST -> uploadStream(session)
                else -> newFixedLengthResponse(Response.Status.NOT_FOUND, "text/plain", "Not found")
            }
        } catch (e: Exception) {
            newFixedLengthResponse(Response.Status.INTERNAL_ERROR, "text/plain", e.message ?: "error")
        }
    }

    /** NanoHTTPD already percent-decodes parameters; decoding again would turn "+" into " ". */
    private fun param(session: IHTTPSession, name: String): String =
        session.parameters[name]?.firstOrNull() ?: ""

    private fun listFiles(session: IHTTPSession): Response {
        val rel = param(session, "path")
        val dir = safeResolve(rel) ?: return forbidden()
        if (!dir.exists()) return newFixedLengthResponse(Response.Status.NOT_FOUND, "application/json", "{}")
        if (!dir.isDirectory) return newFixedLengthResponse(Response.Status.INTERNAL_ERROR, "application/json", "{}")
        val collator = com.oriolgomez.ecobox.fs.FileSystemService.nameCollator
        val items = (dir.listFiles() ?: emptyArray())
            .filter { !it.isHidden && it.extension.lowercase() != "transcript" }
            .sortedWith(compareByDescending<File> { it.isDirectory }
                .thenComparator { a, b -> collator.compare(a.name, b.name) })
            .map { f ->
                val relPath = f.canonicalPath.removePrefix(root.canonicalPath).trimStart('/')
                mapOf(
                    "name" to f.name,
                    "isDirectory" to f.isDirectory,
                    "path" to relPath,
                    "size" to if (f.isDirectory) dirSize(f) else f.length(),
                    "lastModified" to if (f.isDirectory) null else f.lastModified()
                ).filterValues { it != null }
            }
        val body = gson.toJson(mapOf("path" to rel, "items" to items))
        return newFixedLengthResponse(Response.Status.OK, "application/json", body)
    }

    /** iOS /api/files-recursive: every visible file under `path`; a missing folder is an empty list. */
    private fun listFilesRecursive(session: IHTTPSession): Response {
        val rel = param(session, "path")
        val dir = safeResolve(rel) ?: return forbidden()
        val files = if (!dir.isDirectory) emptyList() else
            dir.walkTopDown().onEnter { it == dir || !it.isHidden }
                .filter { it.isFile && !it.isHidden && it.extension.lowercase() != "transcript" }
                .map { f ->
                    mapOf(
                        "path" to relativePath(f),
                        "size" to f.length(),
                        "lastModified" to f.lastModified()
                    )
                }.toList()
        return newFixedLengthResponse(Response.Status.OK, "application/json",
            gson.toJson(mapOf("path" to rel, "files" to files)))
    }

    private fun relativePath(f: File): String =
        f.canonicalPath.removePrefix(root.canonicalPath).trimStart('/', '\\').replace('\\', '/')

    private fun dirSize(dir: File): Long =
        dir.walkTopDown().onEnter { it == dir || !it.isHidden }
            .filter { it.isFile && !it.isHidden && it.extension.lowercase() != "transcript" }
            .sumOf { it.length() }

    private fun downloadFile(session: IHTTPSession): Response {
        val rel = param(session, "path")
        if (rel.isEmpty()) return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "missing path")
        val file = safeResolve(rel) ?: return forbidden()
        if (!file.exists()) return newFixedLengthResponse(Response.Status.NOT_FOUND, "text/plain", "not found")
        if (file.isDirectory) return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "is dir")
        val resp = newFixedLengthResponse(
            Response.Status.OK, "application/octet-stream",
            FileInputStream(file), file.length()
        )
        resp.addHeader("Content-Disposition", "attachment; filename=\"${file.name}\"")
        return resp
    }

    private fun downloadZip(session: IHTTPSession): Response {
        val rel = param(session, "path")
        val dir = safeResolve(rel) ?: return forbidden()
        if (!dir.exists()) return newFixedLengthResponse(Response.Status.NOT_FOUND, "text/plain", "not found")
        val zipDir = File(ServiceLocator.appContext.cacheDir, "ecobox_zips").apply { mkdirs() }
        val zipName = (dir.name.ifEmpty { "media" }) + ".zip"
        val zipFile = File(zipDir, "${java.util.UUID.randomUUID()}_$zipName")
        // Like iOS: everything under a top-level "<Folder>/", directory entries included.
        val top = dir.name.ifEmpty { "media" }
        ZipOutputStream(zipFile.outputStream()).use { zos ->
            zos.setLevel(0)
            dir.walkTopDown().onEnter { it == dir || !it.isHidden }.forEach { f ->
                if (f.isHidden && f != dir) return@forEach
                val rel = f.canonicalPath.removePrefix(dir.canonicalPath).trimStart('/')
                if (f.isDirectory) {
                    zos.putNextEntry(ZipEntry(if (rel.isEmpty()) "$top/" else "$top/$rel/"))
                    zos.closeEntry()
                } else if (f.isFile) {
                    zos.putNextEntry(ZipEntry("$top/$rel"))
                    f.inputStream().use { it.copyTo(zos) }
                    zos.closeEntry()
                }
            }
        }
        // Delete the temp zip as soon as its stream is closed (after sending), like iOS's
        // per-download cleanup — not only in bulk on stop().
        val resp = newFixedLengthResponse(
            Response.Status.OK, "application/zip",
            object : FileInputStream(zipFile) {
                override fun close() { super.close(); zipFile.delete() }
            },
            zipFile.length()
        )
        resp.addHeader("Content-Disposition", "attachment; filename=\"$zipName\"")
        return resp
    }

    private fun upload(session: IHTTPSession): Response {
        val rel = param(session, "path")
        val files = HashMap<String, String>()
        session.parseBody(files)
        val destDir = safeResolve(rel) ?: return forbidden()
        destDir.mkdirs()
        var count = 0
        for ((field, tmpPath) in files) {
            val original = session.parameters[field]?.firstOrNull() ?: "upload_$count"
            val tmp = File(tmpPath)
            var dest = File(destDir, original)
            var i = 1
            while (dest.exists()) {
                dest = File(destDir, "${File(original).nameWithoutExtension} $i" +
                    (File(original).extension.let { if (it.isEmpty()) "" else ".$it" }))
                i++
            }
            tmp.copyTo(dest, overwrite = false)
            count++
        }
        ServiceLocator.notifyLibraryChanged()
        return newFixedLengthResponse(Response.Status.OK, "application/json", "{\"uploaded\":$count}")
    }

    // --- Upload negotiation (skip-unchanged + sync-delete). Mirrors iOS
    // /api/upload/negotiate: compares the client's manifest against existing files by
    // size; copy mode skips any existing file, sync mode re-uploads only on size change
    // and (for folder uploads) deletes server files no longer present. ---
    private data class NegFile(val path: String = "", val size: Long = 0, val lastModified: Long = 0)
    private data class NegReq(
        val rootPath: String = "", val mode: String = "copy",
        val files: List<NegFile> = emptyList(), val isFolder: Boolean = false
    )

    private fun negotiate(session: IHTTPSession): Response {
        val map = HashMap<String, String>()
        session.parseBody(map) // JSON body lands in map["postData"] (text content)
        val json = map["postData"]
            ?: return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "missing body")
        val req = try { gson.fromJson(json, NegReq::class.java) } catch (_: Exception) { null }
            ?: return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "bad json")
        val rootDir = safeResolve(req.rootPath) ?: return forbidden()

        val existing = listRecursive(rootDir) // server-relative path -> size
        val toUpload = ArrayList<String>()
        val deleted = ArrayList<String>()
        val clientPaths = HashSet<String>()

        for (f in req.files) {
            val full = if (req.rootPath.isEmpty()) f.path else "${req.rootPath}/${f.path}"
            clientPaths.add(full)
            val existingSize = existing[full]
            when {
                existingSize == null -> toUpload.add(f.path)        // new file
                req.mode == "copy" -> {}                            // exists -> skip
                existingSize != f.size -> toUpload.add(f.path)      // sync: changed
                // sync + identical -> skip
            }
        }

        // Sync + whole-folder upload: delete server files no longer present in the
        // client's set (scoped to the uploaded folder, exactly like iOS).
        if (req.mode == "sync" && req.isFolder && rootDir.exists()) {
            for ((path, _) in existing) {
                if (!clientPaths.contains(path)) {
                    safeResolve(path)?.delete()
                    deleted.add(path)
                }
            }
            removeEmptyDirs(rootDir)
        }
        ServiceLocator.notifyLibraryChanged()
        val body = gson.toJson(mapOf("upload" to toUpload, "deleted" to deleted))
        return newFixedLengthResponse(Response.Status.OK, "application/json", body)
    }

    /**
     * iOS /api/upload-stream: the request body is the file's raw bytes (the web page sends
     * `xhr.send(file)`), streamed straight to disk. Multipart bodies from older pages are
     * still accepted. Bytes go to a hidden `.part` file first, so an interrupted upload never
     * leaves a truncated file that copy mode would later treat as already present.
     */
    private fun uploadStream(session: IHTTPSession): Response {
        val fullPath = param(session, "path")
        if (fullPath.isEmpty())
            return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "missing path")
        val mode = param(session, "mode").ifEmpty { "copy" }
        val lastModified = param(session, "lastModified").toLongOrNull()
        val dest0 = safeResolve(fullPath) ?: return forbidden()
        if (dest0.canonicalPath == root.canonicalPath || dest0.isDirectory)
            return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "not a file path")
        val parent = dest0.parentFile ?: return forbidden()
        parent.mkdirs()
        val part = File(parent, ".${dest0.name}.${java.util.UUID.randomUUID()}.part")
        try {
            val contentType = session.headers["content-type"].orEmpty()
            if (contentType.startsWith("multipart/form-data", ignoreCase = true)) {
                val files = HashMap<String, String>()
                session.parseBody(files)
                val tmpPath = files.values.firstOrNull()
                    ?: return newFixedLengthResponse(Response.Status.BAD_REQUEST, "text/plain", "no file")
                File(tmpPath).copyTo(part, overwrite = true)
            } else {
                val length = session.headers["content-length"]?.trim()?.toLongOrNull()
                    ?: return newFixedLengthResponse(Response.Status.LENGTH_REQUIRED, "text/plain", "length required")
                val input = session.inputStream
                part.outputStream().buffered(256 * 1024).use { out ->
                    val buf = ByteArray(256 * 1024)
                    var remaining = length
                    while (remaining > 0) {
                        val n = input.read(buf, 0, minOf(buf.size.toLong(), remaining).toInt())
                        if (n < 0) throw java.io.EOFException("upload ended early")
                        out.write(buf, 0, n)
                        remaining -= n
                    }
                }
            }
            var dest = dest0
            if (dest0.exists()) {
                // Copy never replaces (unique name); sync replaces.
                if (mode == "copy") dest = uniqueDest(dest0) else dest0.delete()
            }
            if (!part.renameTo(dest)) {
                part.copyTo(dest, overwrite = true)
                part.delete()
            }
            lastModified?.let { runCatching { dest.setLastModified(it) } }
        } finally {
            if (part.exists()) part.delete()
        }
        ServiceLocator.notifyLibraryChanged()
        return newFixedLengthResponse(Response.Status.OK, "application/json", "{\"ok\":true}")
    }

    private fun uniqueDest(file: File): File {
        if (!file.exists()) return file
        val parent = file.parentFile ?: return file
        val base = file.nameWithoutExtension
        val ext = file.extension.let { if (it.isEmpty()) "" else ".$it" }
        var i = 1
        while (true) {
            val c = File(parent, "$base $i$ext")
            if (!c.exists()) return c
            i++
        }
    }

    /** Recursive map of server-relative path -> size for files under [dir]. */
    private fun listRecursive(dir: File): Map<String, Long> {
        val out = HashMap<String, Long>()
        if (!dir.exists()) return out
        // Hidden folders are skipped entirely (iOS .skipsHiddenFiles), so a sync never
        // deletes files inside them.
        dir.walkTopDown().onEnter { it == dir || !it.isHidden }
            .filter { it.isFile && !it.isHidden && it.extension.lowercase() != "transcript" }
            .forEach { f ->
                out[relativePath(f)] = f.length()
            }
        return out
    }

    /** Deepest-first removal of directories left empty after a sync delete. */
    private fun removeEmptyDirs(dir: File, uploadRoot: File = dir) {
        dir.listFiles()?.forEach { if (it.isDirectory && !it.isHidden) removeEmptyDirs(it, uploadRoot) }
        // Never the upload root or the library root; hidden files don't keep a folder alive.
        if (dir.canonicalPath != root.canonicalPath && dir.canonicalPath != uploadRoot.canonicalPath &&
            dir.listFiles()?.none { !it.isHidden } == true) {
            dir.deleteRecursively()
        }
    }

    private fun forbidden() =
        newFixedLengthResponse(Response.Status.FORBIDDEN, "text/plain", "Forbidden")

    /** The iOS web page (assets/web/index.html), localized to the app's language. */
    private fun html(): Response {
        val page = webPage.replace("{{APP_LANGUAGE}}", appLanguage())
        val resp = newFixedLengthResponse(Response.Status.OK, "text/html; charset=utf-8", page)
        resp.addHeader("Cache-Control", "no-cache")
        return resp
    }

    private val webPage: String by lazy {
        ServiceLocator.appContext.assets.open("web/index.html").bufferedReader().use { it.readText() }
    }

    /** The language the app's own UI resolves to (the page has the same five). */
    private fun appLanguage(): String {
        val supported = arrayOf("en", "es", "fr", "pl", "el")
        val locales = ServiceLocator.appContext.resources.configuration.locales
        val lang = locales.getFirstMatch(supported)?.language ?: "en"
        return if (lang in supported) lang else "en"
    }

    companion object {
        fun ipAddresses(): List<String> {
            val out = ArrayList<String>()
            try {
                for (intf in NetworkInterface.getNetworkInterfaces()) {
                    for (addr in intf.inetAddresses) {
                        if (!addr.isLoopbackAddress && addr is java.net.Inet4Address) {
                            addr.hostAddress?.let { out.add(it) }
                        }
                    }
                }
            } catch (_: Exception) {
            }
            return out.sortedWith(compareByDescending<String> { it.startsWith("100.") }.thenBy { it })
        }
    }
}

/** Lifecycle manager for the embedded web server. */
class WebServerManager {
    private var server: WebServer? = null
    var isRunning: Boolean = false
        private set
    var serverUrl: String? = null
        private set

    fun start(): Boolean {
        if (isRunning) return true
        return try {
            val s = WebServer(8080)
            s.start(NanoHTTPD.SOCKET_READ_TIMEOUT, false)
            server = s
            isRunning = true
            val ip = WebServer.ipAddresses().firstOrNull() ?: "localhost"
            serverUrl = "http://$ip:8080"
            true
        } catch (_: Exception) {
            false
        }
    }

    fun stop() {
        server?.stop()
        server = null
        isRunning = false
        serverUrl = null
        File(ServiceLocator.appContext.cacheDir, "ecobox_zips").deleteRecursively()
    }
}
