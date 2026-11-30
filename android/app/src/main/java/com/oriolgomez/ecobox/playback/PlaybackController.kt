package com.oriolgomez.ecobox.playback

import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.chaptered.ChapteredFolder
import com.oriolgomez.ecobox.data.ChapteredBookmark
import com.oriolgomez.ecobox.data.MetadataProvider
import com.oriolgomez.ecobox.fs.FolderPlaybackQueue
import com.oriolgomez.ecobox.model.Chapter
import com.oriolgomez.ecobox.model.MediaKind
import com.oriolgomez.ecobox.model.MediaMetadata
import com.oriolgomez.ecobox.recent.RecentKind
import com.oriolgomez.ecobox.remote.RemoteApiClient
import com.oriolgomez.ecobox.remote.RemoteChapter
import com.oriolgomez.ecobox.remote.RemoteMetadataService
import com.oriolgomez.ecobox.util.Announcer
import com.oriolgomez.ecobox.util.formatHMS
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.abs

/**
 * One member file of a multi-file book (DAISY / `.CHAPTERED`), local or remote.
 *
 * [key] is how stored state addresses the file — bookmark rows, the saved position:
 * the absolute path for a local book, the server-relative path for a remote one.
 */
data class ChapteredItem(
    val key: String,
    val title: String?,
    val displayName: String,
    val duration: Double,
    /** What the engine loads: a local path or a streaming URL. */
    val playUri: String
)

/**
 * Drives a single playback session: local file, chaptered folder, internet radio, or
 * a remote-server audiobook / remote multi-file book. Mirrors the iOS
 * `FilePlaybackView` logic, including its media-session (lock screen / headset)
 * command handling.
 */
class PlaybackController(
    localPath: String?,
    private val remoteMediaUrl: String?,
    private val remoteClient: RemoteApiClient?,
    /** For remote books only — the listing knows; HTTP can't tell a folder from a file. */
    private val remoteChaptered: Boolean = false
) : AudioSessionPlayer.Handler {
    val engine: PlaybackEngine get() = ServiceLocator.playbackEngine
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val ctx get() = ServiceLocator.appContext

    val isRemote = remoteMediaUrl != null
    private val metadata: MetadataProvider =
        if (isRemote && remoteClient != null) RemoteMetadataService(remoteClient)
        else ServiceLocator.metadataRepo

    // --- Exposed state -----------------------------------------------------
    /** Base title: file name, or the book title for a chaptered folder. */
    val title = MutableStateFlow("")
    val isPlaying: StateFlow<Boolean> get() = engine.isPlaying
    val positionSec: StateFlow<Double> get() = engine.positionSec
    val durationSec = MutableStateFlow(0.0)
    val error = MutableStateFlow<String?>(null)
    val chapters = MutableStateFlow<List<Chapter>>(emptyList())
    val bookmarks = MutableStateFlow<List<Double>>(emptyList())
    val chapteredBookmarks = MutableStateFlow<List<ChapteredBookmark>>(emptyList())
    val transcript = MutableStateFlow<String?>(null)
    val isChapteredFolder = MutableStateFlow(false)
    val chapteredItems = MutableStateFlow<List<ChapteredItem>>(emptyList())
    val currentChapteredKey = MutableStateFlow<String?>(null)
    /** Whole-book aggregate duration (sum across all files) for chaptered folders. */
    val chapteredTotalSec = MutableStateFlow(0.0)
    /** Sum of durations of the chaptered files preceding the current one. */
    val chapteredPriorSec = MutableStateFlow(0.0)
    val seekInterval = MutableStateFlow(30.0)
    var speed = MutableStateFlow(1.0f)
    var volume = MutableStateFlow(1.0f)
    /** Live-stream radio: seek/bookmarks/effects disabled. */
    val isRadio = MutableStateFlow(false)
    /** Radio stream needs HTTP Basic credentials we don't have yet (prompt the user). */
    val radioAuthRequired = MutableStateFlow(false)
    val radioAuthHost = MutableStateFlow<String?>(null)
    val radioAuthError = MutableStateFlow<RadioAuthResult?>(null)
    val radioAuthBusy = MutableStateFlow(false)
    /** Short-lived status line under the controls (e.g. "Bookmark saved at …"). */
    val transientMessage = MutableStateFlow<String?>(null)

    private var currentFile: File? = localPath?.let { File(it) }
    private var chapteredFolder: File? = null
    private var meta: MediaMetadata? = null
    private var pendingRadioStreamUrl: String? = null
    /** Loaded radio stream, for "reconnect at the live edge" on resume. */
    private var radioPlayUrl: String? = null
    private var radioHeaders: Map<String, String>? = null
    private var radioPausedOnce = false
    /** Remote books carry every chapter of every file; filtered per file. */
    private var remoteBookChapters: List<RemoteChapter> = emptyList()
    private var remoteBookFolderPath: String? = null
    /** Guard against persisting a bogus 0 before the media actually loaded. */
    private var loadedOnce = false
    private var transientJob: kotlinx.coroutines.Job? = null

    init {
        speed.value = ServiceLocator.prefs.playbackSpeed.toFloat().coerceIn(0.5f, 2f)
        volume.value = ServiceLocator.prefs.playbackVolume.toFloat()
        engine.onFinished = { handleFinished() }
        scope.launch { engine.durationSec.collect { durationSec.value = it; if (it > 0) loadedOnce = true } }
        scope.launch {
            engine.error.collect { e ->
                if (e != null) error.value = e
            }
        }
        // The master effects toggle applies live, like iOS rebuilding its player.
        scope.launch { ServiceLocator.prefs.effectsEnabledFlow.drop(1).collect { applyEffects() } }
        scope.launch { ServiceLocator.prefs.effectsSettingsChanged.drop(1).collect { applyEffects() } }
        ServiceLocator.sleepTimer.onTimerFired = {
            engine.pause()
            applySeekBackOnPause()
            savePosition()
        }
        MediaSessionHub.useAudioPlayer()
        MediaSessionHub.audioPlayer.handler = this
    }

    fun start() {
        recordRecentAccess()
        scope.launch {
            val f = currentFile
            when {
                isRemote && remoteChaptered -> initRemoteChaptered()
                isRemote -> setupRemote()
                f != null && f.isDirectory && ChapteredFolder.isChaptered(f) -> {
                    isChapteredFolder.value = true
                    chapteredFolder = f
                    initChapteredFolder(f)
                }
                f != null -> setupLocalFile(f, autoPlay = true)
                else -> error.value = ctx.getString(R.string.unsupported_media)
            }
        }
    }

    // --- Setup -------------------------------------------------------------

    private suspend fun setupLocalFile(file: File, autoPlay: Boolean, startSec: Double? = null) {
        currentFile = file
        loadedOnce = false
        chapters.value = emptyList()
        transcript.value = null
        val radio = file.extension.lowercase() == "radio"
        isRadio.value = radio
        if (radio) {
            val streamUrl = withContext(Dispatchers.IO) {
                try { file.readText().trim() } catch (_: Exception) { null }
            }
            if (streamUrl.isNullOrEmpty()) { error.value = ctx.getString(R.string.unsupported_media); return }
            title.value = file.name
            loadRadio(streamUrl, autoPlay)
            return
        }
        meta = metadata.getMetadata(file.absolutePath)
        val resume = startSec ?: meta?.lastPlayedPosition ?: 0.0
        bookmarks.value = meta?.bookmarks ?: emptyList()
        title.value = file.name
        engine.load(file.absolutePath, MediaKind.AUDIOBOOK_LOCAL, resume, null, speed.value, volume.value, file.name)
        applyEffects()
        if (autoPlay) engine.play()
        refreshChapters(file)
        refreshTranscript(file)
    }

    /**
     * Plays an internet-radio stream. Embedded `user:pass@` credentials become a Basic
     * Authorization header (ExoPlayer ignores URL userinfo). Without credentials the
     * stream is preflighted and, if it demands Basic auth, the credential prompt is
     * surfaced instead of failing — mirrors iOS.
     */
    private suspend fun loadRadio(streamUrl: String, autoPlay: Boolean) {
        var playUrl = streamUrl
        var headers: Map<String, String>? = null
        var hasCreds = false
        try {
            val uri = java.net.URI(streamUrl)
            val info = uri.rawUserInfo
            if (!info.isNullOrEmpty()) {
                hasCreds = true
                val decoded = java.net.URLDecoder.decode(info.replace("+", "%2B"), "UTF-8")
                val token = android.util.Base64.encodeToString(
                    decoded.toByteArray(), android.util.Base64.NO_WRAP)
                headers = mapOf("Authorization" to "Basic $token")
                playUrl = java.net.URI(uri.scheme, null, uri.host, uri.port,
                    uri.path, uri.query, uri.fragment).toString()
            }
        } catch (_: Exception) {}

        if (!hasCreds && withContext(Dispatchers.IO) { RadioAuth.requiresBasicAuth(streamUrl) }) {
            pendingRadioStreamUrl = streamUrl
            radioAuthHost.value = try { java.net.URI(streamUrl).host } catch (_: Exception) { null }
            radioAuthError.value = null
            radioAuthRequired.value = true
            return
        }
        radioPlayUrl = playUrl
        radioHeaders = headers
        radioPausedOnce = false
        engine.load(playUrl, MediaKind.RADIO, 0.0, headers, 1.0f, volume.value, title.value)
        applyEffects()
        if (autoPlay) engine.play()
    }

    /**
     * Validates entered credentials against the pending radio stream, writes them back
     * into the `.radio` file as `user:pass@`, then reloads and plays.
     */
    fun submitRadioAuth(user: String, pass: String) {
        val streamUrl = pendingRadioStreamUrl ?: return
        val u = user.trim()
        if (u.isEmpty()) { radioAuthError.value = RadioAuthResult.MISSING_CREDENTIALS; return }
        scope.launch {
            radioAuthError.value = null
            radioAuthBusy.value = true
            val result = withContext(Dispatchers.IO) { RadioAuth.validate(streamUrl, u, pass) }
            radioAuthBusy.value = false
            if (result != RadioAuthResult.OK) { radioAuthError.value = result; return@launch }
            val rebuilt = withContext(Dispatchers.IO) {
                try {
                    val uri = java.net.URI(streamUrl)
                    val updated = java.net.URI(uri.scheme, "$u:$pass", uri.host, uri.port,
                        uri.path, uri.query, uri.fragment).toString()
                    currentFile?.writeText(updated)
                    updated
                } catch (_: Exception) { null }
            }
            radioAuthRequired.value = false
            pendingRadioStreamUrl = null
            if (rebuilt != null) loadRadio(rebuilt, autoPlay = true)
        }
    }

    fun cancelRadioAuth() {
        radioAuthRequired.value = false
        radioAuthError.value = null
        pendingRadioStreamUrl = null
    }

    private suspend fun setupRemote() {
        val url = remoteMediaUrl ?: return
        val client = remoteClient
        val serverPath = client?.serverPath(url)
        title.value = (serverPath ?: url).substringAfterLast('/')
        // One metadata round trip: the saved position and the bookmarks.
        meta = try { metadata.getMetadata(url) } catch (_: Exception) { null }
        bookmarks.value = meta?.bookmarks ?: emptyList()
        engine.load(url, MediaKind.AUDIOBOOK_REMOTE, meta?.lastPlayedPosition ?: 0.0,
            client?.streamHeaders(), speed.value, volume.value, title.value)
        applyEffects()
        engine.play()
        // Remote chapters come from the server's parser (bytes can't be read locally).
        if (client != null && serverPath != null) {
            scope.launch {
                chapters.value = try {
                    ownChapters(client.chapters(serverPath).chapters.orEmpty(), serverPath)
                } catch (_: Exception) { emptyList() }
            }
        }
    }

    /**
     * Opens a remote multi-file book from the server manifest: one request carries the
     * file order with durations, the chapter list, the saved position and bookmarks.
     */
    private suspend fun initRemoteChaptered() {
        val client = remoteClient ?: run { error.value = ctx.getString(R.string.unable_to_load); return }
        val folderUrl = remoteMediaUrl ?: return
        val folderPath = client.serverPath(folderUrl)
            ?: run { error.value = ctx.getString(R.string.unable_to_load); return }
        isChapteredFolder.value = true
        remoteBookFolderPath = folderPath
        val book = try { client.chapteredBook(folderPath) } catch (e: Exception) {
            error.value = e.localizedMessage ?: ctx.getString(R.string.unable_to_load); return
        }
        val files = book.files.orEmpty()
        if (files.isEmpty()) { error.value = ctx.getString(R.string.no_audio_in_folder); return }
        // A file's title is the first chapter that starts in it (DAISY names its chapters).
        val titles = HashMap<String, String>()
        for (c in book.chapters.orEmpty()) {
            val p = c.filePath ?: continue
            if (p !in titles && !c.title.isNullOrBlank()) titles[p] = c.title
        }
        chapteredItems.value = files.map { f ->
            ChapteredItem(f.path, titles[f.path], f.path.substringAfterLast('/'), f.duration, client.mediaUrl(f.path))
        }
        remoteBookChapters = book.chapters.orEmpty()
        chapteredTotalSec.value = book.totalDuration ?: files.sumOf { it.duration }
        chapteredBookmarks.value = book.bookmarks.orEmpty().map { ChapteredBookmark(it.filePath, it.time, it.id) }
        title.value = book.title?.takeIf { it.isNotBlank() } ?: folderPath.substringAfterLast('/')
        // Resume where the book was left, as long as that file is still in it.
        val saved = book.metadata?.currentFilePath
        val start = chapteredItems.value.firstOrNull { it.key == saved }
        playChapteredItem(start ?: chapteredItems.value[0],
            if (start != null) book.metadata?.currentFilePosition ?: 0.0 else 0.0)
    }

    private suspend fun initChapteredFolder(folder: File) {
        val files = withContext(Dispatchers.IO) {
            try { ChapteredFolder.getAudioFiles(folder) } catch (_: Exception) { emptyList() }
        }
        if (files.isEmpty()) { error.value = ctx.getString(R.string.no_audio_in_folder); return }
        val titles = withContext(Dispatchers.IO) { ChapteredFolder.extractDaisyChapterTitles(folder) }
        val bookTitle = withContext(Dispatchers.IO) { ChapteredFolder.extractDaisyBookTitle(folder) }
        val items = withContext(Dispatchers.IO) {
            files.map { f ->
                ChapteredItem(f.absolutePath, titles[f.canonicalPath], f.name,
                    ChapteredFolder.audioDuration(f), f.absolutePath)
            }
        }
        chapteredItems.value = items
        chapteredTotalSec.value = items.sumOf { it.duration }
        title.value = bookTitle ?: folder.name
        val saved = metadata.getChapteredMetadata(folder.absolutePath)
        val savedCanonical = saved?.let { canonical(it.currentFilePath) }
        val start = items.firstOrNull { canonical(it.key) == savedCanonical }
        chapteredBookmarks.value = metadata.getChapteredBookmarks(folder.absolutePath)
        if (saved == null) {
            try {
                metadata.upsertChapteredMetadata(folder.absolutePath, items[0].key, 0.0, chapteredTotalSec.value)
            } catch (_: Exception) {}
        }
        playChapteredItem(start ?: items[0], if (start != null) saved?.currentFilePosition ?: 0.0 else 0.0)
    }

    private fun canonical(path: String): String = try { File(path).canonicalPath } catch (_: Exception) { path }

    private suspend fun playChapteredItem(item: ChapteredItem, startSec: Double) {
        currentChapteredKey.value = item.key
        loadedOnce = false
        if (!isRemote) currentFile = File(item.key)
        recomputeChapteredPrior(item)
        chapters.value = emptyList()
        transcript.value = null
        engine.load(item.playUri, if (isRemote) MediaKind.AUDIOBOOK_REMOTE else MediaKind.AUDIOBOOK_LOCAL,
            startSec, if (isRemote) remoteClient?.streamHeaders() else null,
            speed.value, volume.value, chapteredDisplayTitle(item))
        applyEffects()
        engine.play()
        if (isRemote) {
            // Chapters of this file, already in hand from the manifest.
            chapters.value = remoteBookChapters.filter { it.filePath == item.key }
                .map { Chapter(it.fileStartTime ?: 0.0, it.title) }.sortedBy { it.start }
        } else {
            refreshChapters(File(item.key))
            refreshTranscript(File(item.key))
        }
    }

    /** "Book - Chapter", or just the book title when they're the same. */
    fun chapteredDisplayTitle(item: ChapteredItem?): String {
        val book = title.value
        val chapter = item?.title ?: item?.displayName ?: return book
        return if (chapter == book) book else "$book - $chapter"
    }

    fun chapteredTitleFor(key: String): String {
        val item = chapteredItems.value.firstOrNull { it.key == key || canonical(it.key) == canonical(key) }
        return item?.title ?: item?.displayName ?: key.substringAfterLast('/')
    }

    val currentChapteredItem: ChapteredItem?
        get() = chapteredItems.value.firstOrNull { it.key == currentChapteredKey.value }

    // --- Chapters / transcript --------------------------------------------

    private fun refreshChapters(file: File) {
        scope.launch(Dispatchers.IO) {
            val list = when (file.extension.lowercase()) {
                "mp3" -> Id3Chapters.extract(file)
                "m4a", "m4b", "mp4" -> Mp4Chapters.extract(file)
                else -> emptyList()
            }
            withContext(Dispatchers.Main) {
                if (currentFile?.absolutePath == file.absolutePath) chapters.value = list.sortedBy { it.start }
            }
        }
    }

    private fun refreshTranscript(file: File) {
        scope.launch(Dispatchers.IO) {
            if (!ServiceLocator.prefs.showTranscriptIfAvailable) return@launch
            val sidecar = File(file.parentFile, file.nameWithoutExtension + ".transcript")
            val text = if (sidecar.exists()) sidecar.readText().trim() else null
            withContext(Dispatchers.Main) { transcript.value = text }
        }
    }

    // --- Controls ----------------------------------------------------------

    fun togglePlay() {
        if (engine.isPlaying.value) pausePlayback() else startPlayback()
    }

    private fun startPlayback() {
        ServiceLocator.sleepTimer.resetAndStart()
        val url = radioPlayUrl
        if (isRadio.value && url != null && radioPausedOnce &&
            !ServiceLocator.prefs.radioPauseResumeWithoutRefetch) {
            // Reconnect to the live edge instead of resuming a stale buffer (iOS default).
            engine.load(url, MediaKind.RADIO, 0.0, radioHeaders, 1.0f, volume.value, title.value)
        }
        engine.play()
    }

    private fun pausePlayback() {
        engine.pause()
        if (isRadio.value) radioPausedOnce = true
        ServiceLocator.sleepTimer.pause()
        if (ServiceLocator.prefs.createBookmarkOnPause && !isRadio.value) addBookmark()
        applySeekBackOnPause()
        savePosition()
    }

    /**
     * Rewind a little when playback is paused so resuming replays some context (opt-in;
     * 0 = off). Runs after the pause so nothing is heard at the rewound point, and after the
     * pause bookmark so that marks where the user actually stopped. Clamps at the start of
     * the *current* file — never back into the previous chapter file. Radio has no position.
     */
    private fun applySeekBackOnPause() {
        val back = ServiceLocator.prefs.seekBackOnPause
        if (back <= 0 || isRadio.value) return
        engine.seekTo(maxOf(0.0, engine.currentPositionSec - back))
    }

    // --- Recents -------------------------------------------------------------

    /**
     * Log this open in the Recents list: the local log for local media, the server's
     * `POST /api/recent` for remote media (so it also shows in the web app's Recent tab).
     * The remote post omits the kind on purpose: the server classifies the path itself.
     * Best-effort — opening media never fails on bookkeeping.
     */
    private fun recordRecentAccess() {
        if (isRemote) {
            val client = remoteClient ?: return
            val path = remoteMediaUrl?.let { client.serverPath(it) } ?: return
            ServiceLocator.appScope.launch {
                try { client.recordRecent(path) } catch (_: Exception) {}
            }
        } else {
            val f = currentFile ?: return
            val kind = when {
                f.isDirectory && ChapteredFolder.isChaptered(f) ->
                    if (ChapteredFolder.isDaisyBook(f)) RecentKind.DAISY else RecentKind.CHAPTERED
                f.extension.equals("radio", ignoreCase = true) -> RecentKind.RADIO
                else -> RecentKind.FILE
            }
            ServiceLocator.appScope.launch {
                try { ServiceLocator.recentFiles.record(f, kind) } catch (_: Exception) {}
            }
        }
    }

    // Media session (lock screen, notification, headset, Bluetooth) ---------

    override val isLiveStream: Boolean get() = isRadio.value

    override fun remotePlay() { scope.launch { if (!engine.isPlaying.value) startPlayback() } }

    override fun remotePause() { scope.launch { if (engine.isPlaying.value) pausePlayback() } }

    override fun remoteSkip(forward: Boolean) {
        scope.launch {
            if (isRadio.value) return@launch
            val interval = ServiceLocator.prefs.remoteSeekInterval
            when {
                interval < 0 -> if (forward) nextUnit() else previousUnit()
                else -> seekByInterval(if (forward) interval else -interval)
            }
        }
    }

    /**
     * On-screen rewind/forward. In file/chapter mode the screen passes
     * `-seekInterval` for rewind, so with the -1 sentinel a positive delta is the
     * rewind button — matching iOS `seek(by:)`.
     */
    fun seekBy(delta: Double) {
        if (isRadio.value) return
        if (seekInterval.value < 0) {
            if (delta < 0) nextUnit() else previousUnit()
            return
        }
        seekByInterval(delta)
    }

    private fun seekByInterval(delta: Double) {
        val dur = durationSec.value
        val target = engine.currentPositionSec + delta
        when {
            target <= 0.01 -> engine.seekTo(0.0)
            dur > 0 && target >= dur - 0.01 -> {
                // Like iOS: park at the end and pause — don't trigger an auto-advance.
                engine.seekTo(maxOf(0.0, dur - 0.25))
                engine.pause()
            }
            else -> engine.seekTo(target)
        }
        savePosition()
    }

    fun seekTo(sec: Double) {
        if (isRadio.value) return
        engine.seekTo(sec)
        savePosition()
    }

    private fun nextUnit() {
        when {
            isChapteredFolder.value -> stepChaptered(1)
            chapters.value.isNotEmpty() -> {
                val next = chapters.value.sortedBy { it.start }
                    .firstOrNull { it.start > engine.currentPositionSec + 0.5 }
                if (next != null) engine.seekTo(next.start) else engine.seekTo(durationSec.value)
                savePosition()
            }
            !isRemote -> currentFile?.let { FolderPlaybackQueue.next(it) }?.let { switchToFile(it) }
        }
    }

    private fun previousUnit() {
        when {
            isChapteredFolder.value -> stepChaptered(-1)
            chapters.value.isNotEmpty() -> {
                // >3 s into a chapter restarts it; otherwise go to the previous one.
                val sorted = chapters.value.sortedBy { it.start }
                val cur = engine.currentPositionSec
                var target: Chapter? = null
                sorted.forEachIndexed { i, ch ->
                    if (cur >= ch.start) {
                        target = if (cur - ch.start > 3.0 || i == 0) ch else sorted[i - 1]
                    }
                }
                engine.seekTo(target?.start ?: 0.0)
                savePosition()
            }
            isRemote -> engine.seekTo(0.0)
            else -> {
                val prev = currentFile?.let { FolderPlaybackQueue.previous(it) }
                if (prev != null) switchToFile(prev) else engine.seekTo(0.0)
            }
        }
    }

    private fun stepChaptered(offset: Int) {
        val items = chapteredItems.value
        val idx = items.indexOfFirst { it.key == currentChapteredKey.value }
        val target = items.getOrNull(idx + offset)
        when {
            target != null -> switchToChapteredItem(target)
            offset < 0 -> engine.seekTo(0.0)
        }
    }

    fun switchToChapteredItem(item: ChapteredItem, startSec: Double? = null) {
        saveChapteredPosition()
        scope.launch {
            playChapteredItem(item, startSec ?: 0.0)
            saveChapteredPosition()
        }
    }

    /** Sum the durations of all chaptered files before [item] into chapteredPriorSec. */
    private fun recomputeChapteredPrior(item: ChapteredItem) {
        val items = chapteredItems.value
        val idx = items.indexOfFirst { it.key == item.key }
        chapteredPriorSec.value = if (idx <= 0) 0.0 else items.take(idx).sumOf { it.duration }
    }

    private fun switchToFile(file: File) {
        savePosition()
        scope.launch {
            setupLocalFile(file, autoPlay = true, startSec = 0.0)
            savePositionOverride(file, 0.0)
        }
    }

    private fun handleFinished() {
        if (isChapteredFolder.value) { stepChaptered(1); return }
        if (isRadio.value) return
        val finished = currentFile
        // Reset the finished file to 0 so it reopens at the start, not the end.
        engine.pause()
        engine.seekTo(0.0)
        scope.launch {
            if (isRemote) {
                remoteMediaUrl?.let { url -> savePositionOverrideRemote(url, 0.0) }
            } else if (finished != null) {
                savePositionOverride(finished, 0.0)
                FolderPlaybackQueue.next(finished)?.let { switchToFile(it) }
            }
        }
    }

    fun setSpeed(s: Float) {
        val v = s.coerceIn(0.5f, 2f)
        speed.value = v
        ServiceLocator.prefs.playbackSpeed = v.toDouble()
        engine.setSpeed(v)
    }

    fun setVolume(v: Float) {
        volume.value = v
        ServiceLocator.prefs.playbackVolume = v.toDouble()
        engine.setVolume(v)
    }

    /** Effects apply to local files only — never radio or remote streams (as on iOS). */
    fun applyEffects() {
        val enabled = ServiceLocator.prefs.effectsEnabled && !isRemote && !isRadio.value
        engine.effects.apply(ServiceLocator.effectsStore.load(), enabled)
    }

    // --- Bookmarks ---------------------------------------------------------

    fun addBookmark() {
        if (isRadio.value) return
        val pos = engine.currentPositionSec
        if (isChapteredFolder.value) {
            val folder = chapteredFolderKey() ?: return
            val key = currentChapteredKey.value ?: return
            scope.launch {
                try {
                    metadata.addChapteredBookmark(folder, key, pos)
                    chapteredBookmarks.value = metadata.getChapteredBookmarks(folder)
                    announceBookmark(pos)
                } catch (_: Exception) {}
            }
        } else {
            val list = bookmarks.value.toMutableList()
            if (list.none { abs(it - pos) < 0.5 }) {
                list.add(pos); list.sort()
                bookmarks.value = list
                saveMetadata(list)
                announceBookmark(pos)
            }
        }
    }

    private fun announceBookmark(pos: Double) {
        val msg = ctx.getString(R.string.bookmark_saved_at, formatHMS(ctx, pos))
        transientMessage.value = msg
        transientJob?.cancel()
        transientJob = scope.launch {
            kotlinx.coroutines.delay(2000)
            transientMessage.value = null
        }
        Announcer.announce(msg)
    }

    /** Folder identity for chaptered metadata: local folder path, or the remote folder URL. */
    private fun chapteredFolderKey(): String? =
        if (isRemote) remoteMediaUrl else chapteredFolder?.absolutePath

    fun removeBookmark(time: Double) {
        val list = bookmarks.value.filterNot { abs(it - time) < 0.5 }
        bookmarks.value = list
        saveMetadata(list)
    }

    fun removeChapteredBookmark(bm: ChapteredBookmark) {
        val folder = chapteredFolderKey() ?: return
        scope.launch {
            try {
                metadata.deleteChapteredBookmark(folder, bm.filePath, bm.time)
                chapteredBookmarks.value = metadata.getChapteredBookmarks(folder)
            } catch (_: Exception) {}
        }
    }

    /** "Clear all": every bookmark of a file; for a book, those of the current file (as iOS). */
    fun clearBookmarks() {
        if (isChapteredFolder.value) {
            val folder = chapteredFolderKey() ?: return
            val key = currentChapteredKey.value ?: return
            scope.launch {
                chapteredBookmarks.value.filter { it.filePath == key }.forEach {
                    try { metadata.deleteChapteredBookmark(folder, it.filePath, it.time) } catch (_: Exception) {}
                }
                chapteredBookmarks.value = try { metadata.getChapteredBookmarks(folder) } catch (_: Exception) { emptyList() }
            }
        } else {
            bookmarks.value = emptyList()
            saveMetadata(emptyList())
        }
    }

    fun seekToChapteredBookmark(bm: ChapteredBookmark) {
        val item = chapteredItems.value.firstOrNull { it.key == bm.filePath || canonical(it.key) == canonical(bm.filePath) }
            ?: return
        if (item.key == currentChapteredKey.value) seekTo(bm.time) else switchToChapteredItem(item, bm.time)
    }

    /** Bookmarks in book order (file order, then time). */
    fun sortedChapteredBookmarks(list: List<ChapteredBookmark>): List<ChapteredBookmark> {
        val order = chapteredItems.value.mapIndexed { i, it -> canonical(it.key) to i }.toMap()
        return list.sortedWith(compareBy({ order[canonical(it.filePath)] ?: Int.MAX_VALUE }, { it.time }))
    }

    // --- Persistence -------------------------------------------------------

    fun savePosition() {
        if (isRadio.value) return
        if (isChapteredFolder.value) { saveChapteredPosition(); return }
        val pos = engine.currentPositionSec
        if (!loadedOnce && pos <= 0.0) return
        val dur = durationSec.value.takeIf { it > 0 } ?: meta?.duration
        val m = if (isRemote) {
            MediaMetadata(path = remoteMediaUrl ?: return, lastPlayedPosition = pos, duration = dur,
                isFavorite = meta?.isFavorite ?: false, lastPlayedDate = System.currentTimeMillis())
        } else {
            val file = currentFile ?: return
            MediaMetadata(path = file.absolutePath, lastPlayedPosition = pos, duration = dur,
                isFavorite = meta?.isFavorite ?: false, lastPlayedDate = System.currentTimeMillis(),
                bookmarks = bookmarks.value)
        }
        persistScope.launch {
            try { metadata.upsertMetadata(m) } catch (_: Exception) {}
        }
    }

    /** Explicit bookmark change — replace semantics (remote diffs against the server). */
    private fun saveMetadata(marks: List<Double>) {
        if (isChapteredFolder.value || isRadio.value) return
        val path = if (isRemote) remoteMediaUrl else currentFile?.absolutePath
        path ?: return
        val m = MediaMetadata(
            path = path,
            lastPlayedPosition = engine.currentPositionSec,
            duration = durationSec.value.takeIf { it > 0 } ?: meta?.duration,
            isFavorite = meta?.isFavorite ?: false,
            lastPlayedDate = System.currentTimeMillis(),
            bookmarks = marks
        )
        persistScope.launch {
            try { metadata.upsertMetadata(m, replaceBookmarks = true) } catch (_: Exception) {}
        }
    }

    private suspend fun savePositionOverride(file: File, pos: Double) {
        if (file.extension.equals("radio", true)) return
        val existing = try { metadata.getMetadata(file.absolutePath) } catch (_: Exception) { null }
        try {
            metadata.upsertMetadata(MediaMetadata(
                path = file.absolutePath,
                lastPlayedPosition = pos,
                duration = durationSec.value.takeIf { it > 0 } ?: existing?.duration,
                isFavorite = existing?.isFavorite ?: false,
                lastPlayedDate = System.currentTimeMillis(),
                bookmarks = existing?.bookmarks ?: emptyList()
            ))
        } catch (_: Exception) {}
    }

    private suspend fun savePositionOverrideRemote(url: String, pos: Double) {
        try {
            metadata.upsertMetadata(MediaMetadata(
                path = url, lastPlayedPosition = pos,
                duration = durationSec.value.takeIf { it > 0 } ?: meta?.duration,
                isFavorite = meta?.isFavorite ?: false, lastPlayedDate = System.currentTimeMillis()))
        } catch (_: Exception) {}
    }

    private fun saveChapteredPosition() {
        val folder = chapteredFolderKey() ?: return
        val key = currentChapteredKey.value ?: return
        val pos = engine.currentPositionSec
        if (!loadedOnce && pos <= 0.0) return
        val total = chapteredTotalSec.value
        persistScope.launch {
            try { metadata.upsertChapteredMetadata(folder, key, pos, total) } catch (_: Exception) {}
        }
    }

    fun release() {
        savePosition()
        if (MediaSessionHub.audioPlayer.handler === this) MediaSessionHub.audioPlayer.handler = null
        ServiceLocator.sleepTimer.onTimerFired = null
        engine.onFinished = null
        // Leaving the player ends the session, like iOS clearing Now Playing.
        engine.stop()
        scope.cancel()
    }

    companion object {
        /** Survives this controller's cancellation so the final save lands. */
        private val persistScope = CoroutineScope(Dispatchers.IO + SupervisorJob())

        /**
         * Keep only the chapters belonging to [serverPath], rebased onto that file's
         * timeline (a multi-file response names the sibling file of each chapter).
         * Paths may be relative to the book or the media root: suffix match.
         */
        fun ownChapters(remote: List<RemoteChapter>, serverPath: String): List<Chapter> {
            fun match(a0: String, b0: String): Boolean {
                val a = a0.trim('/'); val b = b0.trim('/')
                return a == b || a.endsWith("/$b") || b.endsWith("/$a")
            }
            val own = remote.filter { c -> c.filePath?.let { match(it, serverPath) } ?: true }
            if (own.none { it.filePath != null }) {
                return own.map { Chapter(it.startTime, it.title) }.sortedBy { it.start }
            }
            val sorted = own.sortedBy { it.startTime }
            val base = sorted.firstOrNull()?.startTime ?: 0.0
            return sorted.map { Chapter(maxOf(0.0, it.startTime - base), it.title) }
        }
    }
}
