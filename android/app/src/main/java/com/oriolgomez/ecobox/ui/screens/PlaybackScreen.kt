package com.oriolgomez.ecobox.ui.screens

import android.content.Context
import android.icu.text.BreakIterator
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
import androidx.compose.material.icons.automirrored.filled.VolumeUp
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.data.ChapteredBookmark
import com.oriolgomez.ecobox.model.Chapter
import com.oriolgomez.ecobox.playback.PlaybackController
import com.oriolgomez.ecobox.playback.RadioAuthResult
import com.oriolgomez.ecobox.playback.SleepTimer
import com.oriolgomez.ecobox.ui.TutorialTip
import com.oriolgomez.ecobox.ui.TutorialTipHost
import com.oriolgomez.ecobox.util.Announcer
import com.oriolgomez.ecobox.util.Haptics
import com.oriolgomez.ecobox.util.formatHMS
import com.oriolgomez.ecobox.util.formatHMSVisual
import com.oriolgomez.ecobox.util.rememberHaptics
import kotlinx.coroutines.delay
import java.util.Locale

private data class SeekOpt(val label: String, val seconds: Double)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PlaybackScreen(
    localPath: String?,
    remoteMediaUrl: String?,
    remoteChaptered: Boolean = false,
    nav: NavHostController
) {
    val context = LocalContext.current
    val haptics = rememberHaptics()
    val controller = remember {
        val client = if (remoteMediaUrl != null) ServiceLocator.remoteStore.client() else null
        PlaybackController(localPath, remoteMediaUrl, client, remoteChaptered)
    }

    DisposableEffect(Unit) {
        controller.start()
        onDispose { controller.release() }
    }
    // Save when the app goes to the background, like iOS on scenePhase changes.
    com.oriolgomez.ecobox.ui.AppLifecycleEffect(Lifecycle.Event.ON_STOP) { controller.savePosition() }

    val title by controller.title.collectAsState()
    val isPlaying by controller.isPlaying.collectAsState()
    val position by controller.positionSec.collectAsState()
    val duration by controller.durationSec.collectAsState()
    val error by controller.error.collectAsState()
    val chapters by controller.chapters.collectAsState()
    val bookmarks by controller.bookmarks.collectAsState()
    val chapteredBookmarks by controller.chapteredBookmarks.collectAsState()
    val transcript by controller.transcript.collectAsState()
    val isChaptered by controller.isChapteredFolder.collectAsState()
    val chapteredItems by controller.chapteredItems.collectAsState()
    val currentKey by controller.currentChapteredKey.collectAsState()
    val chapteredTotal by controller.chapteredTotalSec.collectAsState()
    val chapteredPrior by controller.chapteredPriorSec.collectAsState()
    val isRadio by controller.isRadio.collectAsState()
    val radioAuthRequired by controller.radioAuthRequired.collectAsState()
    val radioAuthHost by controller.radioAuthHost.collectAsState()
    val radioAuthError by controller.radioAuthError.collectAsState()
    val radioAuthBusy by controller.radioAuthBusy.collectAsState()
    val speed by controller.speed.collectAsState()
    val volume by controller.volume.collectAsState()
    val seekInterval by controller.seekInterval.collectAsState()
    val transient by controller.transientMessage.collectAsState()

    var showRemaining by remember { mutableStateOf(true) }
    var showChapters by remember { mutableStateOf(false) }
    var showBookmarks by remember { mutableStateOf(false) }
    var showGoto by remember { mutableStateOf(false) }

    val hasChapters = isChaptered || chapters.isNotEmpty()
    val seekOpts = listOf(
        SeekOpt("5 s", 5.0), SeekOpt("30 s", 30.0), SeekOpt("1 min", 60.0),
        SeekOpt("5 min", 300.0), SeekOpt("10 min", 600.0), SeekOpt("30 min", 1800.0),
        SeekOpt(stringResource(if (hasChapters) R.string.chapter else R.string.file), -1.0)
    )
    val seekIdx = seekOpts.indexOfFirst { it.seconds == seekInterval }.let { if (it < 0) 1 else it }

    // Title: "Book - Chapter" for books, "File - Chapter" for files with embedded chapters.
    val currentItem = chapteredItems.firstOrNull { it.key == currentKey }
    val currentChapter = chapters.lastOrNull { position >= it.start }
    val displayTitle = when {
        isChaptered -> controller.chapteredDisplayTitle(currentItem)
        chapters.isNotEmpty() && currentChapter != null -> {
            val base = title.substringBeforeLast('.')
            currentChapter.title?.takeIf { it.isNotBlank() }?.let { "$base - $it" } ?: base
        }
        else -> title
    }

    val seekBackLabel = seekLabel(context, seekInterval, hasChapters, isChaptered, forward = false)
    val seekForwardLabel = seekLabel(context, seekInterval, hasChapters, isChaptered, forward = true)

    fun setSeekIndex(i: Int) {
        val opt = seekOpts[(i + seekOpts.size) % seekOpts.size]
        controller.seekInterval.value = opt.seconds
        haptics.selectionChanged()
        Announcer.announce(opt.label)
    }

    val sleepActive by ServiceLocator.sleepTimer.isActive.collectAsState()
    val sleepRemaining by ServiceLocator.sleepTimer.remainingSeconds.collectAsState()

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(displayTitle, maxLines = 1) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    }
                },
                actions = {
                    if (!isRadio) IconButton(onClick = { haptics.markSaved(); controller.addBookmark() }) {
                        Icon(Icons.Default.BookmarkAdd, stringResource(R.string.add_bookmark))
                    }
                }
            )
        }
    ) { pad ->
        if (error != null) {
            Box(Modifier.padding(pad).fillMaxSize()) {
                EmptyState(Icons.Default.Warning, stringResource(R.string.cannot_open_file), error ?: "")
            }
            return@Scaffold
        }
        val nextIntervalLabel = stringResource(R.string.next_seek_interval)
        val prevIntervalLabel = stringResource(R.string.previous_seek_interval)
        Column(
            Modifier.padding(pad).fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp)
                // TalkBack actions — the counterpart of the iOS VoiceOver scroll gestures:
                // seek by the interval and cycle the interval.
                .semantics {
                    if (!isRadio) customActions = listOf(
                        CustomAccessibilityAction(seekForwardLabel) { haptics.twist(); controller.seekBy(seekInterval); true },
                        CustomAccessibilityAction(seekBackLabel) { haptics.twist(); controller.seekBy(-seekInterval); true },
                        CustomAccessibilityAction(nextIntervalLabel) { setSeekIndex(seekIdx + 1); true },
                        CustomAccessibilityAction(prevIntervalLabel) { setSeekIndex(seekIdx - 1); true }
                    )
                },
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Icon(Icons.Default.GraphicEq, null, Modifier.size(48.dp))
            Text(displayTitle, style = MaterialTheme.typography.titleMedium,
                textAlign = TextAlign.Center, maxLines = 3,
                modifier = Modifier.semantics { heading() })

            // Seek interval + bookmarks + go to time
            val seekIntervalLabel = stringResource(R.string.seek_interval)
            val seekIntervalHint = stringResource(R.string.seek_interval_hint)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(seekIntervalLabel, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.clearAndSetSemantics {})
                Slider(
                    value = seekIdx.toFloat(),
                    onValueChange = {
                        val i = it.toInt()
                        if (i != seekIdx) setSeekIndex(i)
                    },
                    valueRange = 0f..(seekOpts.size - 1).toFloat(),
                    steps = seekOpts.size - 2,
                    enabled = !isRadio,
                    modifier = Modifier.width(140.dp).semantics {
                        contentDescription = "$seekIntervalLabel, $seekIntervalHint"
                        stateDescription = seekOpts[seekIdx].label
                    }
                )
                Text(seekOpts[seekIdx].label, style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier.width(52.dp).clearAndSetSemantics {})
                IconButton(onClick = { showBookmarks = true }, enabled = !isRadio) {
                    Icon(Icons.Default.Bookmarks, stringResource(R.string.open_bookmarks))
                }
                IconButton(onClick = { showGoto = true }, enabled = !isRadio) {
                    Icon(Icons.Default.Schedule, stringResource(R.string.go_to_time))
                }
            }

            SleepTimerControl(sleepActive, sleepRemaining, isPlaying, haptics)

            // Transport
            Row(
                horizontalArrangement = Arrangement.spacedBy(28.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                FilledTonalIconButton(
                    onClick = { haptics.twist(); controller.seekBy(-seekInterval) },
                    enabled = !isRadio, modifier = Modifier.size(64.dp)
                ) { Icon(Icons.Default.FastRewind, seekBackLabel) }
                FilledIconButton(
                    onClick = {
                        if (isPlaying) haptics.pauseSoftPulse() else haptics.playPulse()
                        controller.togglePlay()
                    },
                    modifier = Modifier.size(80.dp)
                ) {
                    Icon(if (isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                        stringResource(if (isPlaying) R.string.pause else R.string.play),
                        Modifier.size(40.dp))
                }
                FilledTonalIconButton(
                    onClick = { haptics.twist(); controller.seekBy(seekInterval) },
                    enabled = !isRadio, modifier = Modifier.size(64.dp)
                ) { Icon(Icons.Default.FastForward, seekForwardLabel) }
            }

            // Time bar
            Row(verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                if (hasChapters) {
                    FilledTonalIconButton(onClick = { haptics.selectionChanged(); showChapters = true }) {
                        Icon(Icons.AutoMirrored.Filled.List, stringResource(R.string.open_chapters))
                    }
                }
                // For books show whole-book aggregate time, like iOS.
                val effElapsed = if (isChaptered) chapteredPrior + position else position
                val effTotal = if (isChaptered && chapteredTotal > 0) chapteredTotal else duration
                val remaining = (effTotal - effElapsed).coerceAtLeast(0.0)
                val timeText = when {
                    isRadio -> "📻 " + stringResource(R.string.internet_radio)
                    showRemaining -> "⏳ " + formatHMSVisual(remaining)
                    else -> "⏱ ${formatHMSVisual(effElapsed)} / ${formatHMSVisual(effTotal)}"
                }
                val timeA11y = when {
                    isRadio -> "$title ${stringResource(R.string.internet_radio)}"
                    showRemaining -> stringResource(R.string.remaining_time_a11y, formatHMS(context, remaining))
                    else -> stringResource(R.string.current_position_a11y,
                        formatHMS(context, effElapsed), formatHMS(context, effTotal))
                }
                val toggleHint = stringResource(R.string.toggle_time_hint)
                Text(timeText,
                    modifier = Modifier
                        .clickable(onClickLabel = toggleHint, role = Role.Button) {
                            haptics.selectionChanged(); showRemaining = !showRemaining
                        }
                        .clearAndSetSemantics {
                            contentDescription = timeA11y
                            role = Role.Button
                            onClick(toggleHint) { showRemaining = !showRemaining; true }
                        },
                    style = MaterialTheme.typography.bodyMedium)
            }

            if (!isRadio && duration > 0) {
                val posLabel = stringResource(R.string.playback_position)
                Slider(
                    value = position.coerceIn(0.0, duration).toFloat(),
                    onValueChange = { controller.engine.seekTo(it.toDouble()) },
                    onValueChangeFinished = { controller.savePosition() },
                    valueRange = 0f..duration.toFloat(),
                    modifier = Modifier.semantics {
                        contentDescription = posLabel
                        stateDescription = formatHMS(context, position)
                    }
                )
            }

            // Speed
            val speedLabel = stringResource(R.string.speed)
            val speedText = formatSpeed(speed)
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.Default.Speed, null)
                Slider(
                    value = speed,
                    onValueChange = {
                        val v = kotlin.math.round(it * 4f) / 4f
                        if (v != speed) {
                            controller.setSpeed(v)
                            Announcer.announce(context.getString(R.string.speed_announce, formatSpeed(v)))
                        }
                    },
                    valueRange = 0.5f..2.0f, steps = 5, enabled = !isRadio,
                    modifier = Modifier.weight(1f).semantics {
                        contentDescription = speedLabel
                        stateDescription = speedText
                    }
                )
                Text(speedText, Modifier.width(48.dp).clearAndSetSemantics {})
            }
            // Volume
            val volumeLabel = stringResource(R.string.volume)
            val volumePct = (volume * 100).toInt()
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Filled.VolumeUp, null)
                Slider(
                    value = volume,
                    onValueChange = {
                        val before = (volume * 100).toInt()
                        controller.setVolume(it)
                        val after = (it * 100).toInt()
                        if (after / 5 != before / 5) Announcer.announce(context.getString(R.string.volume_announce, after))
                    },
                    valueRange = 0f..1f,
                    modifier = Modifier.weight(1f).semantics {
                        contentDescription = volumeLabel
                        stateDescription = "$volumePct%"
                    }
                )
            }

            // Transcript
            if (transcript != null && ServiceLocator.prefs.showTranscriptIfAvailable) {
                TranscriptPanel(transcript!!, position, duration)
            }

            transient?.let {
                Text(it, style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }

    TutorialTipHost(TutorialTip.PLAYBACK, condition = !isRadio && error == null)

    if (showChapters) {
        ModalBottomSheet(onDismissRequest = { showChapters = false }) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.chapters), style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(onClick = { showChapters = false }) { Text(stringResource(R.string.done)) }
            }
            val jumpHint = stringResource(R.string.jump_to_chapter_hint)
            val nowPlaying = stringResource(R.string.now_playing)
            LazyColumn(Modifier.padding(bottom = 24.dp)) {
                if (isChaptered) {
                    items(chapteredItems, key = { it.key }) { item ->
                        val isCurrent = item.key == currentKey
                        ListItem(
                            headlineContent = {
                                Text(item.title ?: item.displayName, maxLines = 2,
                                    color = if (isCurrent) MaterialTheme.colorScheme.primary
                                    else MaterialTheme.colorScheme.onSurface)
                            },
                            trailingContent = {
                                if (isCurrent) Icon(Icons.AutoMirrored.Filled.VolumeUp, null,
                                    tint = MaterialTheme.colorScheme.primary)
                            },
                            modifier = Modifier
                                .clickable(onClickLabel = jumpHint) {
                                    haptics.selectionChanged()
                                    controller.switchToChapteredItem(item); showChapters = false
                                }
                                .semantics { if (isCurrent) stateDescription = nowPlaying }
                        )
                    }
                } else {
                    items(chapters) { ch: Chapter ->
                        val chTitle = ch.title?.ifBlank { null } ?: stringResource(R.string.chapter)
                        val a11y = "$chTitle ${formatHMS(context, ch.start)}"
                        ListItem(
                            headlineContent = { Text(chTitle, maxLines = 2) },
                            trailingContent = { Text(formatHMSVisual(ch.start)) },
                            modifier = Modifier
                                .clickable(onClickLabel = jumpHint) {
                                    haptics.selectionChanged()
                                    controller.seekTo(ch.start); showChapters = false
                                }
                                .clearAndSetSemantics {
                                    contentDescription = a11y
                                    onClick(jumpHint) { controller.seekTo(ch.start); showChapters = false; true }
                                }
                        )
                    }
                }
            }
        }
    }

    if (showBookmarks) {
        val items: List<ChapteredBookmark> = remember(chapteredBookmarks, chapteredItems) {
            controller.sortedChapteredBookmarks(chapteredBookmarks)
        }
        val empty = if (isChaptered) chapteredBookmarks.none { it.filePath == currentKey } else bookmarks.isEmpty()
        ModalBottomSheet(onDismissRequest = { showBookmarks = false }) {
            Column(Modifier.padding(bottom = 24.dp)) {
                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Text(stringResource(R.string.bookmarks),
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.weight(1f).semantics { heading() })
                    TextButton(onClick = { controller.clearBookmarks() }, enabled = !empty) {
                        Text(stringResource(R.string.clear_all))
                    }
                    TextButton(onClick = { showBookmarks = false }) { Text(stringResource(R.string.done)) }
                }
                val deleteLabel = stringResource(R.string.delete_bookmark)
                LazyColumn {
                    if (isChaptered) {
                        items(items) { bm ->
                            val chapterTitle = controller.chapteredTitleFor(bm.filePath)
                            ListItem(
                                headlineContent = { Text(formatHMSVisual(bm.time)) },
                                supportingContent = { Text(chapterTitle, maxLines = 2) },
                                leadingContent = { Icon(Icons.Default.Bookmark, null) },
                                trailingContent = {
                                    IconButton(onClick = { controller.removeChapteredBookmark(bm) }) {
                                        Icon(Icons.Default.Delete, deleteLabel)
                                    }
                                },
                                modifier = Modifier
                                    .clickable {
                                        haptics.selectionChanged()
                                        controller.seekToChapteredBookmark(bm); showBookmarks = false
                                    }
                                    .semantics {
                                        contentDescription = "${formatHMS(context, bm.time)}, $chapterTitle"
                                        customActions = listOf(CustomAccessibilityAction(deleteLabel) {
                                            controller.removeChapteredBookmark(bm); true
                                        })
                                    }
                            )
                        }
                    } else {
                        items(bookmarks) { t ->
                            ListItem(
                                headlineContent = { Text(formatHMSVisual(t)) },
                                leadingContent = { Icon(Icons.Default.Bookmark, null) },
                                trailingContent = {
                                    IconButton(onClick = { controller.removeBookmark(t) }) {
                                        Icon(Icons.Default.Delete, deleteLabel)
                                    }
                                },
                                modifier = Modifier
                                    .clickable {
                                        haptics.selectionChanged()
                                        controller.seekTo(t); showBookmarks = false
                                    }
                                    .semantics {
                                        contentDescription = formatHMS(context, t)
                                        customActions = listOf(CustomAccessibilityAction(deleteLabel) {
                                            controller.removeBookmark(t); true
                                        })
                                    }
                            )
                        }
                    }
                }
            }
        }
    }

    if (showGoto) {
        val total = if (isChaptered) duration else duration
        GotoTimeDialog(
            onGo = { target ->
                haptics.selectionChanged()
                // Like iOS: a time past the end goes to the start.
                controller.seekTo(if (total > 0 && target > total) 0.0 else target)
                showGoto = false
            },
            onDismiss = { showGoto = false }
        )
    }

    if (radioAuthRequired) {
        RadioAuthDialog(
            host = radioAuthHost,
            busy = radioAuthBusy,
            error = when (radioAuthError) {
                RadioAuthResult.BAD_CREDENTIALS -> stringResource(R.string.bad_credentials_radio)
                RadioAuthResult.NETWORK_ERROR -> stringResource(R.string.cannot_connect_radio)
                RadioAuthResult.MISSING_CREDENTIALS -> stringResource(R.string.enter_credentials)
                else -> null
            },
            onConnect = { u, p -> controller.submitRadioAuth(u, p) },
            onDismiss = { controller.cancelRadioAuth() }
        )
    }
}

private fun formatSpeed(v: Float): String {
    val s = if (v == kotlin.math.floor(v)) String.format(Locale.US, "%.0f", v)
    else String.format(Locale.US, "%.2f", v).trimEnd('0')
    return "${s}x"
}

/** "Rewind 30 seconds" / "Next chapter" — like iOS `seekBackLabel` / `seekForwardLabel`. */
private fun seekLabel(context: Context, interval: Double, hasChapters: Boolean, chapteredFolder: Boolean, forward: Boolean): String {
    if (interval < 0) {
        val chapterMode = chapteredFolder || hasChapters
        return context.getString(when {
            forward && chapterMode -> R.string.next_chapter
            forward -> R.string.next_file
            chapterMode -> R.string.previous_chapter
            else -> R.string.previous_file
        })
    }
    val sec = interval.toInt()
    return if (sec < 60 || sec % 60 != 0) {
        context.getString(if (forward) R.string.seek_forward_seconds else R.string.seek_back_seconds, sec)
    } else {
        context.getString(if (forward) R.string.seek_forward_minutes else R.string.seek_back_minutes, sec / 60)
    }
}

/**
 * The transcript sentence at the current playback fraction. Announced as speech when
 * "announce transcript" is on; otherwise exposed as the element's value (braille).
 */
@Composable
private fun TranscriptPanel(text: String, position: Double, duration: Double) {
    val ranges = remember(text) { sentenceRanges(text) }
    val snippet = transcriptSentence(text, ranges, position, duration)
    val label = stringResource(R.string.transcription_label)
    var lastAnnounced by remember { mutableStateOf("") }
    LaunchedEffect(snippet) {
        if (snippet.isNotEmpty() && snippet != lastAnnounced) {
            lastAnnounced = snippet
            if (ServiceLocator.prefs.announceTranscriptSpeech) Announcer.announce(snippet)
        }
    }
    Surface(color = MaterialTheme.colorScheme.surfaceVariant, shape = RoundedCornerShape(10.dp)) {
        Row(
            Modifier.padding(8.dp).fillMaxWidth().clearAndSetSemantics {
                contentDescription = label
                stateDescription = snippet
            },
            verticalAlignment = Alignment.Top
        ) {
            Icon(Icons.Default.ClosedCaption, null)
            Spacer(Modifier.width(8.dp))
            Text(snippet, maxLines = 2, style = MaterialTheme.typography.bodyMedium)
        }
    }
}

private fun sentenceRanges(text: String): List<IntRange> {
    val it = BreakIterator.getSentenceInstance()
    it.setText(text)
    val out = ArrayList<IntRange>()
    var start = it.first()
    var end = it.next()
    while (end != BreakIterator.DONE) {
        if (end - start >= 2) out.add(start until end)
        start = end
        end = it.next()
    }
    return out
}

/** Pick the sentence by character offset proportional to the playback fraction (as iOS). */
private fun transcriptSentence(text: String, ranges: List<IntRange>, pos: Double, dur: Double): String {
    if (dur <= 0 || text.isEmpty()) return text.take(180)
    val charPos = (text.length * (pos.coerceIn(0.0, dur) / dur)).toInt()
    if (ranges.isEmpty()) {
        val start = maxOf(0, charPos - 90)
        return text.substring(start, minOf(text.length, start + 180))
    }
    val found = ranges.firstOrNull { charPos in it }
        ?: ranges[((ranges.size - 1) * (charPos.toDouble() / maxOf(1, text.length))).toInt().coerceIn(0, ranges.size - 1)]
    return text.substring(found.first, found.last + 1).trim()
}

@Composable
private fun RadioAuthDialog(
    host: String?,
    busy: Boolean,
    error: String?,
    onConnect: (String, String) -> Unit,
    onDismiss: () -> Unit
) {
    var user by remember { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.auth_required)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.auth_required_msg, host ?: ""),
                    style = MaterialTheme.typography.bodySmall)
                OutlinedTextField(user, { user = it }, singleLine = true,
                    label = { Text(stringResource(R.string.username)) },
                    keyboardOptions = KeyboardOptions(autoCorrectEnabled = false))
                OutlinedTextField(pass, { pass = it }, singleLine = true,
                    label = { Text(stringResource(R.string.password)) },
                    visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password))
                if (error != null) {
                    Text(error, color = MaterialTheme.colorScheme.error,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onConnect(user, pass) }, enabled = !busy) {
                if (busy) CircularProgressIndicator(Modifier.size(18.dp))
                else Text(stringResource(R.string.connect))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}

@Composable
private fun SleepTimerControl(active: Boolean, remaining: Int, isPlaying: Boolean, haptics: Haptics) {
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    val timer = ServiceLocator.sleepTimer
    val label = stringResource(if (active) R.string.sleep_timer else R.string.sleep_timer_off)
    val hint = stringResource(if (active) R.string.tap_to_disable_timer else R.string.sleep_timer_menu_hint)
    val remainingA11y = if (active) sleepRemainingA11y(context, remaining) else ""
    Box {
        FilledTonalButton(
            onClick = {
                if (active) {
                    timer.isEnabled = false; timer.stopTimer()
                    haptics.pauseSoftPulse()
                    Announcer.announce(context.getString(R.string.timer_disabled_announce))
                } else menu = true
            },
            modifier = Modifier.clearAndSetSemantics {
                contentDescription = label
                if (active) stateDescription = remainingA11y
                role = Role.Button
                onClick(hint) {
                    if (active) {
                        timer.isEnabled = false; timer.stopTimer()
                        Announcer.announce(context.getString(R.string.timer_disabled_announce))
                    } else menu = true
                    true
                }
            }
        ) {
            Icon(if (active) Icons.Default.Bedtime else Icons.Default.BedtimeOff, null)
            if (active) {
                Spacer(Modifier.width(6.dp))
                Text(timer.formattedRemaining())
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            SleepTimer.durations().forEach { secs ->
                val text = sleepDurationLabel(context, secs)
                val selected = timer.selectedDurationSeconds == secs
                DropdownMenuItem(
                    text = { Text(text) },
                    trailingIcon = { if (selected) Icon(Icons.Default.Check, null) },
                    onClick = {
                        menu = false
                        timer.selectedDurationSeconds = secs
                        timer.isEnabled = true
                        if (isPlaying) timer.resetAndStart()
                        haptics.confirm()
                        Announcer.announce(context.getString(R.string.timer_enabled, text))
                    }
                )
            }
        }
    }
}

private fun sleepDurationLabel(context: Context, secs: Int): String = when {
    secs < 60 -> context.getString(R.string.sec_format, secs)
    secs < 3600 -> context.getString(R.string.min_format, secs / 60)
    else -> context.getString(R.string.hour_format, secs / 3600)
}

private fun sleepRemainingA11y(context: Context, remaining: Int): String {
    val m = remaining / 60
    val s = remaining % 60
    return when {
        m > 0 && s > 0 -> context.getString(R.string.sleep_minutes_seconds, m, s)
        m > 0 -> context.getString(R.string.minutes_value, m)
        else -> context.getString(R.string.seconds_value, s)
    }
}

/**
 * HH:MM:SS entry — like iOS: numeric keypad, focus on hours, auto-advance after two
 * digits, pasted "H:M:S" / "M:S" spread across fields, empty parts count as 0.
 */
@Composable
private fun GotoTimeDialog(onGo: (Double) -> Unit, onDismiss: () -> Unit) {
    var h by remember { mutableStateOf(TextFieldValue("")) }
    var m by remember { mutableStateOf(TextFieldValue("")) }
    var s by remember { mutableStateOf(TextFieldValue("")) }
    val hf = remember { FocusRequester() }
    val mf = remember { FocusRequester() }
    val sf = remember { FocusRequester() }
    LaunchedEffect(Unit) { delay(200); runCatching { hf.requestFocus() } }

    fun digits(v: String, max: Int) = TextFieldValue(v.filter { it.isDigit() }.take(max))
    fun handle(field: Int, raw: String) {
        if (raw.contains(':')) {
            val parts = raw.split(':')
            when {
                parts.size >= 3 -> { h = digits(parts[0], 3); m = digits(parts[1], 2); s = digits(parts[2], 2); runCatching { sf.requestFocus() } }
                parts.size == 2 && field == 1 -> { m = digits(parts[0], 2); s = digits(parts[1], 2); runCatching { sf.requestFocus() } }
                parts.size == 2 -> { h = digits(parts[0], 3); m = digits(parts[1], 2); runCatching { sf.requestFocus() } }
            }
            return
        }
        when (field) {
            0 -> { h = digits(raw, 3); if (h.text.length >= 2 && raw.length > 1) runCatching { mf.requestFocus() } }
            1 -> { m = digits(raw, 2); if (m.text.length >= 2) runCatching { sf.requestFocus() } }
            else -> s = digits(raw, 2)
        }
    }
    fun commit() {
        val hh = (h.text.toIntOrNull() ?: 0).coerceIn(0, 999)
        val mm = (m.text.toIntOrNull() ?: 0).coerceIn(0, 59)
        val ss = (s.text.toIntOrNull() ?: 0).coerceIn(0, 59)
        onGo((hh * 3600 + mm * 60 + ss).toDouble())
    }
    val numeric = KeyboardOptions(keyboardType = KeyboardType.Number)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.go_to_time)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(h, { handle(0, it.text) },
                        label = { Text(stringResource(R.string.hours)) }, singleLine = true,
                        keyboardOptions = numeric, modifier = Modifier.weight(1f).focusRequester(hf))
                    OutlinedTextField(m, { handle(1, it.text) },
                        label = { Text(stringResource(R.string.minutes_label)) }, singleLine = true,
                        keyboardOptions = numeric, modifier = Modifier.weight(1f).focusRequester(mf))
                    OutlinedTextField(s, { handle(2, it.text) },
                        label = { Text(stringResource(R.string.seconds_label)) }, singleLine = true,
                        keyboardOptions = numeric, modifier = Modifier.weight(1f).focusRequester(sf))
                }
                Text(stringResource(R.string.go_to_time_help), style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = { TextButton(onClick = { commit() }) { Text(stringResource(R.string.go)) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } }
    )
}
