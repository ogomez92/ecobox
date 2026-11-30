package com.oriolgomez.ecobox.playback

import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.prefs.AppPrefs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/**
 * Sleep timer that pauses playback after a chosen duration.
 * Mirrors iOS SleepTimerService.
 */
class SleepTimer {
    private val prefs: AppPrefs get() = ServiceLocator.prefs
    private val scope = CoroutineScope(Dispatchers.Main)

    private val _isActive = MutableStateFlow(false)
    val isActive: StateFlow<Boolean> = _isActive

    private val _remaining = MutableStateFlow(0)
    val remainingSeconds: StateFlow<Int> = _remaining

    var isEnabled: Boolean
        get() = prefs.sleepTimerEnabled
        set(v) {
            prefs.sleepTimerEnabled = v
            if (!v) stopTimer()
        }

    var selectedDurationSeconds: Int
        // Like iOS: a stored value that isn't offered (e.g. the debug-only 20 s) falls back to 15 min.
        get() = prefs.sleepTimerDuration.takeIf { it in durations() } ?: (15 * 60)
        set(v) { prefs.sleepTimerDuration = v }

    /** Callback fired when the timer reaches zero. */
    var onTimerFired: (() -> Unit)? = null
    /** Callback fired ~15s before the timer fires (for a warning haptic/cue). */
    var onWarning: (() -> Unit)? = null

    private var job: Job? = null
    private var warningFired = false

    companion object {
        private val allDurations = listOf(20, 5 * 60, 10 * 60, 15 * 60, 30 * 60, 60 * 60)
        const val WARNING_THRESHOLD = 15

        /** 20s option only when debug mode is enabled. */
        fun durations(): List<Int> =
            if (ServiceLocator.debugMode) allDurations else allDurations.filter { it >= 60 }
    }

    fun resetAndStart() {
        if (!isEnabled) return
        stopInternal()
        _remaining.value = selectedDurationSeconds
        _isActive.value = true
        warningFired = false
        startTicking()
    }

    fun stopTimer() {
        stopInternal()
        _isActive.value = false
        _remaining.value = 0
    }

    fun pause() = stopInternal()

    fun resume() {
        if (isEnabled && _isActive.value && _remaining.value > 0) startTicking()
    }

    private fun startTicking() {
        job?.cancel()
        job = scope.launch {
            while (_remaining.value > 0) {
                delay(1000)
                val next = _remaining.value - 1
                _remaining.value = next
                if (next == WARNING_THRESHOLD && !warningFired) {
                    warningFired = true
                    onWarning?.invoke()
                }
                if (next <= 0) {
                    isEnabled = false
                    stopTimer()
                    onTimerFired?.invoke()
                    break
                }
            }
        }
    }

    private fun stopInternal() {
        job?.cancel()
        job = null
    }

    fun formattedRemaining(): String {
        val m = _remaining.value / 60
        val s = _remaining.value % 60
        return if (m > 0) String.format("%d:%02d", m, s) else "${s}s"
    }
}
