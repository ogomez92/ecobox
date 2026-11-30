package com.oriolgomez.ecobox.recorder

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaRecorder
import android.os.Build
import com.oriolgomez.ecobox.ServiceLocator
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** Records audio to an .m4a file. Mirrors iOS AudioRecorderService. */
class AudioRecorder {

    private val _isRecording = MutableStateFlow(false)
    val isRecording: StateFlow<Boolean> = _isRecording

    private val _duration = MutableStateFlow(0.0)
    val duration: StateFlow<Double> = _duration

    private val _error = MutableStateFlow<String?>(null)
    val error: StateFlow<String?> = _error

    var recordingFile: File? = null
        private set

    private var recorder: MediaRecorder? = null
    private val scope = CoroutineScope(Dispatchers.Main)
    private var ticker: Job? = null
    private var startTime = 0L
    private var focusRequest: AudioFocusRequest? = null

    companion object {
        /** True only if some input device actually advertises a 2+ channel capture mode,
         *  instead of unconditionally claiming stereo (iOS probes the mic's data sources). */
        val deviceSupportsStereo: Boolean
            get() = try {
                val am = ServiceLocator.appContext
                    .getSystemService(Context.AUDIO_SERVICE) as AudioManager
                am.getDevices(AudioManager.GET_DEVICES_INPUTS)
                    .any { dev ->
                        // An empty list means "any channel count" for that device.
                        dev.channelCounts.any { it >= 2 } ||
                            (dev.type == android.media.AudioDeviceInfo.TYPE_BUILTIN_MIC && dev.channelCounts.isEmpty())
                    }
            } catch (_: Exception) {
                false
            }
    }

    private fun generateFileName(): String {
        val fmt = SimpleDateFormat("yyyy-MM-dd_HH-mm-ss", Locale.US)
        val prefix = ServiceLocator.appContext.getString(com.oriolgomez.ecobox.R.string.recording_prefix).trim()
        return "$prefix ${fmt.format(Date())}.m4a"
    }

    fun startRecording(directory: File, stereo: Boolean): File? {
        _error.value = null
        val dest = File(directory, generateFileName())
        requestFocus()
        try {
            @Suppress("DEPRECATION")
            val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S)
                MediaRecorder(ServiceLocator.appContext) else MediaRecorder()
            rec.setAudioSource(MediaRecorder.AudioSource.MIC)
            rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            rec.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            rec.setAudioSamplingRate(48000)
            // Fall back to mono if stereo capture isn't actually supported.
            val channels = if (stereo && deviceSupportsStereo) 2 else 1
            rec.setAudioChannels(channels)
            rec.setAudioEncodingBitRate(128_000 * channels)
            rec.setOutputFile(dest.absolutePath)
            rec.prepare()
            rec.start()
            recorder = rec
            recordingFile = dest
            _isRecording.value = true
            _duration.value = 0.0
            startTime = System.currentTimeMillis()
            ticker = scope.launch {
                while (_isRecording.value) {
                    _duration.value = (System.currentTimeMillis() - startTime) / 1000.0
                    delay(500)
                }
            }
            return dest
        } catch (e: Exception) {
            _error.value = e.localizedMessage ?: ""
            try { recorder?.release() } catch (_: Exception) {}
            recorder = null
            abandonFocus()
            return null
        }
    }

    fun stopRecording(onDone: (() -> Unit)? = null) {
        ticker?.cancel()
        _isRecording.value = false
        try {
            recorder?.stop()
        } catch (_: Exception) {
        }
        try { recorder?.release() } catch (_: Exception) {}
        recorder = null
        abandonFocus()
        onDone?.invoke()
    }

    private fun audioManager(): AudioManager =
        ServiceLocator.appContext.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    /** Take transient audio focus so other playback pauses while recording (iOS pauses playback). */
    private fun requestFocus() {
        try {
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                ).build()
            audioManager().requestAudioFocus(req)
            focusRequest = req
        } catch (_: Exception) {
        }
    }

    private fun abandonFocus() {
        focusRequest?.let { try { audioManager().abandonAudioFocusRequest(it) } catch (_: Exception) {} }
        focusRequest = null
    }
}
