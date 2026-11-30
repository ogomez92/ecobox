package com.oriolgomez.ecobox.ui.screens

import android.Manifest
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.FiberManualRecord
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.recorder.AudioRecorder
import com.oriolgomez.ecobox.ui.TutorialTip
import com.oriolgomez.ecobox.ui.TutorialTipDialog
import com.oriolgomez.ecobox.util.formatHMS
import androidx.activity.compose.BackHandler
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import java.io.File

@Composable
fun RecordingScreen(stereo: Boolean, path: String, nav: NavHostController) {
    val recorder = remember { AudioRecorder() }
    val isRecording by recorder.isRecording.collectAsState()
    val duration by recorder.duration.collectAsState()
    val error by recorder.error.collectAsState()
    var permissionDenied by remember { mutableStateOf(false) }
    var stopping by remember { mutableStateOf(false) }

    val permLauncher = rememberLauncherForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            // Record into the folder the user is browsing (like iOS), not the library root.
            val dir = File(path).takeIf { it.isDirectory } ?: ServiceLocator.libraryRoot
            if (recorder.startRecording(dir, stereo) == null && error == null) {
                // could not start
            }
        } else permissionDenied = true
    }

    // Like iOS: the first time, recording starts only after the tip is dismissed.
    var showTip by remember { mutableStateOf(TutorialTip.RECORDING.consume()) }
    LaunchedEffect(showTip) {
        if (!showTip) permLauncher.launch(Manifest.permission.RECORD_AUDIO)
    }

    fun stop() {
        if (!isRecording || stopping) return
        stopping = true
        recorder.stopRecording {
            ServiceLocator.notifyLibraryChanged()
            nav.popBackStack()
        }
    }

    // Leaving by Back still finalizes the file (the recorder must never keep running).
    BackHandler(enabled = isRecording && !stopping) { stop() }
    DisposableEffect(Unit) {
        onDispose {
            if (recorder.isRecording.value) recorder.stopRecording { ServiceLocator.notifyLibraryChanged() }
        }
    }
    val context = LocalContext.current
    val recordingLabel = stringResource(if (stereo) R.string.recording_stereo else R.string.recording)
    val stopLabel = stringResource(R.string.stop_recording)
    val durationA11y = "${stringResource(R.string.duration)}: ${formatHMS(context, duration)}"

    Box(
        Modifier.fillMaxSize()
            .background(Color.Red.copy(alpha = 0.12f))
            .clickable(onClickLabel = stopLabel) { stop() }
            .semantics(mergeDescendants = true) {
                contentDescription = "$recordingLabel. $durationA11y"
            },
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(20.dp)) {
            Icon(Icons.Default.FiberManualRecord, null,
                Modifier.size(80.dp), tint = Color.Red)
            Text(stringResource(if (stereo) R.string.recording_stereo else R.string.recording),
                style = MaterialTheme.typography.headlineSmall)
            Text(formatDuration(duration), fontSize = 40.sp, fontFamily = FontFamily.Monospace)
            Text(stringResource(R.string.tap_anywhere_stop),
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (stopping) {
            Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.3f)),
                contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = Color.White)
            }
        }
    }

    if (permissionDenied) {
        AlertDialog(
            onDismissRequest = { nav.popBackStack() },
            title = { Text(stringResource(R.string.mic_unavailable)) },
            text = { Text(stringResource(R.string.mic_permission_msg)) },
            confirmButton = {
                TextButton(onClick = { nav.popBackStack() }) { Text(stringResource(R.string.ok)) }
            }
        )
    }
    if (showTip) TutorialTipDialog(TutorialTip.RECORDING) { showTip = false }

    error?.let { msg ->
        AlertDialog(
            onDismissRequest = { nav.popBackStack() },
            title = { Text(stringResource(R.string.recording_error)) },
            text = { Text(msg.ifBlank { stringResource(R.string.could_not_start_recording) }) },
            confirmButton = {
                TextButton(onClick = { nav.popBackStack() }) { Text(stringResource(R.string.ok)) }
            }
        )
    }
}

private fun formatDuration(d: Double): String {
    val t = d.toInt()
    val h = t / 3600; val m = (t % 3600) / 60; val s = t % 60
    return if (h > 0) String.format("%d:%02d:%02d", h, m, s)
    else String.format("%d:%02d", m, s)
}
