package com.oriolgomez.ecobox.prefs

import android.content.Context
import android.content.SharedPreferences
import kotlinx.coroutines.flow.MutableStateFlow

/**
 * Persisted app settings. Keys mirror the iOS @AppStorage/UserDefaults keys exactly
 * so behavior stays identical.
 */
class AppPrefs(context: Context) {
    private val sp: SharedPreferences =
        context.getSharedPreferences("ecobox_prefs", Context.MODE_PRIVATE)

    // Observable flows for values the UI mutates live.
    val effectsEnabledFlow = MutableStateFlow(getBool(KEY_EFFECTS_ENABLED, false))
    val effectsSettingsChanged = MutableStateFlow(0)

    fun getBool(key: String, def: Boolean) = sp.getBoolean(key, def)
    fun setBool(key: String, value: Boolean) {
        sp.edit().putBoolean(key, value).apply()
        if (key == KEY_EFFECTS_ENABLED) effectsEnabledFlow.value = value
    }

    fun getDouble(key: String, def: Double) =
        java.lang.Double.longBitsToDouble(sp.getLong(key, java.lang.Double.doubleToRawLongBits(def)))
    fun setDouble(key: String, value: Double) {
        sp.edit().putLong(key, java.lang.Double.doubleToRawLongBits(value)).apply()
    }

    fun getInt(key: String, def: Int) = sp.getInt(key, def)
    fun setInt(key: String, value: Int) { sp.edit().putInt(key, value).apply() }

    fun getString(key: String, def: String) = sp.getString(key, def) ?: def
    fun setString(key: String, value: String) { sp.edit().putString(key, value).apply() }

    // Typed accessors -------------------------------------------------------

    var effectsEnabled: Boolean
        get() = getBool(KEY_EFFECTS_ENABLED, false)
        set(v) = setBool(KEY_EFFECTS_ENABLED, v)

    var showTranscriptIfAvailable: Boolean
        get() = getBool(KEY_SHOW_TRANSCRIPT, true)
        set(v) = setBool(KEY_SHOW_TRANSCRIPT, v)

    var announceTranscriptSpeech: Boolean
        get() = getBool(KEY_ANNOUNCE_TRANSCRIPT, false)
        set(v) = setBool(KEY_ANNOUNCE_TRANSCRIPT, v)

    var createBookmarkOnPause: Boolean
        get() = getBool(KEY_BOOKMARK_ON_PAUSE, false)
        set(v) = setBool(KEY_BOOKMARK_ON_PAUSE, v)

    var radioPauseResumeWithoutRefetch: Boolean
        get() = getBool(KEY_RADIO_NO_REFETCH, false)
        set(v) = setBool(KEY_RADIO_NO_REFETCH, v)

    var remoteSeekInterval: Double
        get() = getDouble(KEY_REMOTE_SEEK, 30.0)
        set(v) = setDouble(KEY_REMOTE_SEEK, v)

    var playbackSpeed: Double
        get() = getDouble(KEY_PLAYBACK_SPEED, 1.0)
        set(v) = setDouble(KEY_PLAYBACK_SPEED, v)

    var playbackVolume: Double
        get() = getDouble(KEY_PLAYBACK_VOLUME, 1.0)
        set(v) = setDouble(KEY_PLAYBACK_VOLUME, v)

    var sortOption: String
        get() = getString(KEY_SORT_OPTION, "Name A-Z")
        set(v) = setString(KEY_SORT_OPTION, v)

    var sleepTimerEnabled: Boolean
        get() = getBool(KEY_SLEEP_ENABLED, false)
        set(v) = setBool(KEY_SLEEP_ENABLED, v)

    var sleepTimerDuration: Int
        get() = getInt(KEY_SLEEP_DURATION, 15 * 60)
        set(v) = setInt(KEY_SLEEP_DURATION, v)

    var remoteBaseURL: String
        get() = getString(KEY_REMOTE_BASE_URL, "")
        set(v) = setString(KEY_REMOTE_BASE_URL, v)

    var remoteUsername: String
        get() = getString(KEY_REMOTE_USERNAME, "")
        set(v) = setString(KEY_REMOTE_USERNAME, v)

    var remoteIsActive: Boolean
        get() = getBool(KEY_REMOTE_ACTIVE, false)
        set(v) = setBool(KEY_REMOTE_ACTIVE, v)

    /** JSON-encoded `[SavedRemoteSession]` (same key as iOS). */
    var remoteSavedSessions: String
        get() = getString(KEY_REMOTE_SAVED_SESSIONS, "")
        set(v) = setString(KEY_REMOTE_SAVED_SESSIONS, v)

    /** Global default TTS reading rate (0.5…2.0, 1.0 = normal). */
    var ttsRate: Double
        get() = getDouble(KEY_TTS_RATE, 1.0)
        set(v) = setDouble(KEY_TTS_RATE, v)

    /** Device-local chosen TTS voice name (voices differ per device). */
    var ttsVoice: String
        get() = getString(KEY_TTS_VOICE, "")
        set(v) = setString(KEY_TTS_VOICE, v)

    /** Seconds to rewind when audio playback is paused (0 = off), iOS `seekBackOnPause`. */
    var seekBackOnPause: Double
        get() = getDouble(KEY_SEEK_BACK_ON_PAUSE, 0.0)
        set(v) = setDouble(KEY_SEEK_BACK_ON_PAUSE, v)

    /** Book reader rewind on pause: "off" | "sentence" | "paragraph". */
    var bookSeekBackOnPause: String
        get() = getString(KEY_BOOK_SEEK_BACK_ON_PAUSE, "off")
        set(v) = setString(KEY_BOOK_SEEK_BACK_ON_PAUSE, v)

    /**
     * Opt-in auto-conversion of raw EPUB / DOCX / TXT files (off by default: a successful
     * conversion deletes the original file).
     */
    var autoConvertBooks: Boolean
        get() = getBool(KEY_AUTO_CONVERT_BOOKS, false)
        set(v) = setBool(KEY_AUTO_CONVERT_BOOKS, v)

    var effectsSettingsJson: String
        get() = getString(KEY_EFFECTS_SETTINGS, "")
        set(v) {
            setString(KEY_EFFECTS_SETTINGS, v)
            effectsSettingsChanged.value = effectsSettingsChanged.value + 1
        }

    companion object {
        const val KEY_EFFECTS_ENABLED = "effectsEnabled"
        const val KEY_SHOW_TRANSCRIPT = "showTranscriptIfAvailable"
        const val KEY_ANNOUNCE_TRANSCRIPT = "announceTranscriptSpeech"
        const val KEY_BOOKMARK_ON_PAUSE = "createBookmarkOnPause"
        const val KEY_RADIO_NO_REFETCH = "radioPauseResumeWithoutRefetch"
        const val KEY_REMOTE_SEEK = "remoteSeekInterval"
        const val KEY_PLAYBACK_SPEED = "playbackSpeed"
        const val KEY_PLAYBACK_VOLUME = "playbackVolume"
        const val KEY_SORT_OPTION = "sortOption"
        const val KEY_SLEEP_ENABLED = "sleepTimerEnabled"
        const val KEY_SLEEP_DURATION = "sleepTimerDurationV2"
        const val KEY_REMOTE_BASE_URL = "remoteBaseURL"
        const val KEY_REMOTE_USERNAME = "remoteUsername"
        const val KEY_REMOTE_ACTIVE = "remoteIsActive"
        const val KEY_EFFECTS_SETTINGS = "effects.settings"
        const val KEY_REMOTE_SAVED_SESSIONS = "remoteSavedSessions"
        const val KEY_TTS_RATE = "ttsRate"
        const val KEY_TTS_VOICE = "ecobox-tts-voice"
        const val KEY_SEEK_BACK_ON_PAUSE = "seekBackOnPause"
        const val KEY_BOOK_SEEK_BACK_ON_PAUSE = "bookSeekBackOnPause"
        const val KEY_AUTO_CONVERT_BOOKS = "autoConvertBooks"
    }
}
