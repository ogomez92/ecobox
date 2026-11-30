package com.oriolgomez.ecobox.playback

import android.app.PendingIntent
import android.content.Intent
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import com.oriolgomez.ecobox.MainActivity
import com.oriolgomez.ecobox.ServiceLocator

/**
 * Hosts the app's MediaSession so background playback, the media notification and
 * lock-screen / headphone controls work. The exposed player is chosen by
 * [MediaSessionHub] (audio playback or the TTS book reader).
 */
class PlaybackService : MediaSessionService() {

    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        if (!ServiceLocator.initialized) {
            ServiceLocator.init(applicationContext)
        }
        val openApp = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        session = MediaSession.Builder(this, MediaSessionHub.currentPlayer)
            .setSessionActivity(openApp)
            .build()
            .also { MediaSessionHub.attach(it) }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onDestroy() {
        session?.run {
            MediaSessionHub.detach(this)
            release()
        }
        session = null
        super.onDestroy()
    }
}
