package com.oriolgomez.ecobox.playback

import com.oriolgomez.ecobox.effects.BandType

import android.media.audiofx.DynamicsProcessing
import android.media.audiofx.Equalizer
import android.media.audiofx.PresetReverb
import android.os.Build
import com.oriolgomez.ecobox.effects.EffectsSettings
import com.oriolgomez.ecobox.effects.ReverbPresets

/**
 * Applies the audio-effects chain (EQ, low-cut, reverb, compressor) onto an
 * ExoPlayer audio session id using Android's audiofx APIs.
 *
 * Android's effects are coarser than iOS's AVAudioEngine units, so EQ bands are
 * mapped onto the nearest hardware bands and the compressor uses DynamicsProcessing.
 */
class EffectsController {
    private var sessionId: Int = 0
    private var equalizer: Equalizer? = null
    private var reverb: PresetReverb? = null
    private var dynamics: DynamicsProcessing? = null

    private var lastSettings: EffectsSettings? = null
    private var lastEnabled: Boolean = false

    fun attach(audioSessionId: Int) {
        if (audioSessionId == sessionId && equalizer != null) return
        release()
        sessionId = audioSessionId
        if (audioSessionId == 0) return
        try {
            equalizer = Equalizer(0, audioSessionId)
            reverb = PresetReverb(0, audioSessionId)
        } catch (_: Exception) {
        }
        lastSettings?.let { apply(it, lastEnabled) }
    }

    fun apply(settings: EffectsSettings, enabled: Boolean) {
        lastSettings = settings
        lastEnabled = enabled
        applyEq(settings, enabled)
        applyReverb(settings, enabled)
        applyCompressor(settings, enabled)
    }

    private fun applyEq(s: EffectsSettings, enabled: Boolean) {
        val eq = equalizer ?: return
        try {
            if (!enabled || (!s.eqEnabled && !s.lowCutEnabled)) {
                eq.enabled = false
                return
            }
            eq.enabled = true
            val range = eq.bandLevelRange // [min, max] millibel
            val min = range[0].toInt()
            val max = range[1].toInt()
            val numBands = eq.numberOfBands.toInt()
            for (hw in 0 until numBands) {
                val centerHz = eq.getCenterFreq(hw.toShort()) / 1000.0 // mHz -> Hz
                // Low cut: hard-attenuate bands below the cutoff.
                if (s.lowCutEnabled && centerHz < s.lowCutFrequency) {
                    eq.setBandLevel(hw.toShort(), min.toShort())
                    continue
                }
                if (!s.eqEnabled) {
                    eq.setBandLevel(hw.toShort(), 0)
                    continue
                }
                // Nearest logical band by frequency — never the high-pass, which is not a gain
                // band (mapping to it silenced the low shelf on 60 Hz hardware bands).
                val band = s.eqBands.filter { it.type != BandType.highPass }
                    .minByOrNull { kotlin.math.abs(it.frequency - centerHz) }
                val gainDb = if (band != null && !band.bypass) band.gain else 0f
                val millibel = (gainDb * 100).toInt().coerceIn(min, max)
                eq.setBandLevel(hw.toShort(), millibel.toShort())
            }
        } catch (_: Exception) {
        }
    }

    private fun applyReverb(s: EffectsSettings, enabled: Boolean) {
        val rv = reverb ?: return
        try {
            if (!enabled || !s.reverbEnabled) {
                rv.enabled = false
                return
            }
            val preset = when (s.reverbPreset) {
                ReverbPresets.SMALL_ROOM -> PresetReverb.PRESET_SMALLROOM
                ReverbPresets.MEDIUM_ROOM -> PresetReverb.PRESET_MEDIUMROOM
                ReverbPresets.LARGE_ROOM -> PresetReverb.PRESET_LARGEROOM
                ReverbPresets.MEDIUM_HALL -> PresetReverb.PRESET_MEDIUMHALL
                ReverbPresets.PLATE -> PresetReverb.PRESET_PLATE
                else -> PresetReverb.PRESET_SMALLROOM
            }
            rv.preset = preset
            rv.enabled = true
        } catch (_: Exception) {
        }
    }

    private fun applyCompressor(s: EffectsSettings, enabled: Boolean) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.P) return
        try {
            if (!enabled || !s.compressorEnabled) {
                dynamics?.enabled = false
                return
            }
            if (dynamics == null && sessionId != 0) {
                val cfg = DynamicsProcessing.Config.Builder(
                    DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION,
                    2, // channels
                    false, 0,
                    false, 0,
                    false, 0,
                    true   // limiter stage
                ).build()
                dynamics = DynamicsProcessing(0, sessionId, cfg)
            }
            val dp = dynamics ?: return
            val ratio = s.compressorRatio.coerceIn(1f, 8f)
            for (ch in 0 until 2) {
                val limiter = dp.getLimiterByChannelIndex(ch)
                limiter.isEnabled = true
                limiter.threshold = s.compressorThreshold
                limiter.ratio = ratio
                limiter.attackTime = s.compressorAttack * 1000f // ms
                limiter.releaseTime = s.compressorRelease * 1000f
                dp.setLimiterAllChannelsTo(limiter)
            }
            dp.enabled = true
        } catch (_: Exception) {
        }
    }

    /** Compressor is available on API 28+. */
    fun isCompressorAvailable(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P

    fun release() {
        try { equalizer?.release() } catch (_: Exception) {}
        try { reverb?.release() } catch (_: Exception) {}
        try { dynamics?.release() } catch (_: Exception) {}
        equalizer = null
        reverb = null
        dynamics = null
    }
}
