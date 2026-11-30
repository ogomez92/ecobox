package com.oriolgomez.ecobox.util

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.LocalView
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow

/**
 * App-wide spoken announcements for TalkBack — the Android counterpart of iOS
 * `AccessibilityNotification.Announcement(...).post()`. Anything (view models,
 * background services) can [announce]; [AnnouncementHost], placed once at the root
 * of the UI, delivers it through the window's view.
 */
object Announcer {
    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = 16)
    val messages: SharedFlow<String> = _messages

    fun announce(message: String) {
        if (message.isNotBlank()) _messages.tryEmit(message)
    }
}

@Suppress("DEPRECATION")
@Composable
fun AnnouncementHost() {
    val view = LocalView.current
    LaunchedEffect(view) {
        Announcer.messages.collect { view.announceForAccessibility(it) }
    }
}
