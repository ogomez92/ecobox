package com.oriolgomez.ecobox.books

import android.speech.tts.Voice

/**
 * A TTS voice plus the engine (package) that provides it. Android's [Voice] list is per
 * engine, so the reader keeps the engine alongside to rebind when a voice is chosen.
 */
data class TtsVoiceOption(
    val engine: String,
    val engineLabel: String,
    val voice: Voice
) {
    /** Stable, unique across engines; what the prefs store ("package/voiceName"). */
    val id: String get() = "$engine/${voice.name}"
}
