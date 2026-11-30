package com.oriolgomez.ecobox.recent

import com.oriolgomez.ecobox.fs.FileImportService
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files

class RecentFilesStoreTest {
    private lateinit var tmp: File
    private lateinit var root: File
    private lateinit var storage: File

    @Before fun setUp() {
        tmp = Files.createTempDirectory("ecobox-recent").toFile()
        root = File(tmp, "Library").apply { mkdirs() }
        storage = File(tmp, "private").apply { mkdirs() }
    }

    @After fun tearDown() { tmp.deleteRecursively() }

    private fun file(rel: String): File = File(root, rel).apply { parentFile?.mkdirs(); writeText("x") }

    @Test fun reopeningMovesToTopWithoutDuplicates() {
        val store = RecentFilesStore(root, storage)
        val a = file("Show/a.mp3")
        val b = file("b.mp3")
        store.record(a, RecentKind.FILE)
        store.record(b, RecentKind.FILE)
        store.record(a, RecentKind.FILE)
        assertEquals(listOf("Show/a.mp3", "b.mp3"), store.records.value.map { it.relativePath })
    }

    @Test fun persistsAcrossInstancesAndIgnoresOutsideRoot() {
        val store = RecentFilesStore(root, storage)
        store.record(file("x/y.mp3"), RecentKind.FILE)
        store.record(File(tmp, "outside.mp3").apply { writeText("x") }, RecentKind.FILE)
        val reloaded = RecentFilesStore(root, storage)
        assertEquals(listOf("x/y.mp3"), reloaded.records.value.map { it.relativePath })
        assertEquals("y.mp3", reloaded.records.value.single().name)
    }

    @Test fun capsAtMaxRecords() {
        val store = RecentFilesStore(root, storage)
        repeat(RecentFilesStore.MAX_RECORDS + 5) { store.record(file("f$it.mp3"), RecentKind.FILE) }
        assertEquals(RecentFilesStore.MAX_RECORDS, store.records.value.size)
        assertEquals("f${RecentFilesStore.MAX_RECORDS + 4}.mp3", store.records.value.first().relativePath)
    }

    @Test fun missingEntryResolvesToNearestExistingAncestor() {
        val store = RecentFilesStore(root, storage)
        val ep = file("Show/Season 01/ep08.mp3")
        store.record(ep, RecentKind.FILE)
        ep.delete()
        var r = store.resolved().single()
        assertFalse(r.exists)
        assertEquals(File(root, "Show/Season 01").absolutePath, r.target.absolutePath)
        assertEquals(RecentKind.FOLDER, r.targetKind)
        assertEquals("Season 01", r.targetName)

        File(root, "Show").deleteRecursively()
        r = store.resolved().single()
        assertEquals(root.absolutePath, r.target.absolutePath)
        assertEquals("", r.targetName)
    }

    @Test fun existingEntryResolvesToItself() {
        val store = RecentFilesStore(root, storage)
        store.record(file("radio/jazz.radio"), RecentKind.RADIO)
        val r = store.resolved().single()
        assertTrue(r.exists)
        assertEquals(RecentKind.RADIO, r.targetKind)
    }

    @Test fun removeAndClear() {
        val store = RecentFilesStore(root, storage)
        store.record(file("a.mp3"), RecentKind.FILE)
        store.record(file("b.mp3"), RecentKind.FILE)
        store.remove(store.records.value.first())
        assertEquals(listOf("a.mp3"), store.records.value.map { it.relativePath })
        store.removeAll()
        assertTrue(RecentFilesStore(root, storage).records.value.isEmpty())
    }

    @Test fun parentPath() {
        assertEquals("", RecentFilesStore.parentPath("a.mp3"))
        assertEquals("a/b", RecentFilesStore.parentPath("a/b/c.mp3"))
    }

    @Test fun collapseWrapperFolderHoistsSingleInnerFolder() {
        val outer = File(tmp, "Title").apply { mkdirs() }
        File(outer, "__MACOSX").mkdirs()
        File(outer, "Title/Title").mkdirs()
        File(outer, "Title/Title/01.mp3").writeText("1")
        File(outer, "Title/Title/Title").mkdirs() // same name as the wrapper: must not collide
        FileImportService.collapseWrapperFolder(outer)
        assertEquals(setOf("01.mp3", "Title"), outer.list()!!.toSet())
        assertTrue(File(outer, "Title").isDirectory)
    }

    @Test fun collapseWrapperFolderLeavesMultipleItemsAlone() {
        val outer = File(tmp, "Mixed").apply { mkdirs() }
        File(outer, "a").mkdirs()
        File(outer, "b.mp3").writeText("1")
        FileImportService.collapseWrapperFolder(outer)
        assertEquals(setOf("a", "b.mp3"), outer.list()!!.toSet())
    }
}
