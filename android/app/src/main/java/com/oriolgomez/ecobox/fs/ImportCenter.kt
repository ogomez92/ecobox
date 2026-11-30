package com.oriolgomez.ecobox.fs

import android.content.Context
import android.net.Uri
import com.oriolgomez.ecobox.ServiceLocator
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

/**
 * Imports files handed to the app by other apps (share / open-in) on the app scope,
 * publishing progress so the UI can show the same full-screen progress + cancel as
 * iOS `ImportOverlayModel`.
 */
object ImportCenter {
    data class State(val progress: FileImportService.Progress?, val cancelling: Boolean)

    private val _state = MutableStateFlow<State?>(null)
    /** Non-null while an incoming import runs. */
    val state: StateFlow<State?> = _state

    private var job: Job? = null

    fun start(context: Context, uris: List<Uri>) {
        if (uris.isEmpty()) return
        val appCtx = context.applicationContext
        val previous = job
        job = ServiceLocator.appScope.launch {
            previous?.join()
            _state.value = State(null, false)
            try {
                FileImportService.importUris(appCtx, uris, ServiceLocator.libraryRoot) { p ->
                    _state.value = State(p, _state.value?.cancelling ?: false)
                }
            } catch (_: Exception) {
                // cancelled or failed: importUris already rolled back what it created
            } finally {
                _state.value = null
            }
        }
    }

    fun cancel() {
        _state.value = _state.value?.copy(cancelling = true)
        job?.cancel()
    }
}
