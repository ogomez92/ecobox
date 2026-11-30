package com.oriolgomez.ecobox.ui

import androidx.annotation.StringRes
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator

/**
 * One-time tutorial tips shown as a plain dialog the first time a feature is used —
 * port of iOS `TutorialTips`. A dialog is deliberate for accessibility: TalkBack moves
 * focus into it and reads title + message. Seen-state persists under the same
 * `tutorial.seen.<id>` keys as iOS.
 */
enum class TutorialTip(val id: String, @StringRes val title: Int, @StringRes val message: Int) {
    RECORDING("recording", R.string.tip_recording_title, R.string.tip_recording_msg),
    PLAYBACK("playback", R.string.tip_playback_title, R.string.tip_playback_msg),
    REMOTE_LIBRARY("remoteLibrary", R.string.tip_remote_title, R.string.tip_remote_msg),
    EFFECTS("effects", R.string.sound_effects, R.string.tip_effects_msg),
    BACKUP("backup", R.string.backup_menu, R.string.tip_backup_msg),
    ADD_CONTENT("addContent", R.string.add_content, R.string.tip_add_content_msg),
    WEB_SERVER("webServer", R.string.web_server, R.string.tip_web_server_msg),
    /** One-time "book conversion is beta" notice, shown the first time any conversion starts. */
    BOOK_BETA("bookBeta", R.string.tip_book_beta_title, R.string.tip_book_beta_msg);

    private val key get() = "tutorial.seen.$id"

    val hasBeenSeen: Boolean get() = ServiceLocator.prefs.getBool(key, false)

    /** True exactly once per tip (ever); marks it seen. */
    fun consume(): Boolean {
        if (hasBeenSeen) return false
        ServiceLocator.prefs.setBool(key, true)
        return true
    }
}

/** Presents [tip] once, the first time this composable appears while [condition] is true. */
@Composable
fun TutorialTipHost(tip: TutorialTip, condition: Boolean = true, onDismiss: () -> Unit = {}) {
    var show by remember { mutableStateOf(false) }
    LaunchedEffect(condition) {
        if (condition && tip.consume()) show = true
    }
    if (show) TutorialTipDialog(tip) { show = false; onDismiss() }
}

@Composable
fun TutorialTipDialog(tip: TutorialTip, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(tip.title)) },
        text = { Text(stringResource(tip.message)) },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.got_it)) } }
    )
}
