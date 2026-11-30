package com.oriolgomez.ecobox.ui.screens

import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.filled.Info
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(nav: NavHostController) {
    val prefs = ServiceLocator.prefs
    var showTranscript by remember { mutableStateOf(prefs.showTranscriptIfAvailable) }
    var announceTranscript by remember { mutableStateOf(prefs.announceTranscriptSpeech) }
    var bookmarkOnPause by remember { mutableStateOf(prefs.createBookmarkOnPause) }
    var effectsEnabled by remember { mutableStateOf(prefs.effectsEnabled) }
    var radioNoRefetch by remember { mutableStateOf(prefs.radioPauseResumeWithoutRefetch) }
    var remoteSeek by remember { mutableStateOf(prefs.remoteSeekInterval) }
    var seekBack by remember { mutableStateOf(prefs.seekBackOnPause) }
    var autoConvertBooks by remember { mutableStateOf(prefs.autoConvertBooks) }
    var bookSeekBack by remember { mutableStateOf(prefs.bookSeekBackOnPause) }

    // Rewind-on-pause amounts in seconds; 0 (label null = "Off") is the default.
    val seekBackOptions = listOf<Pair<String?, Double>>(
        null to 0.0, "1 s" to 1.0, "3 s" to 3.0, "5 s" to 5.0, "10 s" to 10.0,
        "30 s" to 30.0, "1 min" to 60.0
    )

    val seekOptions = listOf(
        "5 s" to 5.0, "30 s" to 30.0, "1 min" to 60.0, "5 min" to 300.0,
        "10 min" to 600.0, "30 min" to 1800.0
    )

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.settings)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.Default.ArrowBack, stringResource(R.string.close))
                    }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState()).padding(16.dp)) {
            SectionHeader(stringResource(R.string.settings_transcription))
            SwitchRow(stringResource(R.string.show_transcript), showTranscript) {
                showTranscript = it; prefs.showTranscriptIfAvailable = it
            }
            SwitchRow(stringResource(R.string.announce_transcript), announceTranscript) {
                announceTranscript = it; prefs.announceTranscriptSpeech = it
            }
            Caption(stringResource(R.string.announce_transcript_note))

            SectionHeader(stringResource(R.string.remote_control))
            Text(stringResource(R.string.remote_seek), style = MaterialTheme.typography.bodyLarge)
            Column(Modifier.selectableGroup()) {
                (seekOptions + (stringResource(R.string.file_chapter) to -1.0)).forEach { (label, secs) ->
                    Row(
                        Modifier.fillMaxWidth()
                            .selectable(selected = remoteSeek == secs, role = Role.RadioButton) {
                                remoteSeek = secs; prefs.remoteSeekInterval = secs
                            }
                            .padding(vertical = 2.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(selected = remoteSeek == secs, onClick = null)
                        Spacer(Modifier.width(8.dp))
                        Text(label)
                    }
                }
            }
            Caption(stringResource(R.string.remote_seek_note))

            SectionHeader(stringResource(R.string.audio))
            SwitchRow(stringResource(R.string.create_bookmark_on_pause), bookmarkOnPause) {
                bookmarkOnPause = it; prefs.createBookmarkOnPause = it
            }
            Text(stringResource(R.string.seek_back_on_pause), style = MaterialTheme.typography.bodyLarge)
            RadioGroup(
                options = seekBackOptions.map { (label, secs) -> (label ?: stringResource(R.string.off)) to secs },
                selected = seekBack
            ) { seekBack = it; prefs.seekBackOnPause = it }
            Caption(stringResource(R.string.seek_back_on_pause_note))
            SwitchRow(stringResource(R.string.use_audio_effects), effectsEnabled) {
                effectsEnabled = it; prefs.effectsEnabled = it
            }
            Caption(stringResource(R.string.effects_note))

            SectionHeader(stringResource(R.string.books_section))
            SwitchRow(stringResource(R.string.auto_convert_books), autoConvertBooks) {
                autoConvertBooks = it; prefs.autoConvertBooks = it
            }
            Caption(stringResource(R.string.auto_convert_books_note))
            Text(stringResource(R.string.book_seek_back_on_pause), style = MaterialTheme.typography.bodyLarge)
            RadioGroup(
                options = listOf(
                    stringResource(R.string.off) to "off",
                    stringResource(R.string.one_sentence) to "sentence",
                    stringResource(R.string.one_paragraph) to "paragraph"
                ),
                selected = bookSeekBack
            ) { bookSeekBack = it; prefs.bookSeekBackOnPause = it }
            Caption(stringResource(R.string.book_seek_back_note))

            SectionHeader(stringResource(R.string.internet_radio_section))
            SwitchRow(stringResource(R.string.save_position_resume), radioNoRefetch) {
                radioNoRefetch = it; prefs.radioPauseResumeWithoutRefetch = it
            }
            Caption(stringResource(R.string.save_position_note))
        }
    }
}

/** Section title (a TalkBack heading), with an optional info button like iOS. */
@Composable
fun SectionHeader(text: String, info: String? = null) {
    var showInfo by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(top = 20.dp, bottom = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(text, style = MaterialTheme.typography.titleSmall,
            color = MaterialTheme.colorScheme.primary,
            modifier = Modifier.weight(1f).semantics { heading() })
        if (info != null) {
            IconButton(onClick = { showInfo = true }) {
                Icon(Icons.Default.Info, "${stringResource(R.string.info)}, $text")
            }
        }
    }
    if (showInfo && info != null) {
        AlertDialog(
            onDismissRequest = { showInfo = false },
            title = { Text(text) },
            text = { Text(info) },
            confirmButton = { TextButton(onClick = { showInfo = false }) { Text(stringResource(R.string.ok)) } }
        )
    }
}

/** A radio-button list whose rows are the selectable targets (TalkBack reads label + state). */
@Composable
fun <T> RadioGroup(options: List<Pair<String, T>>, selected: T, onSelect: (T) -> Unit) {
    Column(Modifier.selectableGroup()) {
        options.forEach { (label, value) ->
            Row(
                Modifier.fillMaxWidth()
                    .selectable(selected = selected == value, role = Role.RadioButton) { onSelect(value) }
                    .padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                RadioButton(selected = selected == value, onClick = null)
                Spacer(Modifier.width(8.dp))
                Text(label)
            }
        }
    }
}

/** A whole-row toggle, so TalkBack reads label + state as one switch. */
@Composable
fun SwitchRow(label: String, checked: Boolean, enabled: Boolean = true, onChange: (Boolean) -> Unit) {
    Row(
        Modifier.fillMaxWidth()
            .toggleable(value = checked, enabled = enabled, role = Role.Switch, onValueChange = onChange)
            .padding(vertical = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Text(label, Modifier.weight(1f))
        Switch(checked = checked, onCheckedChange = null, enabled = enabled)
    }
}

@Composable
fun Caption(text: String) {
    Text(text, style = MaterialTheme.typography.bodySmall,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
        modifier = Modifier.padding(vertical = 4.dp))
}
