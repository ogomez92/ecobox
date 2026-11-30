package com.oriolgomez.ecobox.chaptered

import android.media.MediaMetadataRetriever
import java.io.File

/**
 * DAISY audiobook + chaptered-folder detection and parsing.
 * Port of iOS ChapteredFolder. Supports DAISY 2.02, DAISY 3 and multi-volume books.
 */
object ChapteredFolder {

    private const val MARKER = ".CHAPTERED"
    private val DAISY_MARKERS = listOf("ncc.xml", "Navigation.xml", "ncc.html")
    private val AUDIO_EXT = listOf("mp3", "m4a", "m4b", "wav", "aac", "flac", "aiff", "caf", "alac", "ogg", "opus")
    private val VOLUME_RE = Regex("^(\\d+)\\s+of\\s+(\\d+)$")

    // --- Detection ---------------------------------------------------------

    fun isDaisyBook(folder: File): Boolean {
        if (!folder.isDirectory) return false
        if (DAISY_MARKERS.any { File(folder, it).exists() }) return true
        return getVolumeSubdirectories(folder).any { vol ->
            DAISY_MARKERS.any { File(vol, it).exists() }
        }
    }

    fun isChaptered(folder: File): Boolean {
        if (!folder.isDirectory) return false
        if (File(folder, MARKER).exists()) return true
        return isDaisyBook(folder)
    }

    fun convertToChaptered(folder: File) {
        require(folder.isDirectory) { "Not a directory" }
        File(folder, MARKER).writeText("")
    }

    fun removeChapteredMarker(folder: File) {
        File(folder, MARKER).let { if (it.exists()) it.delete() }
    }

    fun getVolumeSubdirectories(folder: File): List<File> {
        val children = folder.listFiles() ?: return emptyList()
        return children
            .filter { it.isDirectory && !it.isHidden && VOLUME_RE.matches(it.name) }
            .sortedBy { VOLUME_RE.find(it.name)?.groupValues?.get(1)?.toIntOrNull() ?: 0 }
    }

    // --- Audio ordering ----------------------------------------------------

    private val naturalComparator = Comparator<File> { a, b ->
        naturalCompare(a.name, b.name)
    }

    fun getAudioFiles(folder: File): List<File> {
        require(folder.isDirectory) { "Not a directory" }
        val volumes = getVolumeSubdirectories(folder)
        if (volumes.isNotEmpty()) {
            val out = ArrayList<File>()
            for (vol in volumes) {
                val ordered = getDaisyOrderedAudioFiles(vol)
                if (!ordered.isNullOrEmpty()) {
                    out += ordered
                } else {
                    out += (vol.listFiles() ?: emptyArray())
                        .filter { it.isFile && !it.isHidden && it.extension.lowercase() in AUDIO_EXT }
                        .sortedWith(naturalComparator)
                }
            }
            return out.map { it.canonicalFile }
        }
        getDaisyOrderedAudioFiles(folder)?.takeIf { it.isNotEmpty() }?.let {
            return it.map { f -> f.canonicalFile }
        }
        return (folder.listFiles() ?: emptyArray())
            .filter { it.isFile && !it.isHidden && it.extension.lowercase() in AUDIO_EXT }
            .sortedWith(naturalComparator)
            .map { it.canonicalFile }
    }

    private fun getDaisyOrderedAudioFiles(folder: File): List<File>? {
        for (marker in DAISY_MARKERS) {
            val nav = File(folder, marker)
            if (!nav.exists()) continue
            val result = when {
                marker.endsWith(".xml") -> parseDaisyXmlForOrder(nav, folder)
                marker.endsWith(".html") -> parseDaisyHtmlForOrder(nav, folder)
                else -> null
            }
            if (!result.isNullOrEmpty()) return result
        }
        return null
    }

    private val NAVPOINT_RE = Regex("<navPoint[^>]*>(.*?)</navPoint>", RegexOption.DOT_MATCHES_ALL)
    private val SRC_RE = Regex("src=\"([^\"]+)\"")
    private val HEADING_RE = Regex(
        "<h\\d[^>]*>\\s*<a\\s+href=\"([^\"]+)\"[^>]*>(.*?)</a>\\s*</h\\d>",
        RegexOption.DOT_MATCHES_ALL
    )
    private val TEXT_RE = Regex("<text>(.*?)</text>", RegexOption.DOT_MATCHES_ALL)
    private val TITLE_RE = Regex("<title>(.*?)</title>", RegexOption.DOT_MATCHES_ALL)
    private val DOCTITLE_RE = Regex("<docTitle>.*?<text>(.*?)</text>.*?</docTitle>", RegexOption.DOT_MATCHES_ALL)
    private val META_TITLE_RE = Regex("<meta\\s+name=\"dc:title\"\\s+content=\"([^\"]+)\"")
    private val AUDIO_RE = Regex("<audio[^>]*src=\"([^\"]+)\"[^>]*/?>")
    private val TAG_RE = Regex("<[^>]+>")

    private fun parseDaisyXmlForOrder(xml: File, folder: File): List<File>? {
        val content = readDaisyFile(xml) ?: return null
        val out = LinkedHashSet<File>()
        val navPoints = NAVPOINT_RE.findAll(content).toList()
        if (navPoints.isNotEmpty()) {
            for (np in navPoints) {
                val src = SRC_RE.find(np.groupValues[1])?.groupValues?.get(1) ?: continue
                val ref = src.substringBefore('#')
                resolveAudioFile(ref, folder)?.let { out.add(it) }
            }
        } else {
            for (m in HEADING_RE.findAll(content)) {
                val ref = m.groupValues[1].substringBefore('#')
                resolveAudioFile(ref, folder)?.let { out.add(it) }
            }
        }
        return out.toList().ifEmpty { null }
    }

    private fun parseDaisyHtmlForOrder(html: File, folder: File): List<File>? {
        val content = readDaisyFile(html) ?: return null
        val out = LinkedHashSet<File>()
        for (m in HEADING_RE.findAll(content)) {
            val ref = m.groupValues[1].substringBefore('#')
            resolveAudioFile(ref, folder)?.let { out.add(it) }
        }
        return out.toList().ifEmpty { null }
    }

    private fun resolveAudioFile(reference: String, folder: File): File? {
        if (reference.endsWith(".smil", true)) {
            extractAudioFromSmil(File(folder, reference), folder)?.let { return it }
        }
        val direct = File(folder, reference)
        if (direct.exists() && direct.extension.lowercase() in AUDIO_EXT) return direct.canonicalFile
        val base = reference.substringBeforeLast('.')
        for (ext in AUDIO_EXT) {
            val cand = File(folder, "$base.$ext")
            if (cand.exists()) return cand.canonicalFile
        }
        return null
    }

    private fun extractAudioFromSmil(smil: File, folder: File): File? {
        if (!smil.exists()) return null
        val content = readDaisyFile(smil) ?: return null
        val srcs = AUDIO_RE.findAll(content).map { it.groupValues[1] }.toSortedSet()
        for (src in srcs) {
            val f = File(folder, src)
            if (f.exists()) return f.canonicalFile
        }
        return null
    }

    // --- Titles ------------------------------------------------------------

    fun extractDaisyBookTitle(folder: File): String? {
        val volumes = getVolumeSubdirectories(folder)
        val scanDir = volumes.firstOrNull() ?: folder
        for (marker in DAISY_MARKERS) {
            val nav = File(scanDir, marker)
            if (nav.exists()) {
                extractTitleFromDaisyFile(nav)?.let { return it }
            }
        }
        return null
    }

    private fun extractTitleFromDaisyFile(file: File): String? {
        val content = readDaisyFile(file) ?: return null
        for (re in listOf(TITLE_RE, DOCTITLE_RE, META_TITLE_RE)) {
            val t = re.find(content)?.groupValues?.get(1)?.let { TAG_RE.replace(it, "") }?.trim()
            if (!t.isNullOrEmpty()) return t
        }
        return null
    }

    fun extractDaisyChapterTitles(folder: File): Map<String, String> {
        val volumes = getVolumeSubdirectories(folder)
        if (volumes.isNotEmpty()) {
            val merged = HashMap<String, String>()
            for (vol in volumes) {
                for (marker in DAISY_MARKERS) {
                    val nav = File(vol, marker)
                    if (!nav.exists()) continue
                    val map = when {
                        marker.endsWith(".xml") -> parseDaisyXml(nav, vol)
                        marker.endsWith(".html") -> parseDaisyHtml(nav, vol)
                        else -> null
                    }
                    if (!map.isNullOrEmpty()) { merged.putAll(map); break }
                }
            }
            return merged
        }
        for (marker in DAISY_MARKERS) {
            val nav = File(folder, marker)
            if (!nav.exists()) continue
            val map = when {
                marker.endsWith(".xml") -> parseDaisyXml(nav, folder)
                marker.endsWith(".html") -> parseDaisyHtml(nav, folder)
                else -> null
            }
            // An empty navigation file falls through to the next marker (iOS).
            if (!map.isNullOrEmpty()) return map
        }
        return emptyMap()
    }

    private fun parseDaisyXml(xml: File, folder: File): Map<String, String>? {
        val content = readDaisyFile(xml) ?: return null
        val map = HashMap<String, String>()
        val navPoints = NAVPOINT_RE.findAll(content).toList()
        if (navPoints.isNotEmpty()) {
            for (np in navPoints) {
                val inner = np.groupValues[1]
                val title = TEXT_RE.find(inner)?.groupValues?.get(1)?.let { TAG_RE.replace(it, "") }?.trim()
                val src = SRC_RE.find(inner)?.groupValues?.get(1)?.substringBefore('#')
                if (title != null && src != null) addMapping(map, src, title, folder)
            }
        } else {
            for (m in HEADING_RE.findAll(content)) {
                val ref = m.groupValues[1].substringBefore('#')
                val title = TAG_RE.replace(m.groupValues[2], "").trim()
                addMapping(map, ref, title, folder)
            }
        }
        return map
    }

    private fun parseDaisyHtml(html: File, folder: File): Map<String, String>? {
        val content = readDaisyFile(html) ?: return null
        val map = HashMap<String, String>()
        for (m in HEADING_RE.findAll(content)) {
            val ref = m.groupValues[1].substringBefore('#')
            val title = TAG_RE.replace(m.groupValues[2], "").trim()
            addMapping(map, ref, title, folder)
        }
        return map
    }

    private fun addMapping(map: MutableMap<String, String>, src: String, title: String, folder: File) {
        if (title.isEmpty()) return
        if (src.endsWith(".smil", true)) {
            extractAudioFromSmil(File(folder, src), folder)?.let { map[it.canonicalPath] = title; return }
            // No usable <audio> in the SMIL: fall through to "<base>.<audio ext>" (iOS).
        }
        val direct = File(folder, src)
        if (direct.exists() && direct.extension.lowercase() in AUDIO_EXT) {
            map[direct.canonicalPath] = title
            return
        }
        val base = src.substringBeforeLast('.')
        for (ext in AUDIO_EXT) {
            val cand = File(folder, "$base.$ext")
            if (cand.exists()) { map[cand.canonicalPath] = title; return }
        }
    }

    private fun readDaisyFile(file: File): String? = try {
        val bytes = file.readBytes()
        try {
            // Strict UTF-8 first (like iOS, which decodes UTF-8 then falls back). Decode
            // failure — not a content scan for U+FFFD — triggers the Latin-1 fallback, so a
            // legitimately UTF-8 file that happens to contain '�' isn't misread as Latin-1.
            Charsets.UTF_8.newDecoder()
                .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                .decode(java.nio.ByteBuffer.wrap(bytes))
                .toString()
        } catch (_: Exception) {
            String(bytes, Charsets.ISO_8859_1)
        }
    } catch (_: Exception) {
        null
    }

    // --- Navigation --------------------------------------------------------

    fun nextFile(current: File, folder: File): File? {
        val files = getAudioFiles(folder)
        val idx = files.indexOfFirst { it.canonicalPath == current.canonicalPath }
        return if (idx >= 0 && idx + 1 < files.size) files[idx + 1] else null
    }

    fun previousFile(current: File, folder: File): File? {
        val files = getAudioFiles(folder)
        val idx = files.indexOfFirst { it.canonicalPath == current.canonicalPath }
        return if (idx > 0) files[idx - 1] else null
    }

    fun audioDuration(file: File): Double {
        val r = MediaMetadataRetriever()
        return try {
            r.setDataSource(file.absolutePath)
            (r.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L) / 1000.0
        } catch (_: Exception) {
            0.0
        } finally {
            try { r.release() } catch (_: Exception) {}
        }
    }

    fun calculateTotalDuration(folder: File): Double =
        getAudioFiles(folder).sumOf { audioDuration(it) }

    // --- Natural sort ------------------------------------------------------

    private fun naturalCompare(a: String, b: String): Int {
        var i = 0; var j = 0
        while (i < a.length && j < b.length) {
            val ca = a[i]; val cb = b[j]
            if (ca.isDigit() && cb.isDigit()) {
                var ni = i; while (ni < a.length && a[ni].isDigit()) ni++
                var nj = j; while (nj < b.length && b[nj].isDigit()) nj++
                val na = a.substring(i, ni).trimStart('0').ifEmpty { "0" }
                val nb = b.substring(j, nj).trimStart('0').ifEmpty { "0" }
                val cmp = if (na.length != nb.length) na.length - nb.length else na.compareTo(nb)
                if (cmp != 0) return cmp
                i = ni; j = nj
            } else {
                val cmp = ca.lowercaseChar().compareTo(cb.lowercaseChar())
                if (cmp != 0) return cmp
                i++; j++
            }
        }
        return a.length - b.length
    }
}
