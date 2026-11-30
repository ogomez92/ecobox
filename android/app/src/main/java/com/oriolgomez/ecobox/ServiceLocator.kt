package com.oriolgomez.ecobox

import android.content.Context
import com.oriolgomez.ecobox.data.EcoboxDatabase
import com.oriolgomez.ecobox.data.LocalMetadataRepository
import com.oriolgomez.ecobox.effects.EffectsSettingsStore
import com.oriolgomez.ecobox.playback.PlaybackEngine
import com.oriolgomez.ecobox.playback.SleepTimer
import com.oriolgomez.ecobox.prefs.AppPrefs
import com.oriolgomez.ecobox.remote.RemoteServerStore
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableSharedFlow
import java.io.File

/** Lightweight global dependency holder, initialized in [EcoboxApp]. */
object ServiceLocator {
    lateinit var appContext: Context private set
    lateinit var prefs: AppPrefs private set
    lateinit var db: EcoboxDatabase private set
    lateinit var metadataRepo: LocalMetadataRepository private set
    lateinit var effectsStore: EffectsSettingsStore private set
    lateinit var remoteStore: RemoteServerStore private set
    lateinit var sleepTimer: SleepTimer private set
    lateinit var playbackEngine: PlaybackEngine private set
    /** Local "recently opened" log (the Recents screen). */
    lateinit var recentFiles: com.oriolgomez.ecobox.recent.RecentFilesStore private set

    /** Root of the on-device media library (browsable via USB). */
    lateinit var libraryRoot: File private set

    /** Directory share-target intents drop incoming files into. */
    lateinit var incomingDir: File private set

    /** App-wide "library changed" event bus — emit after imports/recordings/downloads. */
    val libraryChanged = MutableSharedFlow<Unit>(extraBufferCapacity = 8)

    /** App-lifetime scope for best-effort background work that must outlive a screen
     *  (e.g. server sign-out lock requests that shouldn't be cancelled by navigation). */
    val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /** In-memory debug flag (resets on process death). */
    @Volatile var debugMode: Boolean = false

    @Volatile var initialized: Boolean = false
        private set

    fun init(context: Context) {
        if (initialized) return
        appContext = context.applicationContext
        prefs = AppPrefs(appContext)
        db = EcoboxDatabase.get(appContext)
        metadataRepo = LocalMetadataRepository(db.metadataDao())
        effectsStore = EffectsSettingsStore(prefs)
        remoteStore = RemoteServerStore(appContext, prefs)
        sleepTimer = SleepTimer()
        sleepTimer.onWarning = { com.oriolgomez.ecobox.util.Haptics.sleepWarning(appContext) }
        playbackEngine = PlaybackEngine(appContext)

        val docs = appContext.getExternalFilesDir(null) ?: appContext.filesDir
        libraryRoot = File(docs, "Library").apply { if (!exists()) mkdirs() }
        incomingDir = File(appContext.cacheDir, "incoming").apply { if (!exists()) mkdirs() }
        recentFiles = com.oriolgomez.ecobox.recent.RecentFilesStore(libraryRoot, appContext.filesDir)

        // Clean up leftover temp zips on launch.
        File(appContext.cacheDir, "ecobox_zips").deleteRecursively()
        initialized = true
    }

    fun notifyLibraryChanged() {
        libraryChanged.tryEmit(Unit)
    }
}
