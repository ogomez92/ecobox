package com.oriolgomez.ecobox.remote

import kotlinx.coroutines.runBlocking
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.util.Base64

/**
 * Pins the exact HTTP the client sends — methods, paths, query encoding, headers and
 * bodies — against what the ecobox-web server (and the iOS client) expect.
 */
class RemoteApiClientTest {
    private lateinit var server: MockWebServer

    @Before fun setUp() { server = MockWebServer().apply { start() } }
    @After fun tearDown() { server.shutdown() }

    private fun base() = server.url("/").toString().trimEnd('/')
    private fun client(user: String? = null, pw: String? = null) =
        RemoteApiClient(RemoteServerConfig(base(), user), pw)

    private fun json(body: String, code: Int = 200) =
        MockResponse().setResponseCode(code).setHeader("Content-Type", "application/json").setBody(body)

    private fun take(): RecordedRequest = server.takeRequest()

    @Test fun listEncodesPlusAndSpacesInQuery() = runBlocking<Unit> {
        server.enqueue(json("""{"files":[],"unlocked":false}"""))
        client().list("warren + anabelle/ñ")
        val r = take()
        assertEquals("GET", r.method)
        assertEquals("/api/files", r.requestUrl!!.encodedPath)
        // A literal '+' must reach the server as %2B (it decodes '+' as a space).
        assertTrue(r.requestUrl!!.encodedQuery!!, r.requestUrl!!.encodedQuery!!.contains("%2B"))
        assertEquals("warren + anabelle/ñ", r.requestUrl!!.queryParameter("path"))
        assertEquals("application/json", r.getHeader("Accept"))
        assertNull(r.getHeader("Authorization"))
    }

    @Test fun passwordOnlyUsesDefaultBasicUser() = runBlocking<Unit> {
        server.enqueue(json("""{"used":1,"free":2,"total":3}"""))
        client(pw = "s3cr:et").ping()
        val auth = take().getHeader("Authorization")!!
        val decoded = String(Base64.getDecoder().decode(auth.removePrefix("Basic ")))
        assertEquals("ecobox:s3cr:et", decoded)
    }

    @Test fun noCredentialsMeansNoAuthHeader() = runBlocking<Unit> {
        server.enqueue(json("""{"used":1,"free":2,"total":3}"""))
        client(user = "", pw = "").storage()
        assertNull(take().getHeader("Authorization"))
    }

    @Test fun putMetadataSendsJsonBodyWithPut() = runBlocking<Unit> {
        server.enqueue(json("""{"success":true}"""))
        client().putMetadata("a/b.mp3", 12.5, 300.0, true)
        val r = take()
        assertEquals("PUT", r.method)
        assertEquals("/api/media/metadata", r.path)
        assertTrue(r.getHeader("Content-Type")!!.startsWith("application/json"))
        val body = r.body.readUtf8()
        assertTrue(body, body.contains("\"path\":\"a/b.mp3\"") && body.contains("\"lastPlayedPosition\":12.5") &&
            body.contains("\"duration\":300.0") && body.contains("\"isFavorite\":true"))
    }

    @Test fun deletesCarryNoBody() = runBlocking<Unit> {
        server.enqueue(json("""{"success":true}"""))
        server.enqueue(json("""{"success":true}"""))
        server.enqueue(json("""{"success":true}"""))
        val c = client()
        c.delete("x/y")
        c.deleteBookBookmark("book", 7)
        c.deleteChapteredBookmark(42)
        val d1 = take(); val d2 = take(); val d3 = take()
        assertEquals("DELETE", d1.method); assertEquals(0L, d1.bodySize); assertNull(d1.getHeader("Content-Type"))
        assertEquals("/api/files?path=x%2Fy", d1.path)
        assertEquals("/api/books/bookmarks?path=book&chunkIndex=7", d2.path)
        assertEquals("/api/chaptered/bookmarks?id=42", d3.path)
    }

    @Test fun chapteredDeleteByTimeUsesPlainDecimal() = runBlocking<Unit> {
        server.enqueue(json("""{"success":true}"""))
        client().deleteChapteredBookmark("Book", "Book/01.mp3", 12345678.25)
        val q = take().requestUrl!!
        assertEquals("12345678.25", q.queryParameter("time"))
        assertEquals("Book/01.mp3", q.queryParameter("filePath"))
    }

    @Test fun statusCodesMapToErrors() = runBlocking<Unit> {
        for ((code, check) in listOf<Pair<Int, (Exception) -> Boolean>>(
            401 to { e -> e is RemoteApiException.Unauthorized },
            403 to { e -> e is RemoteApiException.Forbidden },
            404 to { e -> e is RemoteApiException.NotFound },
            429 to { e -> e is RemoteApiException.BadResponse && e.code == 429 }
        )) {
            server.enqueue(json("""{"error":"x"}""", code))
            try { client().storage(); fail("expected $code") } catch (e: Exception) { assertTrue("$code -> $e", check(e)) }
        }
    }

    @Test fun malformedBodyIsANetworkError() = runBlocking<Unit> {
        server.enqueue(json("not json"))
        try { client().storage(); fail() } catch (e: Exception) { assertTrue(e is RemoteApiException.Network) }
    }

    @Test fun unlockCookieIsReplayedAndExposedToStreams() = runBlocking<Unit> {
        server.enqueue(json("""{"unlocked":true}""").addHeader("Set-Cookie", "unlocked=kw; Path=/; HttpOnly"))
        server.enqueue(json("""{"files":[],"unlocked":true}"""))
        server.enqueue(json("""{"unlocked":false}""").addHeader("Set-Cookie", "unlocked=; Path=/; Max-Age=0"))
        val c = client(pw = "p")
        c.unlock("kw")
        val unlockReq = take()
        assertEquals("POST", unlockReq.method)
        assertEquals("{\"key\":\"kw\"}", unlockReq.body.readUtf8())
        c.list("")
        assertEquals("unlocked=kw", take().getHeader("Cookie"))
        val headers = c.streamHeaders()
        assertEquals("unlocked=kw", headers["Cookie"])
        assertTrue(headers["Authorization"]!!.startsWith("Basic "))
        c.lock()
        val lockReq = take()
        assertEquals("DELETE", lockReq.method)
        assertNull(c.streamHeaders()["Cookie"])
    }

    @Test fun mediaUrlRoundTripsServerPath() {
        val c = client()
        for (p in listOf("Libros/warren + anabelle/01 ñ#1?.mp3", "a b/c%d.m4b")) {
            val url = c.mediaUrl(p)
            assertTrue(url, url.startsWith(base() + "/api/media/"))
            assertEquals(p, c.serverPath(url))
        }
    }

    @Test fun bookContentToleratesMissingFields() = runBlocking<Unit> {
        server.enqueue(json("""{"title":"T","locale":"es","chunks":[{"i":0,"text":"Hola.","para":0,"type":"paragraph"},{"i":1,"para":1},{"i":2,"text":"Cap","para":2,"type":"heading"}]}"""))
        val content = client().bookContent("T")
        assertEquals(2, content.chunks.size)
        assertEquals("/api/books/content?path=T", take().path)
    }

    @Test fun downloadStreamsToFileWithoutJsonAccept() = runBlocking<Unit> {
        val payload = ByteArray(300_000) { (it % 251).toByte() }
        server.enqueue(MockResponse().setBody(okio.Buffer().write(payload)))
        val dest = File.createTempFile("ecobox-dl", ".bin").apply { delete() }
        var last = 0L
        client().downloadFile("a/b.mp3", dest) { r, _ -> last = r }
        val r = take()
        assertEquals("/api/download?path=a%2Fb.mp3", r.path)
        assertNull(r.getHeader("Accept"))
        assertEquals(payload.size.toLong(), dest.length())
        assertEquals(payload.size.toLong(), last)
        dest.delete()
    }

    @Test fun failedDownloadLeavesNoPartialFile() = runBlocking<Unit> {
        server.enqueue(MockResponse().setResponseCode(404))
        val dest = File.createTempFile("ecobox-dl", ".bin")
        try { client().downloadFile("missing", dest) { _, _ -> }; fail() } catch (e: Exception) {
            assertTrue(e is RemoteApiException.NotFound)
        }
        dest.delete()
    }

    // --- Recents, search, folders, protection (iOS 4.1) ---------------------

    @Test fun recentParsesServerShapeIncludingMissingEntries() = runBlocking<Unit> {
        // Shape as served by ecobox-web: ISO date with millis, target = nearest existing path.
        server.enqueue(json("""{"recent":[
            {"path":"a/b.mp3","name":"b.mp3","kind":"file","accessedAt":"2026-11-21T04:41:02.669Z","exists":true,
             "target":{"path":"a/b.mp3","kind":"file","href":"/play/a/b.mp3","name":"b.mp3"}},
            {"path":"gone/x.mp3","name":"x.mp3","kind":"file","accessedAt":"2026-11-17T07:12:51Z","exists":false,
             "target":{"path":"","kind":"folder","href":"/","name":""}},
            {"path":"Libro","name":"Libro","kind":"somethingNew","accessedAt":"bad","target":{"path":"Libro","kind":"weird"}}
        ]}"""))
        val list = client().recent()
        val r = take()
        assertEquals("/api/recent?limit=50", r.path)
        assertEquals(3, list.size)
        assertEquals(java.time.Instant.parse("2026-11-21T04:41:02.669Z").toEpochMilli(), list[0].accessedAtMs)
        assertEquals(com.oriolgomez.ecobox.recent.RecentKind.FILE, list[0].targetKind)
        assertEquals(false, list[1].existsResolved)
        assertEquals("", list[1].targetPath)
        assertEquals(com.oriolgomez.ecobox.recent.RecentKind.FOLDER, list[1].targetKind)
        assertEquals(java.time.Instant.parse("2026-11-17T07:12:51Z").toEpochMilli(), list[1].accessedAtMs)
        // Unknown kinds: label falls back to file, destination to the folder browser.
        assertEquals(com.oriolgomez.ecobox.recent.RecentKind.FILE, list[2].recentKind)
        assertEquals(com.oriolgomez.ecobox.recent.RecentKind.FOLDER, list[2].targetKind)
        assertEquals(0L, list[2].accessedAtMs)
    }

    @Test fun recordRecentOmitsKindUnlessGiven() = runBlocking<Unit> {
        server.enqueue(json("""{"success":true}"""))
        server.enqueue(json("""{"success":true}"""))
        val c = client()
        c.recordRecent("a/b.mp3")
        c.recordRecent("Libro", com.oriolgomez.ecobox.recent.RecentKind.BOOK)
        val first = take()
        assertEquals("POST", first.method)
        assertEquals("/api/recent", first.path)
        assertEquals("""{"path":"a/b.mp3"}""", first.body.readUtf8())
        assertEquals("""{"path":"Libro","kind":"book"}""", take().body.readUtf8())
    }

    @Test fun searchSendsPathQueryAndLimit() = runBlocking<Unit> {
        server.enqueue(json("""{"results":[{"name":"x","path":"d/x","isDirectory":true}],"total":171}"""))
        val resp = client().search("d", "camilla läckberg")
        val r = take()
        assertEquals("/api/search", r.requestUrl!!.encodedPath)
        assertEquals("d", r.requestUrl!!.queryParameter("path"))
        assertEquals("camilla läckberg", r.requestUrl!!.queryParameter("q"))
        assertEquals("200", r.requestUrl!!.queryParameter("limit"))
        assertEquals(171, resp.total)
        assertEquals("d/x", resp.results!!.single().path)
    }

    @Test fun createFolderPostsParentAndNameAndMaps409() = runBlocking<Unit> {
        server.enqueue(json("""{"success":true}"""))
        server.enqueue(json("""{"error":"exists"}""", code = 409))
        val c = client()
        c.createFolder("a b", "New+One")
        val r = take()
        assertEquals("POST", r.method)
        assertEquals("/api/files", r.path)
        assertEquals("""{"path":"a b","name":"New+One"}""", r.body.readUtf8())
        try { c.createFolder("", "dup"); fail() } catch (e: RemoteApiException.BadResponse) {
            assertEquals(409, e.code)
        }
    }

    @Test fun toggleProtectionReturnsNewState() = runBlocking<Unit> {
        server.enqueue(json("""{"protected":true}"""))
        assertTrue(client().toggleProtection("x"))
        val r = take()
        assertEquals("/api/protect", r.path)
        assertEquals("""{"path":"x"}""", r.body.readUtf8())
    }

    @Test fun listingCarriesLastPlayedAtMillis() = runBlocking<Unit> {
        server.enqueue(json("""{"files":[
            {"name":"d","path":"d","isDirectory":true,"lastPlayedAt":1791397719000},
            {"name":"f.mp3","path":"f.mp3","isDirectory":false}]}"""))
        val files = client().list("").files!!
        assertEquals(1791397719000L, files[0].lastPlayedMs)
        assertNull(files[1].lastPlayedMs)
    }
}
