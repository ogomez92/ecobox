package com.oriolgomez.ecobox.ui.screens

import android.speech.tts.Voice
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.List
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
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.lifecycle.Lifecycle
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.books.BookBookmark
import com.oriolgomez.ecobox.books.BookReaderController
import com.oriolgomez.ecobox.books.BookReadingProvider
import com.oriolgomez.ecobox.books.Chunk
import com.oriolgomez.ecobox.books.ChunkType
import com.oriolgomez.ecobox.books.LocalBookReadingService
import com.oriolgomez.ecobox.books.RemoteBookReadingService
import com.oriolgomez.ecobox.books.TtsVoiceOption
import kotlinx.coroutines.delay
import java.io.File
import java.util.Locale

/**
 * Reads a converted book aloud with the device's TTS voices and full lock-screen
 * control — the TTS counterpart of [PlaybackScreen] (iOS `BookReaderView`). Works for
 * local (Room-backed) and remote (server-backed) books via [BookReadingProvider].
 *
 * The current sentence is shown for sighted readers to follow; it is what TTS voices,
 * so it is deliberately not a live region.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BookReaderScreen(localPath: String?, remotePath: String?, nav: NavHostController) {
    val context = LocalContext.current
    val provider: BookReadingProvider? = remember {
        when {
            localPath != null -> LocalBookReadingService(File(localPath), ServiceLocator.metadataRepo)
            remotePath != null -> ServiceLocator.remoteStore.client()?.let { RemoteBookReadingService(it, remotePath) }
            else -> null
        }
    }
    if (provider == null) {
        LaunchedEffect(Unit) { nav.popBackStack() }
        return
    }
    val vm = remember { BookReaderController(context.applicationContext, provider) }
    DisposableEffect(Unit) {
        vm.load()
        onDispose { vm.teardown() }
    }
    // Flush the position when the app is backgrounded (reading may continue).
    com.oriolgomez.ecobox.ui.AppLifecycleEffect(Lifecycle.Event.ON_STOP) { vm.savePosition() }

    val title by vm.title.collectAsState()
    val chunks by vm.chunks.collectAsState()
    val index by vm.currentChunkIndex.collectAsState()
    val isPlaying by vm.isPlaying.collectAsState()
    val isLoading by vm.isLoading.collectAsState()
    val error by vm.errorMessage.collectAsState()
    val bookmarks by vm.bookmarks.collectAsState()
    val rate by vm.rate.collectAsState()
    val voiceName by vm.voiceName.collectAsState()
    val voices by vm.voices.collectAsState()

    var showFind by remember { mutableStateOf(false) }
    var showBookmarks by remember { mutableStateOf(false) }
    var showVoices by remember { mutableStateOf(false) }
    val isBookmarked = bookmarks.any { it.chunkIndex == index }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(title, maxLines = 1) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    }
                },
                actions = {
                    IconButton(onClick = { vm.toggleBookmarkAtCurrent() }, enabled = chunks.isNotEmpty()) {
                        Icon(
                            if (isBookmarked) Icons.Default.Bookmark else Icons.Default.BookmarkBorder,
                            stringResource(if (isBookmarked) R.string.remove_bookmark else R.string.add_bookmark)
                        )
                    }
                    IconButton(onClick = { showBookmarks = true }, enabled = bookmarks.isNotEmpty()) {
                        Icon(Icons.AutoMirrored.Filled.List, stringResource(R.string.bookmarks))
                    }
                    IconButton(onClick = { showFind = true }, enabled = chunks.isNotEmpty()) {
                        Icon(Icons.Default.Search, stringResource(R.string.find_in_book))
                    }
                }
            )
        }
    ) { pad ->
        when {
            isLoading -> Box(Modifier.padding(pad).fillMaxSize(), Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally) {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(8.dp))
                    Text(stringResource(R.string.loading))
                }
            }
            error != null && chunks.isEmpty() -> Box(Modifier.padding(pad).fillMaxSize()) {
                EmptyState(Icons.Default.Warning, error ?: "", "")
            }
            else -> {
                val chunk = chunks.getOrNull(index)
                val heading = remember(index, chunks) { vm.currentHeading(index) }
                val labels = NavLabels(
                    nextSentence = stringResource(R.string.next_sentence),
                    prevSentence = stringResource(R.string.previous_sentence),
                    nextParagraph = stringResource(R.string.next_paragraph),
                    prevParagraph = stringResource(R.string.previous_paragraph),
                    nextChapter = stringResource(R.string.next_chapter),
                    prevChapter = stringResource(R.string.previous_chapter)
                )
                Column(
                    Modifier.padding(pad).fillMaxSize()
                        // TalkBack navigation actions — the counterpart of the iOS reader's
                        // VoiceOver swipe gestures (sentence / paragraph / chapter).
                        .semantics {
                            customActions = listOf(
                                CustomAccessibilityAction(labels.nextSentence) { vm.next(); true },
                                CustomAccessibilityAction(labels.prevSentence) { vm.prev(); true },
                                CustomAccessibilityAction(labels.nextParagraph) { vm.nextParagraph(); true },
                                CustomAccessibilityAction(labels.prevParagraph) { vm.prevParagraph(); true },
                                CustomAccessibilityAction(labels.nextChapter) { vm.nextHeading(); true },
                                CustomAccessibilityAction(labels.prevChapter) { vm.prevHeading(); true }
                            )
                        }
                ) {
                    // Header: chapter title + progress
                    Column(
                        Modifier.fillMaxWidth().padding(16.dp),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        if (heading.isNotEmpty()) {
                            Text(
                                heading, style = MaterialTheme.typography.titleMedium,
                                textAlign = TextAlign.Center, maxLines = 2,
                                modifier = Modifier.semantics { heading() }
                            )
                            Spacer(Modifier.height(6.dp))
                        }
                        val pct = if (chunks.isEmpty()) 0 else ((index + 1) * 100f / chunks.size).toInt()
                        val progressLabel = stringResource(R.string.progress)
                        LinearProgressIndicator(
                            progress = { vm.progress },
                            modifier = Modifier.fillMaxWidth().semantics {
                                contentDescription = progressLabel
                                stateDescription = "$pct%"
                            }
                        )
                    }
                    HorizontalDivider()
                    // The sentence being read
                    Box(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState())) {
                        Text(
                            chunk?.text.orEmpty(),
                            style = if (chunk?.type == ChunkType.HEADING)
                                MaterialTheme.typography.headlineSmall.copy(fontWeight = FontWeight.Bold)
                            else MaterialTheme.typography.titleLarge,
                            modifier = Modifier.padding(16.dp)
                        )
                    }
                    HorizontalDivider()
                    ReaderControls(
                        isPlaying = isPlaying,
                        rate = rate,
                        voiceLabel = voices.firstOrNull { it.id == voiceName }?.let { voiceLabel(it) }
                            ?: stringResource(R.string.voice),
                        onPrevChapter = vm::prevHeading,
                        onPrevSentence = vm::prev,
                        onToggle = vm::togglePlayPause,
                        onNextSentence = vm::next,
                        onNextChapter = vm::nextHeading,
                        onRate = vm::setRate,
                        onVoice = { showVoices = true }
                    )
                }
            }
        }
    }

    if (showFind) FindInBookSheet(vm, onDismiss = { showFind = false })
    if (showBookmarks) BookBookmarksSheet(vm, bookmarks, onDismiss = { showBookmarks = false })
    if (showVoices) VoiceSelectionDialog(vm, onDismiss = { showVoices = false })
}

private data class NavLabels(
    val nextSentence: String, val prevSentence: String,
    val nextParagraph: String, val prevParagraph: String,
    val nextChapter: String, val prevChapter: String
)

@Composable
private fun ReaderControls(
    isPlaying: Boolean,
    rate: Float,
    voiceLabel: String,
    onPrevChapter: () -> Unit,
    onPrevSentence: () -> Unit,
    onToggle: () -> Unit,
    onNextSentence: () -> Unit,
    onNextChapter: () -> Unit,
    onRate: (Float) -> Unit,
    onVoice: () -> Unit
) {
    Column(
        Modifier.fillMaxWidth().padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            IconButton(onClick = onPrevChapter) {
                Icon(Icons.Default.SkipPrevious, stringResource(R.string.previous_chapter))
            }
            IconButton(onClick = onPrevSentence) {
                Icon(Icons.Default.FastRewind, stringResource(R.string.previous_sentence))
            }
            FilledIconButton(onClick = onToggle, modifier = Modifier.size(72.dp)) {
                Icon(
                    if (isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                    stringResource(if (isPlaying) R.string.pause else R.string.play),
                    Modifier.size(40.dp)
                )
            }
            IconButton(onClick = onNextSentence) {
                Icon(Icons.Default.FastForward, stringResource(R.string.next_sentence))
            }
            IconButton(onClick = onNextChapter) {
                Icon(Icons.Default.SkipNext, stringResource(R.string.next_chapter))
            }
        }
        RateSlider(rate, onRate)
        val voiceTitle = stringResource(R.string.voice)
        val selectVoiceHint = stringResource(R.string.select_voice)
        Row(
            Modifier.fillMaxWidth()
                .clickable(onClickLabel = selectVoiceHint, role = Role.Button, onClick = onVoice)
                .semantics(mergeDescendants = true) {
                    contentDescription = voiceTitle
                    stateDescription = voiceLabel
                }
                .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(Icons.Default.RecordVoiceOver, null)
            Spacer(Modifier.width(8.dp))
            Text(voiceLabel, maxLines = 1, modifier = Modifier.weight(1f))
            Icon(Icons.Default.ChevronRight, null)
        }
    }
}

@Composable
private fun RateSlider(rate: Float, onRate: (Float) -> Unit) {
    val speedLabel = stringResource(R.string.speed)
    val value = String.format(Locale.US, "%.1fx", rate)
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.fillMaxWidth().clearAndSetSemantics {}) {
            Text(speedLabel, style = MaterialTheme.typography.bodyMedium, modifier = Modifier.weight(1f))
            Text(value, style = MaterialTheme.typography.bodyMedium)
        }
        Slider(
            value = rate,
            onValueChange = { onRate(kotlin.math.round(it * 10f) / 10f) },
            valueRange = 0.5f..2.0f,
            steps = 14,
            modifier = Modifier.semantics {
                contentDescription = speedLabel
                stateDescription = value
            }
        )
    }
}

/** "Language · name · engine" — TTS voice names are engine ids, so lead with the language. */
fun voiceLabel(o: TtsVoiceOption): String {
    val v = o.voice
    val lang = v.locale.getDisplayName(Locale.getDefault()).replaceFirstChar { it.titlecase() }
    val short = v.name.substringAfterLast('#').removePrefix(v.locale.toLanguageTag().lowercase() + "-")
    return "$lang · $short · ${o.engineLabel}"
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FindInBookSheet(vm: BookReaderController, onDismiss: () -> Unit) {
    var query by remember { mutableStateOf("") }
    val (results, total) = remember(query) { vm.find(query) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { delay(300); runCatching { focus.requestFocus() } }
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.find_in_book), style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.done)) }
            }
            OutlinedTextField(
                value = query, onValueChange = { query = it },
                placeholder = { Text(stringResource(R.string.find_in_book)) },
                leadingIcon = { Icon(Icons.Default.Search, null) },
                trailingIcon = {
                    if (query.isNotEmpty()) IconButton(onClick = { query = "" }) {
                        Icon(Icons.Default.Clear, stringResource(R.string.clear_search))
                    }
                },
                singleLine = true,
                keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search, autoCorrectEnabled = false),
                modifier = Modifier.fillMaxWidth().focusRequester(focus)
            )
            if (query.isNotBlank()) {
                Text(
                    stringResource(R.string.results_count, total),
                    style = MaterialTheme.typography.labelLarge,
                    modifier = Modifier.padding(vertical = 8.dp)
                )
            }
            LazyColumn(Modifier.fillMaxWidth().heightIn(max = 480.dp)) {
                items(results, key = { it.i }) { chunk: Chunk ->
                    ListItem(
                        headlineContent = {
                            Text(chunk.text, maxLines = 3,
                                fontWeight = if (chunk.type == ChunkType.HEADING) FontWeight.Bold else null)
                        },
                        modifier = Modifier.clickable { vm.seekToChunk(chunk.i); onDismiss() }
                    )
                }
            }
            Spacer(Modifier.height(16.dp))
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun BookBookmarksSheet(vm: BookReaderController, bookmarks: List<BookBookmark>, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss) {
        Column(Modifier.fillMaxWidth().padding(bottom = 24.dp)) {
            Row(Modifier.padding(horizontal = 16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.bookmarks), style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.weight(1f).semantics { heading() })
                TextButton(onClick = onDismiss) { Text(stringResource(R.string.done)) }
            }
            if (bookmarks.isEmpty()) {
                Box(Modifier.fillMaxWidth().height(200.dp)) {
                    EmptyState(Icons.Default.BookmarkBorder, stringResource(R.string.no_bookmarks),
                        stringResource(R.string.no_bookmarks_hint))
                }
            } else {
                val deleteLabel = stringResource(R.string.delete_bookmark)
                LazyColumn {
                    items(bookmarks, key = { it.chunkIndex }) { b ->
                        ListItem(
                            headlineContent = { Text(vm.previewText(b), maxLines = 2) },
                            supportingContent = { Text(stringResource(R.string.sentence_n, b.chunkIndex + 1)) },
                            leadingContent = { Icon(Icons.Default.Bookmark, null) },
                            trailingContent = {
                                IconButton(onClick = { vm.removeBookmark(b) }) {
                                    Icon(Icons.Default.Delete, deleteLabel)
                                }
                            },
                            modifier = Modifier
                                .clickable { vm.seekToChunk(b.chunkIndex); onDismiss() }
                                .semantics {
                                    customActions = listOf(
                                        CustomAccessibilityAction(deleteLabel) { vm.removeBookmark(b); true }
                                    )
                                }
                        )
                    }
                }
            }
        }
    }
}

/**
 * Full-screen voice selector: pick the reading language, set the speed (shared by
 * reading and previews) and choose a voice. Each row offers a "Listen" preview —
 * as a visible button and as a TalkBack custom action.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun VoiceSelectionDialog(vm: BookReaderController, onDismiss: () -> Unit) {
    val voices by vm.voices.collectAsState()
    val selectedName by vm.voiceName.collectAsState()
    val rate by vm.rate.collectAsState()
    val bookLocale by vm.locale.collectAsState()
    val languages = remember(voices) { vm.availableLanguages }
    var language by remember {
        mutableStateOf(
            voices.firstOrNull { it.id == selectedName }?.voice?.locale?.toLanguageTag()
                ?: languages.firstOrNull { it.lowercase().startsWith(bookLocale.take(2).lowercase()) }
                ?: languages.firstOrNull().orEmpty()
        )
    }
    var langMenu by remember { mutableStateOf(false) }
    val forLanguage = remember(voices, language) {
        voices.filter { it.voice.locale.toLanguageTag() == language }
            .sortedWith(compareBy({ it.engineLabel }, { it.voice.name }))
    }

    Dialog(onDismissRequest = onDismiss, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(stringResource(R.string.select_voice)) },
                    actions = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.done)) } }
                )
            }
        ) { pad ->
            Column(Modifier.padding(pad).fillMaxSize()) {
                Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    ExposedDropdownMenuBox(expanded = langMenu, onExpandedChange = { langMenu = it }) {
                        OutlinedTextField(
                            value = displayLanguage(language),
                            onValueChange = {},
                            readOnly = true,
                            label = { Text(stringResource(R.string.language)) },
                            trailingIcon = { ExposedDropdownMenuDefaults.TrailingIcon(expanded = langMenu) },
                            modifier = Modifier.menuAnchor(MenuAnchorType.PrimaryNotEditable).fillMaxWidth()
                        )
                        ExposedDropdownMenu(expanded = langMenu, onDismissRequest = { langMenu = false }) {
                            languages.forEach { tag ->
                                DropdownMenuItem(
                                    text = { Text(displayLanguage(tag)) },
                                    onClick = { language = tag; langMenu = false }
                                )
                            }
                        }
                    }
                    RateSlider(rate, vm::setRate)
                }
                HorizontalDivider()
                val listenLabel = stringResource(R.string.preview_voice)
                val selectedText = stringResource(R.string.selected_voice)
                LazyColumn(Modifier.fillMaxSize()) {
                    items(forLanguage, key = { it.id }) { o ->
                        val v = o.voice
                        val isSel = o.id == selectedName
                        val details = listOfNotNull(o.engineLabel, voiceQualityLabel(v)).joinToString(" · ")
                        ListItem(
                            headlineContent = { Text(v.name) },
                            supportingContent = { Text(details) },
                            leadingContent = {
                                Icon(Icons.Default.Check, null,
                                    tint = if (isSel) MaterialTheme.colorScheme.primary
                                    else androidx.compose.ui.graphics.Color.Transparent)
                            },
                            trailingContent = {
                                IconButton(onClick = { vm.preview(o.id) }) {
                                    Icon(Icons.Default.VolumeUp, "$listenLabel ${v.name}")
                                }
                            },
                            modifier = Modifier
                                .clickable(role = Role.RadioButton) { vm.setVoice(o.id) }
                                .semantics {
                                    selected = isSel
                                    if (isSel) stateDescription = selectedText
                                    customActions = listOf(
                                        CustomAccessibilityAction(listenLabel) { vm.preview(o.id); true }
                                    )
                                }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun voiceQualityLabel(v: Voice): String? {
    val parts = ArrayList<String>()
    if (v.quality >= Voice.QUALITY_VERY_HIGH) parts.add(stringResource(R.string.voice_quality_enhanced))
    if (v.isNetworkConnectionRequired) parts.add(stringResource(R.string.requires_network))
    return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
}

private fun displayLanguage(tag: String): String =
    if (tag.isEmpty()) "" else Locale.forLanguageTag(tag).getDisplayName(Locale.getDefault())
        .replaceFirstChar { it.titlecase() }

/**
 * Lets the user pick the language of a raw book before conversion. Drives sentence
 * segmentation + TTS voice for every format (iOS `BookLanguageSheet`); null = detect.
 */
@Composable
fun BookLanguageDialog(bookName: String, onConvert: (String?) -> Unit, onDismiss: () -> Unit) {
    val codes = listOf("es", "en", "fr", "pl", "el", "pt", "it", "de", "ca", "nl", "ru")
    var selection by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(bookName, maxLines = 2) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Text(stringResource(R.string.book_language), style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.semantics { heading() })
                Spacer(Modifier.height(8.dp))
                val options = listOf<Pair<String?, String>>(null to stringResource(R.string.auto_detect_language)) +
                    codes.map { it to displayLanguage(it) }
                options.forEach { (code, label) ->
                    Row(
                        Modifier.fillMaxWidth()
                            .clickable(role = Role.RadioButton) { selection = code }
                            .semantics(mergeDescendants = true) { selected = selection == code }
                            .padding(vertical = 6.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        RadioButton(selected = selection == code, onClick = null)
                        Spacer(Modifier.width(8.dp))
                        Text(label)
                    }
                }
                Spacer(Modifier.height(8.dp))
                Text(stringResource(R.string.book_language_footer), style = MaterialTheme.typography.bodySmall)
            }
        },
        confirmButton = {
            TextButton(onClick = { onConvert(selection); onDismiss() }) { Text(stringResource(R.string.convert)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } }
    )
}
