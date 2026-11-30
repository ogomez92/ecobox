package com.oriolgomez.ecobox.remote

import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import com.oriolgomez.ecobox.books.BookBookmark
import com.oriolgomez.ecobox.books.BookContent
import com.oriolgomez.ecobox.books.BookFolder
import com.oriolgomez.ecobox.recent.RecentKind
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Cookie
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import java.io.File
import java.io.IOException
import java.lang.reflect.Type
import java.math.BigDecimal
import java.util.concurrent.TimeUnit
import kotlin.coroutines.coroutineContext
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * HTTP client for an Ecobox (ecobox-web) server — the Android port of iOS
 * `RemoteAPIClient`, request for request:
 *
 *  - every call carries `Accept: application/json` and, when there's a password,
 *    HTTP Basic auth (default user "ecobox" if the username is blank — the server
 *    checks only the password);
 *  - `Content-Type: application/json` only when there is a body; DELETEs that the
 *    server reads from the query string send no body;
 *  - query values go through OkHttp's form-safe encoder, which escapes a literal
 *    `+` as `%2B` (the server decodes `+` as a space);
 *  - each instance owns a private in-memory cookie jar so the `unlocked` session
 *    cookie is isolated and forgotten when the process dies. Callers share one
 *    instance per signed-in session ([RemoteServerStore.client]).
 *
 * Calls are cancellable: a cancelled coroutine cancels the underlying OkHttp call.
 */
class RemoteApiClient(
    private val config: RemoteServerConfig,
    password: String?
) {
    private val gson = Gson()
    private val jsonMedia = "application/json".toMediaType()

    private val authHeader: String? =
        RemoteServerConfig.effectiveUsername(config.username, password)?.let { user ->
            val token = java.util.Base64.getEncoder()
                .encodeToString("$user:${password ?: ""}".toByteArray(Charsets.UTF_8))
            "Basic $token"
        }

    private val cookieJar = object : CookieJar {
        private val store = mutableListOf<Cookie>()
        override fun saveFromResponse(url: HttpUrl, cookies: List<Cookie>) {
            synchronized(store) {
                cookies.forEach { c ->
                    store.removeAll { it.name == c.name && it.domain == c.domain && it.path == c.path }
                    // A cookie set already-expired (server-side delete) just clears it.
                    if (c.expiresAt > System.currentTimeMillis()) store.add(c)
                }
            }
        }
        override fun loadForRequest(url: HttpUrl): List<Cookie> =
            synchronized(store) { store.filter { it.matches(url) } }
        fun clearNamed(name: String) {
            synchronized(store) { store.removeAll { it.name == name } }
        }
    }

    private val http = OkHttpClient.Builder()
        .cookieJar(cookieJar)
        .connectTimeout(20, TimeUnit.SECONDS)
        .readTimeout(20, TimeUnit.SECONDS)
        .writeTimeout(20, TimeUnit.SECONDS)
        .build()

    /** Server-side conversion can run long (pandoc / OCR) before answering. */
    private val slowHttp = http.newBuilder().readTimeout(10, TimeUnit.MINUTES).build()

    val baseUrl: String get() = config.baseUrl

    private fun base(): HttpUrl =
        config.baseUrl.toHttpUrlOrNull() ?: throw RemoteApiException.BadResponse(-1)

    /** `<base>/<segments…>?<query>` with every value safely encoded. */
    private fun url(path: List<String>, query: Map<String, String> = emptyMap()): HttpUrl {
        val b = base().newBuilder()
        path.forEach { b.addPathSegment(it) }
        query.forEach { (k, v) -> b.addQueryParameter(k, v) }
        return b.build()
    }

    private fun api(vararg segments: String) = listOf("api", *segments)

    private fun request(url: HttpUrl, method: String, body: Any?, acceptJson: Boolean = true): Request {
        val b = Request.Builder().url(url)
        if (acceptJson) b.header("Accept", "application/json")
        authHeader?.let { b.header("Authorization", it) }
        val rb = body?.let { gson.toJson(it).toRequestBody(jsonMedia) }
        b.method(method, rb)
        return b.build()
    }

    private fun mapStatus(code: Int): RemoteApiException? = when {
        code in 200..299 -> null
        code == 401 -> RemoteApiException.Unauthorized()
        code == 403 -> RemoteApiException.Forbidden()
        code == 404 -> RemoteApiException.NotFound()
        else -> RemoteApiException.BadResponse(code)
    }

    /** Suspends on an OkHttp call; coroutine cancellation cancels the call. */
    private suspend fun Call.await(): Response = suspendCancellableCoroutine { cont ->
        cont.invokeOnCancellation { runCatching { cancel() } }
        enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                if (cont.isActive) cont.resumeWithException(e)
            }
            override fun onResponse(call: Call, response: Response) {
                if (cont.isActive) cont.resume(response) else response.close()
            }
        })
    }

    /** Performs a request and returns the raw body text of a 2xx answer. */
    private suspend fun perform(req: Request, client: OkHttpClient = http): String {
        val resp = try {
            client.newCall(req).await()
        } catch (e: IOException) {
            throw RemoteApiException.Network(e)
        }
        return resp.use { r ->
            mapStatus(r.code)?.let { throw it }
            try {
                withContext(Dispatchers.IO) { r.body?.string().orEmpty() }
            } catch (e: IOException) {
                throw RemoteApiException.Network(e)
            }
        }
    }

    /** Decodes a 2xx body; a malformed body surfaces as a network error, like iOS. */
    private fun <T> decode(body: String, type: Type): T = try {
        gson.fromJson<T>(body, type) ?: throw IllegalStateException("empty body")
    } catch (e: Exception) {
        throw RemoteApiException.Network(e)
    }

    private suspend inline fun <reified T> get(path: List<String>, query: Map<String, String> = emptyMap()): T =
        decode(perform(request(url(path, query), "GET", null)), object : TypeToken<T>() {}.type)

    private suspend inline fun <reified T> send(path: List<String>, method: String, body: Any): T =
        decode(perform(request(url(path), method, body)), object : TypeToken<T>() {}.type)

    /** For endpoints whose answer we don't use: status is checked, body ignored. */
    private suspend fun sendIgnoringBody(path: List<String>, method: String, body: Any?,
                                         query: Map<String, String> = emptyMap()) {
        perform(request(url(path, query), method, body))
    }

    /** Server timestamps (seconds) as exact, non-scientific query values ("12.5", not "1.25E1"). */
    private fun timeParam(t: Double): String = BigDecimal.valueOf(t).toPlainString()

    // --- Endpoints ---------------------------------------------------------

    /** Cheap call used as an auth probe; same response as the storage endpoint. */
    suspend fun ping(): RemoteStorage = storage()

    suspend fun storage(): RemoteStorage = get(api("storage"))

    suspend fun list(path: String): RemoteFilesResponse = get(api("files"), mapOf("path" to path))

    suspend fun getMetadata(path: String): RemoteServerMetadata? =
        get<RemoteServerMetadata>(api("media", "metadata"), mapOf("path" to path))

    /** PUT /api/media/metadata — the server overwrites every field, so send best-known values. */
    /** GET /api/search?path=&q= — recursive name search below [path] (never upward). */
    suspend fun search(path: String, query: String, limit: Int = 200): RemoteSearchResponse =
        get(api("search"), mapOf("path" to path, "q" to query, "limit" to limit.toString()))

    /**
     * POST /api/files { path, name } — create one folder inside [parentPath].
     * 409 means a sibling with that name exists; 400 means the name was rejected.
     */
    suspend fun createFolder(parentPath: String, name: String) =
        sendIgnoringBody(api("files"), "POST", CreateFolderBody(parentPath, name))

    /** POST /api/protect { path } — toggles protection and returns the new state (403 unless unlocked). */
    suspend fun toggleProtection(path: String): Boolean =
        send<RemoteProtectResponse>(api("protect"), "POST", ProtectBody(path)).protected ?: false

    // Recent

    /**
     * GET /api/recent — the recently-opened list, newest first, each entry resolved to a
     * target that exists. Protected content is filtered like `/api/files`.
     */
    suspend fun recent(limit: Int = 50): List<RemoteRecentEntry> =
        get<RemoteRecentResponse>(api("recent"), mapOf("limit" to limit.toString())).recent.orEmpty()

    /**
     * POST /api/recent { path, kind? } — record that a path was opened, so it shows up in
     * the Recent list on every client (web app included). With [kind] null the server
     * classifies the path itself. Best-effort: callers ignore failures.
     */
    suspend fun recordRecent(path: String, kind: RecentKind? = null) =
        sendIgnoringBody(api("recent"), "POST", RecordRecentBody(path, kind?.raw))

    suspend fun putMetadata(path: String, position: Double, duration: Double?, favorite: Boolean) =
        sendIgnoringBody(api("media", "metadata"), "PUT", PutMetadataBody(path, position, duration, favorite))

    suspend fun chapters(path: String): RemoteChaptersResponse =
        get(api("media", "chapters"), mapOf("path" to path))

    // Multi-file books (DAISY / .CHAPTERED folders)

    /** GET /api/chaptered/book — files, chapters, saved position and bookmarks in one trip. */
    suspend fun chapteredBook(path: String): RemoteChapteredBook =
        get(api("chaptered", "book"), mapOf("path" to path))

    suspend fun putChapteredMetadata(folderPath: String, currentFilePath: String,
                                     currentFilePosition: Double, totalDuration: Double?) =
        sendIgnoringBody(api("chaptered", "metadata"), "PUT",
            PutChapteredMetadataBody(folderPath, currentFilePath, currentFilePosition, totalDuration))

    suspend fun chapteredMetadata(path: String): RemoteChapteredPosition =
        get(api("chaptered", "metadata"), mapOf("path" to path))

    suspend fun chapteredBookmarks(path: String): List<RemoteChapteredBookmark> =
        get(api("chaptered", "bookmarks"), mapOf("path" to path))

    suspend fun addChapteredBookmark(folderPath: String, filePath: String, time: Double,
                                     label: String? = null): RemoteChapteredBookmark =
        send(api("chaptered", "bookmarks"), "POST", AddChapteredBookmarkBody(folderPath, filePath, time, label))

    /** Deletes by row id — exact, unlike the server's float-equality time match. */
    suspend fun deleteChapteredBookmark(id: Int) =
        sendIgnoringBody(api("chaptered", "bookmarks"), "DELETE", null, mapOf("id" to id.toString()))

    suspend fun deleteChapteredBookmark(folderPath: String, filePath: String, time: Double) =
        sendIgnoringBody(api("chaptered", "bookmarks"), "DELETE", null,
            mapOf("path" to folderPath, "filePath" to filePath, "time" to timeParam(time)))

    // Books (TTS)

    /** GET /api/books/content — the parsed chunk list ({ title, locale, chunks }). */
    suspend fun bookContent(path: String): BookContent {
        val body = perform(request(url(api("books", "content"), mapOf("path" to path)), "GET", null))
        return try {
            BookFolder.parseContent(body)
        } catch (e: Exception) {
            throw RemoteApiException.Network(e)
        }
    }

    suspend fun bookMetadata(path: String): RemoteBookMetadata =
        get(api("books", "metadata"), mapOf("path" to path))

    suspend fun putBookMetadata(path: String, currentChunkIndex: Int, totalChunks: Int) =
        sendIgnoringBody(api("books", "metadata"), "PUT", PutBookMetadataBody(path, currentChunkIndex, totalChunks))

    /** POST /api/books/convert — server-side conversion of a raw book file. */
    suspend fun convertBook(path: String): RemoteConvertResult {
        val body = perform(request(url(api("books", "convert")), "POST", ConvertBookBody(path)), slowHttp)
        return decode(body, RemoteConvertResult::class.java)
    }

    suspend fun bookBookmarks(path: String): List<BookBookmark> =
        get(api("books", "bookmarks"), mapOf("path" to path))

    suspend fun addBookBookmark(path: String, chunkIndex: Int, label: String?) =
        sendIgnoringBody(api("books", "bookmarks"), "POST", AddBookBookmarkBody(path, chunkIndex, label))

    suspend fun deleteBookBookmark(path: String, chunkIndex: Int) =
        sendIgnoringBody(api("books", "bookmarks"), "DELETE", null,
            mapOf("path" to path, "chunkIndex" to chunkIndex.toString()))

    // Per-file bookmarks (markers)

    suspend fun getBookmarks(path: String): List<RemoteBookmark> =
        get(api("bookmarks"), mapOf("path" to path))

    suspend fun addBookmark(path: String, time: Double, label: String? = null): RemoteBookmark =
        send(api("bookmarks"), "POST", AddBookmarkBody(path, time, label))

    suspend fun deleteBookmark(id: Int) =
        sendIgnoringBody(api("bookmarks"), "DELETE", null, mapOf("id" to id.toString()))

    /** DELETE /api/files?path= — removes a file or recursively removes a folder. */
    suspend fun delete(path: String) =
        sendIgnoringBody(api("files"), "DELETE", null, mapOf("path" to path))

    // Protected-content unlock

    /**
     * Unlock protected content for the lifetime of this client. Throws Unauthorized
     * on a wrong key. On success the server's `unlocked` session cookie lands in this
     * client's private jar and rides along on subsequent requests.
     */
    suspend fun unlock(key: String): UnlockResponse =
        send(api("unlock"), "POST", UnlockBody(key))

    /** Asks the server to clear the cookie (best-effort), then drops it locally. */
    suspend fun lock() {
        try {
            sendIgnoringBody(api("unlock"), "DELETE", emptyMap<String, String>())
        } catch (_: Exception) {
        } finally {
            cookieJar.clearNamed("unlocked")
        }
    }

    // Downloads

    /** Streams `GET /api/download?path=` to [dest]; partial file removed on failure/cancel. */
    suspend fun downloadFile(path: String, dest: File, onProgress: (Long, Long?) -> Unit) =
        streamDownload(url(api("download"), mapOf("path" to path)), dest, onProgress)

    /** Streams `GET /api/download/zip?path=` (zipped on the fly, no Content-Length) to [dest]. */
    suspend fun downloadFolderZip(path: String, dest: File, onProgress: (Long, Long?) -> Unit) =
        streamDownload(url(api("download", "zip"), mapOf("path" to path)), dest, onProgress)

    private suspend fun streamDownload(url: HttpUrl, dest: File, onProgress: (Long, Long?) -> Unit) {
        // No Accept: application/json — the server sends octet-stream / application/zip.
        val resp = try {
            http.newCall(request(url, "GET", null, acceptJson = false)).await()
        } catch (e: IOException) {
            throw RemoteApiException.Network(e)
        }
        withContext(Dispatchers.IO) {
            resp.use { r ->
                mapStatus(r.code)?.let { throw it }
                val total = r.body?.contentLength()?.takeIf { it > 0 }
                try {
                    dest.parentFile?.mkdirs()
                    if (dest.exists()) dest.delete()
                    var received = 0L
                    var lastReport = 0L
                    r.body?.byteStream()?.use { input ->
                        dest.outputStream().use { out ->
                            val buf = ByteArray(64 * 1024)
                            while (true) {
                                coroutineContext.ensureActive()
                                val n = input.read(buf)
                                if (n < 0) break
                                out.write(buf, 0, n)
                                received += n
                                if (received - lastReport >= 256 * 1024) {
                                    lastReport = received
                                    onProgress(received, total)
                                }
                            }
                            out.flush()
                        }
                    }
                    onProgress(received, total)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    dest.delete(); throw e
                } catch (e: Exception) {
                    dest.delete(); throw RemoteApiException.Network(e)
                }
            }
        }
    }

    // Streaming

    /** Plain media URL (no userinfo) for ExoPlayer; auth travels in [streamHeaders]. */
    fun mediaUrl(relPath: String): String =
        url(api("media") + relPath.trimStart('/').split('/')).toString()

    /** Server-relative path back out of a [mediaUrl] (percent-decoded), or null. */
    fun serverPath(mediaUrl: String): String? {
        val u = mediaUrl.toHttpUrlOrNull() ?: return null
        val prefix = base().pathSegments.filter { it.isNotEmpty() } + listOf("api", "media")
        val segs = u.pathSegments
        if (segs.size <= prefix.size || segs.subList(0, prefix.size) != prefix) return null
        return segs.drop(prefix.size).joinToString("/")
    }

    /**
     * Headers for streaming requests: Basic auth plus the `unlocked` cookie, which the
     * server also requires on `/api/media/…` for protected files.
     */
    fun streamHeaders(): Map<String, String> {
        val h = LinkedHashMap<String, String>()
        authHeader?.let { h["Authorization"] = it }
        val media = url(api("media"))
        val cookies = cookieJar.loadForRequest(media)
        if (cookies.isNotEmpty()) h["Cookie"] = cookies.joinToString("; ") { "${it.name}=${it.value}" }
        return h
    }
}
