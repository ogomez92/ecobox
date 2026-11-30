package com.oriolgomez.ecobox.transcription

import java.io.File
import java.util.Locale

data class TranscriptSegment(val text: String, val start: Double, val duration: Double)

class TranscriptionException(message: String) : Exception(message)

data class LanguageInfo(val code: String, val localizedName: String, val onDevice: Boolean)

/**
 * Speech-to-text over a local audio file.
 *
 * Android has no built-in offline file-transcription engine equivalent to iOS's
 * Speech framework, so the engine reports unavailability gracefully. The full UI
 * flow (language picker, progress, error) is preserved. Drop in an on-device ASR
 * engine (Vosk / Whisper) here to make it functional.
 */
object TranscriptionService {

    private val commonLocales = listOf(
        "es-ES", "en-US", "en-GB", "fr-FR", "pl-PL", "el-GR", "de-DE",
        "it-IT", "pt-PT", "pt-BR", "ca-ES", "nl-NL", "ru-RU"
    )

    fun loadLanguageInfos(): List<LanguageInfo> =
        commonLocales.map { code ->
            val loc = Locale.forLanguageTag(code)
            LanguageInfo(code, loc.getDisplayName(loc).replaceFirstChar { it.uppercase() }, false)
        }.sortedBy { it.localizedName.lowercase() }

    /** Transcript sidecar file next to [audio]. */
    fun transcriptSidecar(audio: File): File =
        File(audio.parentFile, audio.nameWithoutExtension + ".transcript")

    interface Controller {
        fun cancel()
    }

    /**
     * Streaming transcription. [onUpdate] receives (progressFraction, partialText).
     * [onDone] receives the joined transcript or null on error; [onError] the message.
     */
    fun startStreaming(
        languageCode: String,
        audio: File,
        onUpdate: (Double, String) -> Unit,
        onDone: (String?) -> Unit,
        onError: (String) -> Unit
    ): Controller {
        // No offline file-ASR engine available — report cleanly.
        onError(
            "On-device transcription is not available on this device. " +
                "Install a speech engine to enable it."
        )
        onDone(null)
        return object : Controller {
            override fun cancel() {}
        }
    }
}
