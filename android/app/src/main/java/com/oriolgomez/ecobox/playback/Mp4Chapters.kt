package com.oriolgomez.ecobox.playback

import com.oriolgomez.ecobox.model.Chapter
import java.io.File
import java.io.RandomAccessFile

/**
 * Extracts chapter markers from MP4 / M4A / M4B containers.
 *
 * Parses the Nero/Apple `moov.udta.chpl` chapter-list atom — the mechanism most
 * `.m4b` audiobooks use. The alternative QuickTime "chapter track" (a text track
 * referenced from the audio track via `tref`/`chap`) is NOT yet parsed; files that
 * only carry chapters that way return an empty list. iOS reads both via
 * `AVURLAsset.loadChapterMetadataGroups`.
 *
 * Companion to [Id3Chapters] (which handles `.mp3` ID3v2 CHAP frames).
 *
 * NOTE: not yet verified against real `.m4b` files on a device — the `chpl` byte
 * layout has minor real-world variants. Verify chapter times against iOS before
 * relying on this.
 */
object Mp4Chapters {

    fun extract(file: File): List<Chapter> {
        if (!file.isFile) return emptyList()
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val len = raf.length()
                val moov = findBox(raf, 0, len, "moov") ?: return emptyList()
                val udta = findBox(raf, moov.first, moov.first + moov.second, "udta")
                    ?: return emptyList()
                val chpl = findBox(raf, udta.first, udta.first + udta.second, "chpl")
                    ?: return emptyList()
                parseChpl(raf, chpl.first, chpl.second)
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    /**
     * Scans the boxes between [start] and [end] for one of [type]; returns
     * (payloadStart, payloadSize) or null. Handles 32- and 64-bit box sizes.
     */
    private fun findBox(raf: RandomAccessFile, start: Long, end: Long, type: String): Pair<Long, Long>? {
        var pos = start
        val hdr = ByteArray(8)
        while (pos + 8 <= end) {
            raf.seek(pos)
            if (raf.read(hdr) != 8) break
            var size = (readBE32(hdr, 0).toLong() and 0xFFFFFFFFL)
            var headerLen = 8L
            when (size) {
                1L -> {
                    val big = ByteArray(8)
                    if (raf.read(big) != 8) break
                    size = readBE64(big, 0)
                    headerLen = 16L
                }
                0L -> size = end - pos // box extends to the end of the container
            }
            if (size < headerLen || pos + size > end) break
            val boxType = String(hdr, 4, 4, Charsets.US_ASCII)
            if (boxType == type) return Pair(pos + headerLen, size - headerLen)
            pos += size
        }
        return null
    }

    private fun parseChpl(raf: RandomAccessFile, start: Long, size: Long): List<Chapter> {
        if (size <= 5 || size > 8_000_000) return emptyList()
        val data = ByteArray(size.toInt())
        raf.seek(start)
        if (raf.read(data) != data.size) return emptyList()
        var i = 0
        val version = data[i].toInt() and 0xFF; i += 1
        i += 3 // flags
        if (version != 0) i += 4 // reserved (present only in versioned chpl)
        if (i >= data.size) return emptyList()
        val count = data[i].toInt() and 0xFF; i += 1
        val out = ArrayList<Chapter>(count)
        var n = 0
        while (n < count && i + 9 <= data.size) {
            val start100ns = readBE64(data, i); i += 8
            val strLen = data[i].toInt() and 0xFF; i += 1
            if (i + strLen > data.size) break
            val title = String(data, i, strLen, Charsets.UTF_8).trim().ifEmpty { null }
            i += strLen
            // chpl timestamps are in units of 100 ns (10,000,000 per second).
            out.add(Chapter(start100ns / 10_000_000.0, title))
            n++
        }
        return out.sortedBy { it.start }
    }

    private fun readBE32(b: ByteArray, off: Int): Int =
        ((b[off].toInt() and 0xFF) shl 24) or
            ((b[off + 1].toInt() and 0xFF) shl 16) or
            ((b[off + 2].toInt() and 0xFF) shl 8) or
            (b[off + 3].toInt() and 0xFF)

    private fun readBE64(b: ByteArray, off: Int): Long {
        var v = 0L
        for (k in 0 until 8) v = (v shl 8) or (b[off + k].toLong() and 0xFF)
        return v
    }
}
