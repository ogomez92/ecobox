package com.oriolgomez.ecobox.effects

import com.google.gson.Gson
import com.oriolgomez.ecobox.prefs.AppPrefs

enum class BandType { lowShelf, highShelf, parametric, highPass }

data class EQBandSetting(
    val type: BandType,
    var frequency: Float,
    var bandwidth: Float,
    var gain: Float,
    var bypass: Boolean
)

enum class EffectsPreset(val key: String) {
    flat("flat"),
    dialogBoost("dialogBoost"),
    bassBoost("bassBoost"),
    trebleBoost("trebleBoost");

    /** Applies preset gains to the band list, mirroring iOS EffectsPreset.apply. */
    fun apply(bands: List<EQBandSetting>) {
        when (this) {
            flat -> bands.forEach { it.gain = 0f }
            dialogBoost -> bands.forEach {
                val f = it.frequency
                it.gain = when {
                    f < 200 -> -2f
                    f in 800f..4000f -> 3f
                    else -> 0f
                }
            }
            bassBoost -> bands.forEach {
                val f = it.frequency
                it.gain = if (f <= 150) 4f else if (f <= 400) 2f else 0f
            }
            trebleBoost -> bands.forEach {
                val f = it.frequency
                it.gain = if (f >= 6000) 4f else if (f >= 3000) 2f else 0f
            }
        }
    }
}

/** Reverb presets (subset of iOS AVAudioUnitReverbPreset raw values). */
object ReverbPresets {
    const val SMALL_ROOM = 0
    const val MEDIUM_ROOM = 1
    const val LARGE_ROOM = 2
    const val MEDIUM_HALL = 3
    const val PLATE = 5
    val options = listOf(SMALL_ROOM, MEDIUM_ROOM, LARGE_ROOM, PLATE, MEDIUM_HALL)
}

data class EffectsSettings(
    var eqEnabled: Boolean = true,
    var eqBands: MutableList<EQBandSetting> = defaultBands(),
    var lastPreset: String? = EffectsPreset.flat.key,
    var compressorEnabled: Boolean = false,
    var compressorThreshold: Float = -18f,
    var compressorHeadRoom: Float = 6f,
    var compressorAttack: Float = 0.01f,
    var compressorRelease: Float = 0.1f,
    var compressorRatio: Float = 3.0f,
    var lowCutEnabled: Boolean = false,
    var lowCutFrequency: Float = 80f,
    var reverbEnabled: Boolean = true,
    var reverbWetDryMix: Float = 25f,
    var reverbPreset: Int = ReverbPresets.SMALL_ROOM
) {
    fun usingAnyEffect() = eqEnabled || lowCutEnabled || reverbEnabled || compressorEnabled

    companion object {
        fun defaultBands(): MutableList<EQBandSetting> = mutableListOf(
            EQBandSetting(BandType.highPass, 80f, 0.5f, 0f, true),
            EQBandSetting(BandType.lowShelf, 100f, 0.7f, 0f, false),
            EQBandSetting(BandType.parametric, 300f, 1.0f, 0f, false),
            EQBandSetting(BandType.parametric, 1000f, 1.0f, 0f, false),
            EQBandSetting(BandType.parametric, 3000f, 1.0f, 0f, false),
            EQBandSetting(BandType.highShelf, 10000f, 0.7f, 0f, false)
        )
    }
}

/** Loads/saves EffectsSettings as JSON in AppPrefs (key "effects.settings"). */
class EffectsSettingsStore(private val prefs: AppPrefs) {
    private val gson = Gson()

    fun load(): EffectsSettings {
        val json = prefs.effectsSettingsJson
        if (json.isBlank()) return EffectsSettings()
        return try {
            gson.fromJson(json, EffectsSettings::class.java) ?: EffectsSettings()
        } catch (_: Exception) {
            EffectsSettings()
        }
    }

    fun save(settings: EffectsSettings) {
        prefs.effectsSettingsJson = gson.toJson(settings)
    }
}
