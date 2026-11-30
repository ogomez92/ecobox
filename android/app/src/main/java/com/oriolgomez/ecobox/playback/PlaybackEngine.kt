package com.oriolgomez.ecobox.playback

import android.content.Context
import android.net.Uri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.analytics.AnalyticsListener
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import com.oriolgomez.ecobox.model.MediaKind
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/**
 * Thin ExoPlayer wrapper. Replaces the iOS MediaPlayer/EngineMediaPlayer/AVPlayerMediaPlayer
 * trio — ExoPlayer streams HTTP, decodes local files, and tracks position itself.
 */
class PlaybackEngine(context: Context) {

    val effects = EffectsController()

    private val _isPlaying = MutableStateFlow(false)
    val isPlaying: StateFlow<Boolean> = _isPlaying

    private val _positionSec = MutableStateFlow(0.0)
    val positionSec: StateFlow<Double> = _positionSec

    private val _durationSec = MutableStateFlow(0.0)
    val durationSec: StateFlow<Double> = _durationSec

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error

    /** Fired when the current item plays to its end. */
    var onFinished: (() -> Unit)? = null

    private val scope = CoroutineScope(Dispatchers.Main)
    private var ticker: Job? = null

    /** Mutable HTTP data source factory — request headers are updated before each remote load. */
    private val httpFactory = DefaultHttpDataSource.Factory()
        .setAllowCrossProtocolRedirects(true)
        .setConnectTimeoutMs(20_000)

    val exoPlayer: ExoPlayer = ExoPlayer.Builder(context)
        .setHandleAudioBecomingNoisy(true)
        .setMediaSourceFactory(
            DefaultMediaSourceFactory(DefaultDataSource.Factory(context, httpFactory))
        )
        .build()
        .apply {
            setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
                /* handleAudioFocus = */ true
            )
            addListener(object : Player.Listener {
                override fun onIsPlayingChanged(playing: Boolean) {
                    _isPlaying.value = playing
                }
                override fun onPlaybackStateChanged(state: Int) {
                    if (state == Player.STATE_READY) {
                        val d = duration
                        _durationSec.value = if (d == C.TIME_UNSET) 0.0 else d / 1000.0
                    }
                    if (state == Player.STATE_ENDED) {
                        _isPlaying.value = false
                        onFinished?.invoke()
                    }
                }
                override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
                    _error.value = error.localizedMessage
                }
            })
            addAnalyticsListener(object : AnalyticsListener {
                override fun onAudioSessionIdChanged(
                    eventTime: AnalyticsListener.EventTime,
                    audioSessionId: Int
                ) {
                    effects.attach(audioSessionId)
                }
            })
        }

    /** Loads media and seeks to [startSec]. Does not auto-play. */
    fun load(
        uri: String,
        kind: MediaKind,
        startSec: Double,
        headers: Map<String, String>?,
        speed: Float,
        volume: Float,
        title: String? = null
    ) {
        _error.value = null
        _durationSec.value = 0.0
        _positionSec.value = if (kind == MediaKind.RADIO) 0.0 else maxOf(0.0, startSec)
        httpFactory.setDefaultRequestProperties(headers ?: emptyMap())
        // Title for the media notification / lock screen (iOS Now Playing title).
        val item = MediaItem.Builder()
            .setUri(Uri.parse(uri))
            .setMediaMetadata(
                androidx.media3.common.MediaMetadata.Builder()
                    .setTitle(title ?: Uri.parse(uri).lastPathSegment)
                    .build()
            )
            .build()
        exoPlayer.setMediaItem(item)
        exoPlayer.prepare()
        exoPlayer.volume = volume.coerceIn(0f, 1f)
        exoPlayer.playbackParameters = PlaybackParameters(speed.coerceIn(0.5f, 2f))
        if (startSec > 0 && kind != MediaKind.RADIO) {
            exoPlayer.seekTo((startSec * 1000).toLong())
        }
        startTicker()
    }

    fun play() { exoPlayer.play() }
    fun pause() { exoPlayer.pause() }

    fun stop() {
        ticker?.cancel()
        exoPlayer.stop()
        exoPlayer.clearMediaItems()
        _isPlaying.value = false
    }

    fun seekTo(sec: Double) {
        val d = _durationSec.value
        val clamped = if (d > 0) sec.coerceIn(0.0, d) else maxOf(0.0, sec)
        exoPlayer.seekTo((clamped * 1000).toLong())
        _positionSec.value = clamped
    }

    fun seekBy(delta: Double) = seekTo(_positionSec.value + delta)

    fun setSpeed(speed: Float) {
        exoPlayer.playbackParameters = PlaybackParameters(speed.coerceIn(0.5f, 2f))
    }

    fun setVolume(volume: Float) {
        exoPlayer.volume = volume.coerceIn(0f, 1f)
    }

    val currentPositionSec: Double
        get() = exoPlayer.currentPosition / 1000.0

    private fun startTicker() {
        ticker?.cancel()
        ticker = scope.launch {
            while (true) {
                _positionSec.value = exoPlayer.currentPosition / 1000.0
                val d = exoPlayer.duration
                if (d != C.TIME_UNSET && d > 0) _durationSec.value = d / 1000.0
                delay(500)
            }
        }
    }

    fun release() {
        ticker?.cancel()
        effects.release()
        exoPlayer.release()
    }
}
