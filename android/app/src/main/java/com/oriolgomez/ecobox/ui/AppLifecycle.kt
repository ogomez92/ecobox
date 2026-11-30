package com.oriolgomez.ecobox.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.LifecycleOwner

/**
 * Runs [onEvent] for **app** (activity) lifecycle transitions — the iOS `scenePhase`
 * counterpart. Unlike the composable's own lifecycle owner (a navigation entry), it
 * doesn't fire when merely navigating between screens, nor for the state the activity
 * is already in when this enters composition.
 */
@Composable
fun AppLifecycleEffect(event: Lifecycle.Event, onEvent: () -> Unit) {
    val owner = LocalContext.current as? LifecycleOwner ?: return
    val current = rememberUpdatedState(onEvent)
    DisposableEffect(owner, event) {
        var initial = true
        val obs = LifecycleEventObserver { _, e ->
            if (e == event && !initial) current.value()
        }
        owner.lifecycle.addObserver(obs)
        // addObserver replays the events up to the current state synchronously.
        initial = false
        onDispose { owner.lifecycle.removeObserver(obs) }
    }
}
