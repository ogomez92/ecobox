package com.oriolgomez.ecobox.playback

import android.os.Looper
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture

/**
 * A Media3 [Player] facade over the TTS book reader so the media notification,
 * lock screen, headset and Bluetooth buttons drive book reading — the counterpart of
 * iOS `NowPlayingManager.configureBook`.
 *
 * Position is expressed in **chunks**: the "duration" is the chunk count (one chunk =
 * one second on the scrubber) and the position is the current chunk index. Next /
 * previous jump headings (chapters); fast-forward / rewind step one sentence.
 */
class TtsBookPlayer(looper: Looper = Looper.getMainLooper()) : SimpleBasePlayer(looper) {

    interface Callbacks {
        fun onPlay()
        fun onPause()
        fun onNextChunk()
        fun onPrevChunk()
        fun onNextHeading()
        fun onPrevHeading()
        fun onSeekToChunk(index: Int)
    }

    var callbacks: Callbacks? = null

    private var title: String = ""
    private var heading: String = ""
    private var totalChunks: Int = 0
    private var chunkIndex: Int = 0
    private var playing: Boolean = false

    /** Push the reader's current state to the session. Call on the main thread. */
    fun update(title: String, heading: String, totalChunks: Int, chunkIndex: Int, playing: Boolean) {
        this.title = title
        this.heading = heading
        this.totalChunks = totalChunks
        this.chunkIndex = chunkIndex
        this.playing = playing
        invalidateState()
    }

    override fun getState(): State {
        val commands = Player.Commands.Builder().addAll(
            Player.COMMAND_PLAY_PAUSE,
            Player.COMMAND_SEEK_TO_NEXT,
            Player.COMMAND_SEEK_TO_PREVIOUS,
            Player.COMMAND_SEEK_FORWARD,
            Player.COMMAND_SEEK_BACK,
            Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM,
            Player.COMMAND_GET_CURRENT_MEDIA_ITEM,
            Player.COMMAND_GET_METADATA,
            Player.COMMAND_GET_TIMELINE
        ).build()
        val builder = State.Builder()
            .setAvailableCommands(commands)
            .setPlayWhenReady(playing, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
            .setSeekBackIncrementMs(1000)
            .setSeekForwardIncrementMs(1000)
        if (totalChunks <= 0) {
            return builder.setPlaybackState(Player.STATE_IDLE).build()
        }
        val metadata = MediaMetadata.Builder()
            .setTitle(heading.ifEmpty { title })
            .setAlbumTitle(title)
            .setArtist(title)
            .build()
        val item = MediaItemData.Builder("ecobox-book")
            .setMediaItem(MediaItem.Builder().setMediaId("ecobox-book").setMediaMetadata(metadata).build())
            .setMediaMetadata(metadata)
            .setDurationUs(totalChunks * 1_000_000L)
            .setIsSeekable(true)
            .build()
        return builder
            .setPlaylist(listOf(item))
            .setCurrentMediaItemIndex(0)
            .setContentPositionMs(chunkIndex * 1000L)
            .setPlaybackState(Player.STATE_READY)
            .build()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        if (playWhenReady) callbacks?.onPlay() else callbacks?.onPause()
        return Futures.immediateVoidFuture()
    }

    override fun handleSeek(mediaItemIndex: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        when (seekCommand) {
            Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> callbacks?.onNextHeading()
            Player.COMMAND_SEEK_TO_PREVIOUS, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> callbacks?.onPrevHeading()
            Player.COMMAND_SEEK_FORWARD -> callbacks?.onNextChunk()
            Player.COMMAND_SEEK_BACK -> callbacks?.onPrevChunk()
            else -> if (positionMs >= 0) callbacks?.onSeekToChunk((positionMs / 1000L).toInt())
        }
        return Futures.immediateVoidFuture()
    }

    override fun handleStop(): ListenableFuture<*> {
        callbacks?.onPause()
        return Futures.immediateVoidFuture()
    }
}
