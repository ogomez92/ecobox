package com.oriolgomez.ecobox.util

import android.content.Context
import android.os.Build
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.view.HapticFeedbackConstants
import android.view.View
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalView

/**
 * Centralized haptics — the Android counterpart of iOS `Haptics`. View-based feedback
 * follows the system "touch feedback" setting; [sleepWarning] uses the vibrator
 * because it fires with no screen interaction.
 */
class Haptics(private val view: View) {
    /** Play: a noticeable pulse. */
    fun playPulse() = perform(HapticFeedbackConstants.LONG_PRESS)
    /** Pause: a softer pulse. */
    fun pauseSoftPulse() = perform(HapticFeedbackConstants.VIRTUAL_KEY)
    /** Back / forward: a tight "twist". */
    fun twist() = perform(HapticFeedbackConstants.KEYBOARD_TAP)
    /** Confirming a value change. */
    fun confirm() = perform(if (Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM else HapticFeedbackConstants.LONG_PRESS)
    /** Saving a marker. */
    fun markSaved() = confirm()
    /** Selection change in a list / slider. */
    fun selectionChanged() = perform(HapticFeedbackConstants.CLOCK_TICK)

    private fun perform(constant: Int) {
        view.performHapticFeedback(constant)
    }

    companion object {
        /** Strong warning for the sleep timer: five rigid pulses, 200 ms apart. */
        fun sleepWarning(context: Context) {
            val vibrator: Vibrator? = if (Build.VERSION.SDK_INT >= 31) {
                (context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            if (vibrator?.hasVibrator() != true) return
            val timings = longArrayOf(0, 60, 140, 60, 140, 60, 140, 60, 140, 60)
            try {
                vibrator.vibrate(VibrationEffect.createWaveform(timings, -1))
            } catch (_: Exception) {}
        }
    }
}

@Composable
fun rememberHaptics(): Haptics {
    val view = LocalView.current
    return remember(view) { Haptics(view) }
}
