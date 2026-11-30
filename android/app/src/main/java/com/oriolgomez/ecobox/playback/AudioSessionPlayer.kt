package com.oriolgomez.ecobox.playback

import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player

/**
 * The player the media session exposes for audio playback. It forwards state from
 * ExoPlayer but routes the transport commands (notification, lock screen, headset,
 * Bluetooth) to the active [PlaybackController], so they behave like the on-screen
 * buttons: sleep timer, bookmark-on-pause and position saving all apply, and
 * skip/next/previous honor the "remote seek interval" setting — the counterpart of
 * the iOS `NowPlayingManager` remote command targets.
 */
class AudioSessionPlayer(player: Player) : ForwardingPlayer(player) {

    interface Handler {
        fun remotePlay()
        fun remotePause()
        /** Skip by the remote seek interval (or by file/chapter when it's -1). */
        fun remoteSkip(forward: Boolean)
        /** Live radio: only play/pause are offered. */
        val isLiveStream: Boolean
    }

    @Volatile var handler: Handler? = null

    override fun play() { handler?.remotePlay() ?: super.play() }

    override fun pause() { handler?.remotePause() ?: super.pause() }

    override fun setPlayWhenReady(playWhenReady: Boolean) {
        val h = handler
        if (h == null) super.setPlayWhenReady(playWhenReady)
        else if (playWhenReady) h.remotePlay() else h.remotePause()
    }

    override fun seekForward() { handler?.remoteSkip(true) ?: super.seekForward() }
    override fun seekBack() { handler?.remoteSkip(false) ?: super.seekBack() }
    override fun seekToNext() { handler?.remoteSkip(true) ?: super.seekToNext() }
    override fun seekToNextMediaItem() { handler?.remoteSkip(true) ?: super.seekToNextMediaItem() }
    override fun seekToPrevious() { handler?.remoteSkip(false) ?: super.seekToPrevious() }
    override fun seekToPreviousMediaItem() { handler?.remoteSkip(false) ?: super.seekToPreviousMediaItem() }

    override fun getAvailableCommands(): Player.Commands {
        val base = super.getAvailableCommands()
        val h = handler ?: return base
        val b = base.buildUpon()
        if (h.isLiveStream) {
            b.removeAll(
                Player.COMMAND_SEEK_FORWARD, Player.COMMAND_SEEK_BACK,
                Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_PREVIOUS,
                Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
                Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM
            )
        } else {
            b.addAll(
                Player.COMMAND_SEEK_FORWARD, Player.COMMAND_SEEK_BACK,
                Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_PREVIOUS
            )
        }
        return b.build()
    }

    override fun isCommandAvailable(command: Int): Boolean = availableCommands.contains(command)
}
