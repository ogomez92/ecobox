package com.oriolgomez.ecobox.playback

import androidx.media3.common.Player
import androidx.media3.session.MediaSession
import com.oriolgomez.ecobox.ServiceLocator

/**
 * Owns which [Player] the app's single media session exposes: the audio player
 * (ExoPlayer behind [AudioSessionPlayer]) or the TTS book reader ([TtsBookPlayer]).
 * Main thread only.
 */
object MediaSessionHub {
    val audioPlayer: AudioSessionPlayer by lazy { AudioSessionPlayer(ServiceLocator.playbackEngine.exoPlayer) }

    private var session: MediaSession? = null
    private var active: Player? = null

    /** The player a newly created session should start with. */
    val currentPlayer: Player get() = active ?: audioPlayer

    fun attach(session: MediaSession) {
        this.session = session
        if (session.player !== currentPlayer) session.player = currentPlayer
    }

    fun detach(session: MediaSession) {
        if (this.session === session) this.session = null
    }

    fun useBookPlayer(player: Player) {
        active = player
        session?.let { if (it.player !== player) it.player = player }
    }

    fun useAudioPlayer() {
        active = audioPlayer
        session?.let { if (it.player !== audioPlayer) it.player = audioPlayer }
    }
}
