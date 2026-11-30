package com.oriolgomez.ecobox.books

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import androidx.core.content.ContextCompat
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.playback.MediaSessionHub
import com.oriolgomez.ecobox.playback.TtsBookPlayer
import com.oriolgomez.ecobox.util.Announcer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.text.Normalizer
import java.util.Locale

/**
 * The TTS counterpart of the audio [com.oriolgomez.ecobox.playback.PlaybackController]
 * — a self-contained reader for a converted book (port of iOS `BookReaderViewModel`
 * and the web app's `reader.svelte.ts`).
 *
 * Engine is Android [TextToSpeech]. Position is a chunk (sentence) index; "seek"
 * means speak a different sentence. The whole chunk list is loaded once and
 * play/pause/seek/find are in-memory. Lock-screen / headset control and background
 * reading go through the app's media session ([TtsBookPlayer]).
 *
 * Quirks mirrored from iOS / web:
 *  - rate/voice can't be retuned mid-utterance → re-speak the current sentence;
 *  - "pause" = stop + remember index (index-stable);
 *  - utterance ids guard against stale callbacks (previews never advance).
 */
class BookReaderController(
    private val context: Context,
    private val provider: BookReadingProvider
) : TtsBookPlayer.Callbacks {

    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    // --- Observable state --------------------------------------------------
    val title = MutableStateFlow("")
    val locale = MutableStateFlow("en")
    val chunks = MutableStateFlow<List<Chunk>>(emptyList())
    val currentChunkIndex = MutableStateFlow(0)
    val isPlaying = MutableStateFlow(false)
    val isLoading = MutableStateFlow(true)
    val errorMessage = MutableStateFlow<String?>(null)
    /** Character range being spoken within the current chunk (for highlight), or null. */
    val spokenRange = MutableStateFlow<IntRange?>(null)
    val rate = MutableStateFlow(clampRate(ServiceLocator.prefs.ttsRate.toFloat()))
    val voiceName = MutableStateFlow<String?>(null)
    val voices = MutableStateFlow<List<Voice>>(emptyList())
    val bookmarks = MutableStateFlow<List<BookBookmark>>(emptyList())

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingPlayWhenReady = false
    /** The utterance currently being read; anything else (previews, stale) is ignored. */
    private var bookUtteranceId: String? = null
    private var utteranceSeq = 0
    private var lastSaveTime = 0L
    private var positionSavedForNavigation = false
    private var rateRestartJob: Job? = null

    private val sessionPlayer = TtsBookPlayer().also { it.callbacks = this }

    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    /**
     * Set when a phone call / assistant / alarm cut the reading off (transient focus loss),
     * so it picks up again once focus comes back — like iOS resuming on `.shouldResume`.
     */
    private var resumeAfterInterruption = false

    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        scope.launch {
            when (change) {
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
                AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> if (isPlaying.value) {
                    // Keep focus so the GAIN callback arrives; no rewind, no bookmark.
                    haltSpeech()
                    resumeAfterInterruption = true
                }
                AudioManager.AUDIOFOCUS_GAIN -> if (resumeAfterInterruption) {
                    resumeAfterInterruption = false
                    play()
                }
                AudioManager.AUDIOFOCUS_LOSS -> {
                    resumeAfterInterruption = false
                    if (isPlaying.value) haltSpeech()
                    abandonFocus()
                }
            }
        }
    }
    private val focusRequest: AudioFocusRequest =
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build()
            )
            .setOnAudioFocusChangeListener(focusListener)
            .build()
    private var hasFocus = false

    private val noisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context?, intent: Intent?) {
            if (intent?.action != AudioManager.ACTION_AUDIO_BECOMING_NOISY) return
            // Headphones / Bluetooth gone: stop, and never restart onto the speaker.
            resumeAfterInterruption = false
            if (isPlaying.value) pause()
        }
    }
    private var noisyRegistered = false

    // --- Derived -----------------------------------------------------------

    val totalChunks: Int get() = chunks.value.size

    val currentChunk: Chunk? get() = chunks.value.getOrNull(currentChunkIndex.value)

    val progress: Float
        get() = if (chunks.value.isEmpty()) 0f
        else (currentChunkIndex.value + 1).toFloat() / chunks.value.size

    /** The nearest preceding heading — the "chapter title" readout. */
    fun currentHeading(index: Int = currentChunkIndex.value): String {
        val list = chunks.value
        if (list.isEmpty()) return ""
        var i = minOf(index, list.size - 1)
        while (i >= 0) {
            if (list[i].type == ChunkType.HEADING) return list[i].text
            i--
        }
        return ""
    }

    // --- Loading -----------------------------------------------------------

    fun load() {
        positionSavedForNavigation = false
        isLoading.value = true
        errorMessage.value = null
        currentChunkIndex.value = 0
        isPlaying.value = false
        rate.value = clampRate(ServiceLocator.prefs.ttsRate.toFloat())
        initTts()
        scope.launch {
            val content = try {
                provider.loadContent()
            } catch (_: Exception) {
                errorMessage.value = context.getString(R.string.book_load_failed)
                isLoading.value = false
                return@launch
            }
            title.value = content.title
            locale.value = content.locale.ifEmpty { "en" }
            chunks.value = content.chunks
            launch { provider.recordRecentAccess() }

            val saved = provider.loadPosition()
            if (saved >= 0 && saved < content.chunks.size) currentChunkIndex.value = saved
            bookmarks.value = provider.loadBookmarks()
            resolveVoices()
            isLoading.value = false
            // Take over the media session (lock screen / notification / headset).
            ServiceLocator.playbackEngine.pause()
            MediaSessionHub.useBookPlayer(sessionPlayer)
            updateNowPlaying()
        }
    }

    private fun initTts() {
        if (tts != null) return
        tts = TextToSpeech(context.applicationContext) { status ->
            scope.launch {
                ttsReady = status == TextToSpeech.SUCCESS
                if (!ttsReady) {
                    errorMessage.value = context.getString(R.string.tts_unavailable)
                    return@launch
                }
                tts?.setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                tts?.setOnUtteranceProgressListener(progressListener)
                resolveVoices()
                if (pendingPlayWhenReady) {
                    pendingPlayWhenReady = false
                    play()
                }
            }
        }
    }

    private val progressListener = object : UtteranceProgressListener() {
        override fun onStart(utteranceId: String?) {}

        override fun onDone(utteranceId: String?) {
            scope.launch { handleDone(utteranceId) }
        }

        @Deprecated("Deprecated in Java")
        override fun onError(utteranceId: String?) {
            scope.launch { handleDone(utteranceId) }
        }

        override fun onError(utteranceId: String?, errorCode: Int) {
            scope.launch { handleDone(utteranceId) }
        }

        override fun onRangeStart(utteranceId: String?, start: Int, end: Int, frame: Int) {
            scope.launch {
                if (utteranceId != null && utteranceId == bookUtteranceId && end > start) {
                    spokenRange.value = start until end
                }
            }
        }
    }

    private fun handleDone(utteranceId: String?) {
        if (utteranceId == null || utteranceId != bookUtteranceId) return
        if (currentChunkIndex.value < chunks.value.size - 1) {
            currentChunkIndex.value = currentChunkIndex.value + 1
            throttledSavePosition()
            speakCurrent()
        } else {
            isPlaying.value = false
            bookUtteranceId = null
            spokenRange.value = null
            updateNowPlaying()
            savePosition()
            abandonFocus()
        }
    }

    /** Populate the device voice list and resolve the saved/default voice for this locale. */
    private fun resolveVoices() {
        val engine = tts ?: return
        if (!ttsReady) return
        val all = try { engine.voices?.toList().orEmpty() } catch (_: Exception) { emptyList() }
        val usable = all.filter { v ->
            !v.features.orEmpty().contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED)
        }.sortedWith(compareBy({ it.locale.toLanguageTag() }, { it.name }))
        voices.value = usable
        val saved = ServiceLocator.prefs.ttsVoice.ifEmpty { null }
        if (saved != null && usable.any { it.name == saved }) {
            voiceName.value = saved
            return
        }
        val current = voiceName.value
        if (current != null && usable.any { it.name == current }) return
        val base = locale.value.lowercase()
        val lang = base.take(2)
        // Prefer an exact locale match, then the language; offline and higher quality first.
        val ranked = compareBy<Voice>({ it.isNetworkConnectionRequired }, { -it.quality })
        voiceName.value =
            usable.filter { it.locale.toLanguageTag().lowercase().startsWith(base) }.sortedWith(ranked).firstOrNull()?.name
                ?: usable.filter { it.locale.language.lowercase() == lang }.sortedWith(ranked).firstOrNull()?.name
                ?: engine.defaultVoice?.name
                ?: usable.firstOrNull()?.name
    }

    // --- Playback ----------------------------------------------------------

    private fun applyVoiceAndRate(engine: TextToSpeech, name: String? = voiceName.value) {
        val voice = voices.value.firstOrNull { it.name == name }
        if (voice != null) {
            engine.voice = voice
        } else {
            engine.language = Locale.forLanguageTag(locale.value)
        }
        engine.setSpeechRate(rate.value)
    }

    /** Speak the current chunk; [handleDone] chains to the next on completion. */
    private fun speakCurrent() {
        val engine = tts
        val chunk = chunks.value.getOrNull(currentChunkIndex.value)
        if (chunk == null) { isPlaying.value = false; updateNowPlaying(); return }
        if (engine == null || !ttsReady) {
            pendingPlayWhenReady = true
            isPlaying.value = true
            updateNowPlaying()
            return
        }
        requestFocus()
        engine.stop() // clears any queued/preview utterance
        applyVoiceAndRate(engine)
        val id = "book-${++utteranceSeq}"
        bookUtteranceId = id
        isPlaying.value = true
        spokenRange.value = null
        engine.speak(chunk.text, TextToSpeech.QUEUE_FLUSH, Bundle(), id)
        updateNowPlaying()
    }

    fun play() {
        if (chunks.value.isEmpty()) return
        errorMessage.value = null
        resumeAfterInterruption = false
        // Book reading and audio playback share the session — never talk over a file.
        ServiceLocator.playbackEngine.pause()
        MediaSessionHub.useBookPlayer(sessionPlayer)
        speakCurrent()
    }

    /**
     * Stop speaking and keep the index. Shared by the user's pause and by the system cutting
     * playback off (a transient interruption keeps audio focus so it can resume).
     */
    private fun haltSpeech() {
        pendingPlayWhenReady = false
        isPlaying.value = false
        bookUtteranceId = null
        tts?.stop()
        spokenRange.value = null
        updateNowPlaying()
        savePosition()
    }

    /** Pause = stop + keep the index. */
    fun pause() {
        resumeAfterInterruption = false
        val wasPlaying = isPlaying.value
        // Bookmark before the rewind below, so it marks where the user actually stopped.
        if (ServiceLocator.prefs.createBookmarkOnPause) addBookmarkAtCurrentIfNeeded()
        // Only a pause that really stopped the reading rewinds; a second pause command
        // (lock screen, headset) must not walk further back each time.
        if (wasPlaying) currentChunkIndex.value = indexAfterPauseRewind()
        haltSpeech() // saves the (rewound) position
        abandonFocus()
    }

    /**
     * Where the "rewind on pause" setting leaves the position. Resuming re-speaks the current
     * sentence from its start, so "one sentence" means the one before it; "one paragraph" is
     * the start of this paragraph, or of the previous one when the pause landed on a
     * paragraph's first sentence.
     */
    private fun indexAfterPauseRewind(): Int {
        val list = chunks.value
        val idx = currentChunkIndex.value
        val cur = list.getOrNull(idx) ?: return idx
        return when (ServiceLocator.prefs.bookSeekBackOnPause) {
            "sentence" -> maxOf(0, idx - 1)
            "paragraph" -> {
                val first = list.firstOrNull { it.para == cur.para }
                if (first != null && first.i < idx) return first.i
                val prev = list.lastOrNull { it.para < cur.para } ?: return 0
                list.firstOrNull { it.para == prev.para }?.i ?: 0
            }
            else -> idx
        }
    }

    fun togglePlayPause() { if (isPlaying.value) pause() else play() }

    /** Move to a chunk; resume reading from there if we were playing. */
    fun seekToChunk(index: Int, resume: Boolean? = null) {
        val list = chunks.value
        if (list.isEmpty()) return
        val shouldResume = resume ?: isPlaying.value
        currentChunkIndex.value = index.coerceIn(0, list.size - 1)
        if (shouldResume) {
            speakCurrent()
        } else {
            bookUtteranceId = null
            tts?.stop()
            isPlaying.value = false
            spokenRange.value = null
        }
        updateNowPlaying()
        savePosition()
    }

    fun next() = seekToChunk(currentChunkIndex.value + 1)
    fun prev() = seekToChunk(currentChunkIndex.value - 1)

    fun nextParagraph() {
        val cur = currentChunk ?: return
        chunks.value.firstOrNull { it.para > cur.para }?.let { seekToChunk(it.i) }
    }

    fun prevParagraph() {
        val cur = currentChunk ?: return
        val list = chunks.value
        val firstOfCurrent = list.firstOrNull { it.para == cur.para }
        // Past the first sentence of this paragraph → jump to its start first.
        if (firstOfCurrent != null && currentChunkIndex.value > firstOfCurrent.i) {
            seekToChunk(firstOfCurrent.i); return
        }
        val prev = list.lastOrNull { it.para < cur.para }
        val first = prev?.let { p -> list.firstOrNull { it.para == p.para } }
        seekToChunk(first?.i ?: 0)
    }

    /** Jump to the next heading chunk (lands on the title itself). */
    fun nextHeading() {
        val list = chunks.value
        for (i in (currentChunkIndex.value + 1) until list.size) {
            if (list[i].type == ChunkType.HEADING) { seekToChunk(i); return }
        }
    }

    /** Inside a section → its heading; already on it → the previous one. */
    fun prevHeading() {
        val list = chunks.value
        if (list.isEmpty()) return
        var curHeading = -1
        var i = minOf(currentChunkIndex.value, list.size - 1)
        while (i >= 0) { if (list[i].type == ChunkType.HEADING) { curHeading = i; break }; i-- }
        if (curHeading >= 0 && curHeading < currentChunkIndex.value) { seekToChunk(curHeading); return }
        var j = (if (curHeading >= 0) curHeading else currentChunkIndex.value) - 1
        while (j >= 0) { if (list[j].type == ChunkType.HEADING) { seekToChunk(j); return }; j-- }
        seekToChunk(0)
    }

    // --- Rate & voice ------------------------------------------------------

    fun setRate(newRate: Float) {
        rate.value = clampRate(newRate)
        ServiceLocator.prefs.ttsRate = rate.value.toDouble()
        // Debounce (the slider fires rapidly), then re-speak so the new rate is audible.
        rateRestartJob?.cancel()
        rateRestartJob = scope.launch {
            delay(250)
            if (isPlaying.value) speakCurrent() else previewVoice(voiceName.value)
        }
    }

    fun setVoice(name: String) {
        voiceName.value = name
        ServiceLocator.prefs.ttsVoice = name
        if (isPlaying.value) speakCurrent() else previewVoice(name)
    }

    /** Distinct voice languages (BCP-47), sorted — for the voice selector's language picker. */
    val availableLanguages: List<String>
        get() = voices.value.map { it.locale.toLanguageTag() }.distinct().sorted()

    /** Preview a voice at the current rate without changing selection or play state. */
    fun preview(name: String) = previewVoice(name)

    private fun previewVoice(name: String?) {
        val engine = tts ?: return
        if (!ttsReady) return
        bookUtteranceId = null
        engine.stop()
        applyVoiceAndRate(engine, name)
        engine.speak(context.getString(R.string.voice_preview_sample), TextToSpeech.QUEUE_FLUSH,
            Bundle(), "preview-${++utteranceSeq}")
    }

    // --- Find in book ------------------------------------------------------

    fun find(query: String): Pair<List<Chunk>, Int> {
        val q = fold(query.trim())
        if (q.isEmpty()) return emptyList<Chunk>() to 0
        val matches = chunks.value.filter { fold(it.text).contains(q) }
        return matches.take(100) to matches.size
    }

    // --- Bookmarks ---------------------------------------------------------

    val isCurrentChunkBookmarked: Boolean
        get() = bookmarks.value.any { it.chunkIndex == currentChunkIndex.value }

    /** Bookmark the current sentence, or remove it if already bookmarked. */
    fun toggleBookmarkAtCurrent() {
        val index = currentChunkIndex.value
        if (bookmarks.value.any { it.chunkIndex == index }) {
            bookmarks.value = bookmarks.value.filterNot { it.chunkIndex == index }
            scope.launch { provider.deleteBookmark(index); reloadBookmarks() }
            Announcer.announce(context.getString(R.string.bookmark_removed))
        } else {
            bookmarks.value = (bookmarks.value + BookBookmark(index, null)).sortedBy { it.chunkIndex }
            scope.launch { provider.addBookmark(index, null); reloadBookmarks() }
            Announcer.announce(context.getString(R.string.bookmark_added))
        }
    }

    /** Add a bookmark here unless one exists (the "bookmark on pause" setting never toggles off). */
    fun addBookmarkAtCurrentIfNeeded() {
        val index = currentChunkIndex.value
        if (bookmarks.value.any { it.chunkIndex == index }) return
        bookmarks.value = (bookmarks.value + BookBookmark(index, null)).sortedBy { it.chunkIndex }
        scope.launch { provider.addBookmark(index, null); reloadBookmarks() }
        Announcer.announce(context.getString(R.string.bookmark_added))
    }

    fun removeBookmark(b: BookBookmark) {
        bookmarks.value = bookmarks.value.filterNot { it.chunkIndex == b.chunkIndex }
        scope.launch { provider.deleteBookmark(b.chunkIndex); reloadBookmarks() }
    }

    /** Row text for a bookmark — its label, else the bookmarked sentence. */
    fun previewText(b: BookBookmark): String =
        b.label?.takeIf { it.isNotEmpty() } ?: chunks.value.getOrNull(b.chunkIndex)?.text.orEmpty()

    private suspend fun reloadBookmarks() {
        bookmarks.value = provider.loadBookmarks()
    }

    // --- Position persistence ----------------------------------------------

    fun savePosition() {
        if (positionSavedForNavigation) return
        val index = currentChunkIndex.value
        val total = chunks.value.size
        if (total == 0) return
        ServiceLocator.appScope.launch { provider.savePosition(index, total) }
    }

    private fun throttledSavePosition() {
        if (positionSavedForNavigation) return
        val now = System.currentTimeMillis()
        if (now - lastSaveTime < SAVE_THROTTLE_MS) return
        lastSaveTime = now
        savePosition()
    }

    /** Call when the reader screen goes away: stop speech, release the session, flush. */
    fun teardown() {
        val wasSaved = positionSavedForNavigation
        val index = currentChunkIndex.value
        val total = chunks.value.size
        positionSavedForNavigation = true
        bookUtteranceId = null
        pendingPlayWhenReady = false
        isPlaying.value = false
        rateRestartJob?.cancel()
        tts?.stop()
        tts?.shutdown()
        tts = null
        abandonFocus()
        sessionPlayer.callbacks = null
        sessionPlayer.update("", "", 0, 0, false)
        MediaSessionHub.useAudioPlayer()
        if (!wasSaved && total > 0) {
            ServiceLocator.appScope.launch { provider.savePosition(index, total) }
        }
        scope.cancel()
    }

    // --- Media session -----------------------------------------------------

    private fun updateNowPlaying() {
        sessionPlayer.update(
            title = title.value,
            heading = currentHeading(),
            totalChunks = chunks.value.size,
            chunkIndex = currentChunkIndex.value,
            playing = isPlaying.value
        )
    }

    override fun onPlay() { if (!isPlaying.value) play() }
    override fun onPause() { resumeAfterInterruption = false; if (isPlaying.value) pause() }
    override fun onNextChunk() = next()
    override fun onPrevChunk() = prev()
    override fun onNextHeading() = nextHeading()
    override fun onPrevHeading() = prevHeading()
    override fun onSeekToChunk(index: Int) = seekToChunk(index)

    private fun requestFocus() {
        if (!hasFocus) {
            hasFocus = audioManager.requestAudioFocus(focusRequest) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
        if (!noisyRegistered) {
            ContextCompat.registerReceiver(
                context.applicationContext, noisyReceiver,
                IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
                ContextCompat.RECEIVER_NOT_EXPORTED
            )
            noisyRegistered = true
        }
    }

    private fun abandonFocus() {
        if (hasFocus) {
            audioManager.abandonAudioFocusRequest(focusRequest)
            hasFocus = false
        }
        if (noisyRegistered) {
            try { context.applicationContext.unregisterReceiver(noisyReceiver) } catch (_: Exception) {}
            noisyRegistered = false
        }
    }

    companion object {
        private const val SAVE_THROTTLE_MS = 5_000L

        fun clampRate(r: Float): Float = if (!r.isFinite() || r <= 0f) 1f else r.coerceIn(0.5f, 2.0f)

        /** Case- and accent-insensitive folding for find. */
        fun fold(s: String): String =
            Normalizer.normalize(s, Normalizer.Form.NFD)
                .replace(Regex("\\p{M}+"), "")
                .lowercase()
    }
}
