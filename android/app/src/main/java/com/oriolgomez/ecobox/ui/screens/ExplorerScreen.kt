package com.oriolgomez.ecobox.ui.screens

import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.core.content.FileProvider
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.books.BookConversionCoordinator
import com.oriolgomez.ecobox.books.BookFolder
import com.oriolgomez.ecobox.books.BookReaderController
import com.oriolgomez.ecobox.chaptered.ChapteredFolder
import com.oriolgomez.ecobox.fs.FileImportService
import com.oriolgomez.ecobox.fs.FileSystemService
import com.oriolgomez.ecobox.model.EntryKind
import com.oriolgomez.ecobox.model.FileSystemEntry
import com.oriolgomez.ecobox.model.MediaMetadata
import com.oriolgomez.ecobox.model.isAudio
import com.oriolgomez.ecobox.ui.Routes
import com.oriolgomez.ecobox.ui.TutorialTip
import com.oriolgomez.ecobox.ui.TutorialTipDialog
import com.oriolgomez.ecobox.util.formatHMS
import com.oriolgomez.ecobox.util.formatHMSCompact
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import kotlin.math.roundToInt

private enum class SortOption(val key: String) {
    NAME("Name A-Z"), DURATION("Duration"), RECENT("Recently Played")
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ExplorerScreen(path: String, nav: NavHostController) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val dir = remember(path) { File(path) }
    val root = ServiceLocator.libraryRoot
    val isRoot = dir.absolutePath == root.absolutePath

    var allItems by remember { mutableStateOf<List<FileSystemEntry>>(emptyList()) }
    var listError by remember { mutableStateOf(false) }
    var search by remember { mutableStateOf("") }
    /** Matches of the last completed recursive walk, and the words it was run for. */
    var searchResults by remember { mutableStateOf<List<FileSystemEntry>?>(null) }
    var searchResultsWords by remember { mutableStateOf<List<String>?>(null) }
    /** True from a search-term change until the recursive walk for it has answered. */
    var searching by remember { mutableStateOf(false) }
    /**
     * When each path (file *or* folder) was last opened, keyed by canonical path — the
     * value behind "recently played". Built per reload, only when that sort is active.
     */
    var lastPlayedMap by remember { mutableStateOf<Map<String, Long>?>(null) }
    var showBookBeta by remember { mutableStateOf(false) }
    var sortKey by remember { mutableStateOf(ServiceLocator.prefs.sortOption) }
    val metaCache = remember { mutableStateMapOf<String, MediaMetadata>() }
    val chapteredCache = remember { mutableStateMapOf<String, ChapteredRowInfo>() }
    val bookCache = remember { mutableStateMapOf<String, BookRowInfo>() }
    var importJob by remember { mutableStateOf<Job?>(null) }
    var cancellingImport by remember { mutableStateOf(false) }
    var usedBytes by remember { mutableStateOf(0L) }
    var freeBytes by remember { mutableStateOf(0L) }
    val converting by BookConversionCoordinator.inProgress.collectAsState()

    var showMenu by remember { mutableStateOf(false) }
    var showAddSheet by remember { mutableStateOf(false) }
    var showAddTip by remember { mutableStateOf(false) }
    var showFolderDialog by remember { mutableStateOf(false) }
    var showRadioDialog by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<FileSystemEntry?>(null) }
    var pendingConvert by remember { mutableStateOf<FileSystemEntry?>(null) }
    var showDebugAlert by remember { mutableStateOf(false) }
    var showRemoteUnconfigured by remember { mutableStateOf(false) }
    var importing by remember { mutableStateOf(false) }
    var importProgress by remember { mutableStateOf<FileImportService.Progress?>(null) }
    var transcriptionTarget by remember { mutableStateOf<File?>(null) }
    var pendingTranscriptOverwrite by remember { mutableStateOf<File?>(null) }
    // Debug mode unlocks after 4 footer taps within 1000 ms (in-memory, like iOS).
    var debugTapCount by remember { mutableIntStateOf(0) }
    var debugWindowStart by remember { mutableLongStateOf(0L) }

    suspend fun loadRowInfo(entries: List<FileSystemEntry>) = withContext(Dispatchers.IO) {
        entries.forEach { e ->
            when {
                !e.isDirectory && e.file.isAudio() && metaCache[e.path] == null -> {
                    val m = ServiceLocator.metadataRepo.getMetadata(e.path) ?: run {
                        // Store the computed duration so later listings skip the probe (iOS does).
                        FileImportService.maybeStoreInitialMetadata(e.file)
                        ServiceLocator.metadataRepo.getMetadata(e.path)
                            ?: MediaMetadata(e.path, duration = ChapteredFolder.audioDuration(e.file))
                    }
                    metaCache[e.path] = m
                }
                e.kind == EntryKind.CHAPTERED && chapteredCache[e.path] == null ->
                    chapteredCache[e.path] = computeChapteredRowInfo(e.file)
                e.kind == EntryKind.BOOK_FOLDER && bookCache[e.path] == null ->
                    bookCache[e.path] = computeBookRowInfo(e.file)
            }
        }
    }

    fun reload() {
        scope.launch {
            val listed = withContext(Dispatchers.IO) {
                if (dir.isDirectory) FileSystemService.listDirectory(dir) else null
            }
            listError = listed == null
            allItems = listed.orEmpty()
            // Row info may have changed (positions, conversions) — refresh it.
            metaCache.clear(); chapteredCache.clear(); bookCache.clear()
            // A play elsewhere (the player we just came back from) changes the
            // "recently played" order, so the map is rebuilt on every load.
            lastPlayedMap = null
            // Files may have come or gone: keep the old matches on screen, but redo the walk.
            searchResultsWords = null
            usedBytes = withContext(Dispatchers.IO) { FileSystemService.directorySizeBytes(root) }
            freeBytes = withContext(Dispatchers.IO) { FileSystemService.freeBytes(root) }
            loadRowInfo(allItems)
        }
    }

    LaunchedEffect(path) { reload() }
    LaunchedEffect(Unit) { ServiceLocator.libraryChanged.collect { reload() } }
    val searchWords = remember(search) { searchWordsOf(search) }
    // Answer at once from what is in memory (see `items`), then walk the sub-folders once
    // typing settles. A newer term cancels the older walk, so a slow one can't land last.
    // Book folders are opaque units.
    LaunchedEffect(searchWords, allItems) {
        if (searchWords.isEmpty()) {
            searchResults = null; searchResultsWords = null; searching = false
            return@LaunchedEffect
        }
        if (searchResultsWords == searchWords) return@LaunchedEffect
        searching = true
        kotlinx.coroutines.delay(250)
        val results = withContext(Dispatchers.IO) { searchRecursive(dir, searchWords) }
        searchResults = results
        searchResultsWords = searchWords
        searching = false
        // Durations / progress of matches in sub-folders, for rows and the sort.
        loadRowInfo(results)
    }

    val sortIsRecent = sortKey == SortOption.RECENT.key
    LaunchedEffect(sortIsRecent, lastPlayedMap) {
        if (sortIsRecent && lastPlayedMap == null) {
            lastPlayedMap = withContext(Dispatchers.IO) { loadLastPlayedMap() }
        }
    }

    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isNullOrEmpty()) return@rememberLauncherForActivityResult
        importing = true; cancellingImport = false
        importProgress = null
        importJob = scope.launch {
            try {
                FileImportService.importUris(context, uris, dir) { p -> importProgress = p }
            } catch (_: Exception) {
            } finally {
                importing = false
                reload()
            }
        }
    }

    // SAF folder picker: imports a whole folder preserving its tree (e.g. a DAISY book).
    val folderPicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri == null) return@rememberLauncherForActivityResult
        importing = true; cancellingImport = false
        importProgress = null
        importJob = scope.launch {
            try {
                FileImportService.importTree(context, uri, dir) { p -> importProgress = p }
            } catch (_: Exception) {
            } finally {
                importing = false
                reload()
            }
        }
    }

    val sort = SortOption.entries.firstOrNull { it.key == sortKey } ?: SortOption.NAME
    val searchActive = searchWords.isNotEmpty()
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    // A re-sort or a new search term starts at the top. With keyed rows Compose would
    // otherwise keep the previous first row pinned, scrolling the newest entries out of
    // view above it. Not on re-entry (coming back from the player keeps the position).
    var lastOrderKey by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    val orderKey = "${sort.key}|${searchWords.joinToString(" ")}|${sort == SortOption.RECENT && lastPlayedMap != null}"
    LaunchedEffect(orderKey) {
        if (lastOrderKey != null && lastOrderKey != orderKey) listState.scrollToItem(0)
        lastOrderKey = orderKey
    }
    val items = remember(allItems, searchResults, searchResultsWords, searchWords, sort, metaCache.toMap(), lastPlayedMap) {
        val source = when {
            searchWords.isEmpty() -> allItems
            searchResultsWords == searchWords -> searchResults.orEmpty()
            // The term changed: narrow this folder plus the previous matches by name
            // until the walk for the new term answers.
            else -> (allItems + searchResults.orEmpty()).distinctBy { it.path }
                .filter { nameMatches(it.name, searchWords) }
        }
        val collator = FileSystemService.nameCollator
        val byName = Comparator<FileSystemEntry> { a, b -> collator.compare(a.name, b.name) }
        val dirsFirstThenName = compareByDescending<FileSystemEntry> { it.isDirectory }.then(byName)
        when (sort) {
            SortOption.NAME -> source.sortedWith(dirsFirstThenName)
            SortOption.DURATION -> {
                val dirs = source.filter { it.isDirectory }.sortedWith(byName)
                val files = source.filter { !it.isDirectory }.sortedWith(
                    compareByDescending<FileSystemEntry> { metaCache[it.path]?.duration ?: 0.0 }.then(byName))
                dirs + files
            }
            SortOption.RECENT -> {
                // One timeline for folders and files: a folder is as recent as the newest
                // thing played inside it. Never-played entries go last, dirs first, by name.
                val dated = source.associate { e -> e.path to lastPlayedOf(e, lastPlayedMap, metaCache[e.path]) }
                val played = source.filter { dated[it.path] != null }
                    .sortedWith(compareByDescending<FileSystemEntry> { dated[it.path] }.then(dirsFirstThenName))
                played + source.filter { dated[it.path] == null }.sortedWith(dirsFirstThenName)
            }
        }
    }

    fun openRemote() {
        val store = ServiceLocator.remoteStore
        when {
            store.config != null -> nav.navigate(Routes.remoteLibrary(""))
            // Connected before: skip the explainer and go straight to the server list.
            store.savedSessions.value.isNotEmpty() -> nav.navigate(Routes.remoteLogin())
            else -> showRemoteUnconfigured = true
        }
    }

    fun openAddContent() {
        // First time: explain the supported formats, then open the chooser.
        if (TutorialTip.ADD_CONTENT.consume()) showAddTip = true else showAddSheet = true
    }

    fun toggleChaptered(entry: FileSystemEntry) {
        scope.launch {
            withContext(Dispatchers.IO) {
                if (entry.kind == EntryKind.CHAPTERED) ChapteredFolder.removeChapteredMarker(entry.file)
                else ChapteredFolder.convertToChaptered(entry.file)
            }
            reload()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(if (isRoot) stringResource(R.string.app_name) else dir.name) },
                navigationIcon = {
                    if (!isRoot) {
                        IconButton(onClick = { nav.popBackStack() }) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                        }
                    }
                },
                actions = {
                    Box {
                        IconButton(onClick = { showMenu = true }) {
                            Icon(Icons.Default.Menu, stringResource(R.string.menu))
                        }
                        DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                            DropdownMenuItem(text = { Text(stringResource(R.string.web_server)) },
                                onClick = { showMenu = false; nav.navigate(Routes.WEB_SERVER) })
                            DropdownMenuItem(text = { Text(stringResource(R.string.sound_effects)) },
                                onClick = { showMenu = false; nav.navigate(Routes.EFFECTS) })
                            DropdownMenuItem(text = { Text(stringResource(R.string.backup_menu)) },
                                onClick = { showMenu = false; nav.navigate(Routes.BACKUP) })
                            DropdownMenuItem(text = { Text(stringResource(R.string.settings)) },
                                onClick = { showMenu = false; nav.navigate(Routes.SETTINGS) })
                        }
                    }
                    val recentsLabel = stringResource(R.string.recents)
                    val recentsHint = stringResource(R.string.recents_hint)
                    IconButton(onClick = { nav.navigate(Routes.RECENTS) },
                        modifier = Modifier.semantics { contentDescription = "$recentsLabel, $recentsHint" }) {
                        Icon(Icons.Default.History, null)
                    }
                    IconButton(onClick = { openAddContent() }) {
                        Icon(Icons.Default.Add, stringResource(R.string.add_content))
                    }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            OutlinedTextField(
                value = search, onValueChange = { search = it },
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
                placeholder = { Text(stringResource(R.string.search_files)) },
                leadingIcon = { Icon(Icons.Default.Search, null) },
                trailingIcon = {
                    if (search.isNotEmpty()) IconButton(onClick = { search = "" }) {
                        Icon(Icons.Default.Clear, stringResource(R.string.clear_search))
                    }
                },
                singleLine = true
            )
            SortRow(sort.key) { sortKey = it; ServiceLocator.prefs.sortOption = it }

            when {
                items.isEmpty() && searchActive && searching ->
                    Column(Modifier.weight(1f).fillMaxWidth(),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center) {
                        CircularProgressIndicator()
                        Spacer(Modifier.height(8.dp))
                        Text(stringResource(R.string.searching_subfolders))
                    }
                items.isEmpty() && searchActive ->
                    Box(Modifier.weight(1f)) {
                        EmptyState(Icons.Default.SearchOff, stringResource(R.string.no_results),
                            stringResource(R.string.no_matching_files))
                    }
                listError ->
                    Box(Modifier.weight(1f)) {
                        EmptyState(Icons.Default.Warning, stringResource(R.string.unable_to_load), dir.absolutePath)
                    }
                else -> LazyColumn(Modifier.weight(1f), state = listState) {
                    items(items, key = { it.path }) { entry ->
                        ExplorerRow(
                            entry = entry,
                            relativePath = if (searchActive) relativeDir(dir, entry.file) else null,
                            meta = metaCache[entry.path],
                            chaptered = chapteredCache[entry.path],
                            book = bookCache[entry.path],
                            converting = converting.contains(canonical(entry.file)),
                            onClick = {
                                when (entry.kind) {
                                    EntryKind.BOOK_FOLDER -> nav.navigate(Routes.bookLocal(entry.path))
                                    EntryKind.CHAPTERED -> nav.navigate(Routes.playbackLocal(entry.path))
                                    EntryKind.FOLDER -> nav.navigate(Routes.explorer(entry.path))
                                    EntryKind.RAW_BOOK -> if (!BookConversionCoordinator.isConverting(entry.file)) pendingConvert = entry
                                    else -> nav.navigate(Routes.playbackLocal(entry.path))
                                }
                            },
                            onDelete = { pendingDelete = entry },
                            onTranscribe = {
                                val sidecar = File(entry.file.parentFile, entry.file.nameWithoutExtension + ".transcript")
                                if (sidecar.exists()) pendingTranscriptOverwrite = entry.file
                                else transcriptionTarget = entry.file
                            },
                            onExport = { exportFile(context, entry.file) },
                            onToggleChaptered = { toggleChaptered(entry) },
                            onConvert = { pendingConvert = entry },
                            onAutoConvertStarted = { if (TutorialTip.BOOK_BETA.consume()) showBookBeta = true }
                        )
                    }
                }
            }

            // Footer
            Row(
                Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val recordHint = stringResource(R.string.record_hint)
                val stereoHint = stringResource(R.string.stereo_record_hint)
                val remoteHint = stringResource(R.string.remote_server_hint)
                TextButton(onClick = { nav.navigate(Routes.recording(false, path)) },
                    modifier = Modifier.semantics { contentDescription = "${context.getString(R.string.record)}, $recordHint" }) {
                    Icon(Icons.Default.Mic, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp)); Text(stringResource(R.string.record))
                }
                if (com.oriolgomez.ecobox.recorder.AudioRecorder.deviceSupportsStereo) {
                    TextButton(onClick = { nav.navigate(Routes.recording(true, path)) },
                        modifier = Modifier.semantics { contentDescription = "${context.getString(R.string.stereo)}, $stereoHint" }) {
                        Text(stringResource(R.string.stereo))
                    }
                }
                TextButton(onClick = { openRemote() },
                    modifier = Modifier.semantics { contentDescription = "${context.getString(R.string.remote_server)}, $remoteHint" }) {
                    Icon(Icons.Default.Cloud, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp)); Text(stringResource(R.string.remote_server))
                }
                Spacer(Modifier.weight(1f))
                val used = usedBytes / 1_000_000_000.0
                val free = freeBytes / 1_000_000_000.0
                val storageA11y = stringResource(R.string.storage_a11y, used, free)
                Text(
                    stringResource(R.string.storage_footer, used, free),
                    style = MaterialTheme.typography.bodySmall,
                    modifier = Modifier
                        .clickable {
                            if (ServiceLocator.debugMode) return@clickable
                            val now = System.currentTimeMillis()
                            if (debugWindowStart != 0L && now - debugWindowStart <= 1000) debugTapCount++
                            else { debugWindowStart = now; debugTapCount = 1 }
                            if (debugTapCount >= 4) {
                                ServiceLocator.debugMode = true
                                showDebugAlert = true
                                debugTapCount = 0; debugWindowStart = 0L
                            }
                        }
                        .semantics { contentDescription = storageA11y }
                )
            }
        }
    }

    if (showAddTip) {
        TutorialTipDialog(TutorialTip.ADD_CONTENT) { showAddTip = false; showAddSheet = true }
    }

    // Add-content sheet
    if (showAddSheet) {
        ModalBottomSheet(onDismissRequest = { showAddSheet = false }) {
            Column(Modifier.padding(bottom = 24.dp)) {
                Text(stringResource(R.string.select_content_source),
                    Modifier.padding(16.dp), style = MaterialTheme.typography.titleMedium)
                ListItem(headlineContent = { Text(stringResource(R.string.from_files)) },
                    leadingContent = { Icon(Icons.Default.FileOpen, null) },
                    modifier = Modifier.clickable {
                        showAddSheet = false
                        filePicker.launch(arrayOf("*/*"))
                    })
                ListItem(headlineContent = { Text(stringResource(R.string.from_folder)) },
                    leadingContent = { Icon(Icons.Default.Folder, null) },
                    modifier = Modifier.clickable {
                        showAddSheet = false
                        folderPicker.launch(null)
                    })
                ListItem(headlineContent = { Text(stringResource(R.string.create_folder)) },
                    leadingContent = { Icon(Icons.Default.CreateNewFolder, null) },
                    modifier = Modifier.clickable { showAddSheet = false; showFolderDialog = true })
                ListItem(headlineContent = { Text(stringResource(R.string.add_radio_to_folder)) },
                    leadingContent = { Icon(Icons.Default.Radio, null) },
                    modifier = Modifier.clickable { showAddSheet = false; showRadioDialog = true })
            }
        }
    }

    if (showFolderDialog) {
        FolderCreationDialog(dir, onDone = { showFolderDialog = false; reload() },
            onDismiss = { showFolderDialog = false })
    }
    if (showRadioDialog) {
        RadioCreationDialog(dir, onDone = { showRadioDialog = false; reload() },
            onDismiss = { showRadioDialog = false })
    }

    pendingConvert?.let { entry ->
        BookLanguageDialog(
            bookName = entry.name,
            onConvert = { lang ->
                // One-time beta notice; shown once the language dialog is gone.
                if (TutorialTip.BOOK_BETA.consume()) showBookBeta = true
                BookConversionCoordinator.convert(entry.file, lang)
            },
            onDismiss = { pendingConvert = null }
        )
    }
    if (showBookBeta && pendingConvert == null) {
        TutorialTipDialog(TutorialTip.BOOK_BETA) { showBookBeta = false }
    }

    pendingDelete?.let { entry ->
        AlertDialog(
            onDismissRequest = { pendingDelete = null },
            title = { Text(stringResource(R.string.delete_item_q)) },
            text = { Text(stringResource(R.string.delete_confirm, entry.name)) },
            confirmButton = {
                TextButton(onClick = {
                    val e = entry; pendingDelete = null
                    scope.launch {
                        withContext(Dispatchers.IO) { deleteEntry(e) }
                        reload()
                    }
                }) { Text(stringResource(R.string.delete)) }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) { Text(stringResource(R.string.cancel)) }
            }
        )
    }

    pendingTranscriptOverwrite?.let { file ->
        AlertDialog(
            onDismissRequest = { pendingTranscriptOverwrite = null },
            title = { Text(stringResource(R.string.replace_transcript_q)) },
            text = { Text(stringResource(R.string.replace_transcript_msg)) },
            confirmButton = {
                TextButton(onClick = { pendingTranscriptOverwrite = null; transcriptionTarget = file }) {
                    Text(stringResource(R.string.replace))
                }
            },
            dismissButton = {
                TextButton(onClick = { pendingTranscriptOverwrite = null }) { Text(stringResource(R.string.cancel)) }
            }
        )
    }

    if (showRemoteUnconfigured) {
        AlertDialog(
            onDismissRequest = { showRemoteUnconfigured = false },
            title = { Text(stringResource(R.string.remote_unconfigured_title)) },
            text = { Text(stringResource(R.string.remote_unconfigured_msg)) },
            confirmButton = {
                TextButton(onClick = { showRemoteUnconfigured = false; nav.navigate(Routes.remoteLogin()) }) {
                    Text(stringResource(R.string.configure))
                }
            },
            dismissButton = {
                TextButton(onClick = { showRemoteUnconfigured = false }) { Text(stringResource(R.string.cancel)) }
            }
        )
    }

    if (showDebugAlert) {
        AlertDialog(onDismissRequest = { showDebugAlert = false },
            confirmButton = { TextButton(onClick = { showDebugAlert = false }) { Text(stringResource(R.string.ok)) } },
            title = { Text(stringResource(R.string.debug_mode_enabled)) })
    }

    if (importing) {
        ImportProgressDialog(importProgress, cancellingImport, onCancel = {
            cancellingImport = true; importJob?.cancel()
        })
    }

    transcriptionTarget?.let { file ->
        TranscriptionDialog(file, onDismiss = { transcriptionTarget = null; reload() })
    }
}

private fun canonical(f: File): String = try { f.canonicalPath } catch (_: Exception) { f.absolutePath }

/** Folder of [file] relative to [dir] (for search hits in subfolders), or null. */
private fun relativeDir(dir: File, file: File): String? {
    val parent = file.parentFile?.absolutePath ?: return null
    val base = dir.absolutePath
    if (parent == base || !parent.startsWith(base)) return null
    return parent.removePrefix(base).trim('/').ifEmpty { null }
}

/** Shares a file through the system share sheet (iOS "Exportar"). */
private fun exportFile(context: Context, file: File) {
    try {
        val uri = FileProvider.getUriForFile(context, context.packageName + ".fileprovider", file)
        val send = Intent(Intent.ACTION_SEND).apply {
            type = context.contentResolver.getType(uri) ?: "audio/*"
            putExtra(Intent.EXTRA_STREAM, uri)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(Intent.createChooser(send, context.getString(R.string.export))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    } catch (_: Exception) {
    }
}

/** The search term as lowercased, accent-folded words; empty = not searching. */
private fun searchWordsOf(search: String): List<String> =
    BookReaderController.fold(search).split(Regex("\\s+")).filter { it.isNotEmpty() }

/** A name matches when it contains every word (any order), case- and accent-insensitively. */
private fun nameMatches(name: String, words: List<String>): Boolean {
    val folded = BookReaderController.fold(name)
    return words.all { folded.contains(it) }
}

private fun canonicalPath(f: File): String = try { f.canonicalPath } catch (_: Exception) { f.absolutePath }

/**
 * Last-opened time (epoch ms) per canonical path, from every source that knows about
 * plays — per-file metadata, chaptered-book and book metadata, and the Recents log (which
 * also covers radio). Newest wins. Local twin of the server's `lastPlayed.ts`.
 */
private suspend fun loadLastPlayedMap(): Map<String, Long> {
    val map = HashMap<String, Long>()
    fun bump(path: String, t: Long?) {
        if (t == null || t <= 0) return
        val k = canonicalPath(File(path))
        if ((map[k] ?: 0L) < t) map[k] = t
    }
    val repo = ServiceLocator.metadataRepo
    try { repo.getAll().forEach { bump(it.path, it.lastPlayedDate) } } catch (_: Exception) {}
    try { repo.getAllChaptered().forEach { bump(it.folderPath, it.updatedAt) } } catch (_: Exception) {}
    try { repo.getAllBooks().forEach { bump(it.folderPath, it.updatedAt) } } catch (_: Exception) {}
    ServiceLocator.recentFiles.accessTimesByCanonicalPath().forEach { (p, t) -> if ((map[p] ?: 0L) < t) map[p] = t }
    return map
}

/**
 * When [entry] was last opened: its own record, or — for a directory — the newest thing
 * played anywhere inside it. Browsing is never recorded, but the folder you were last in
 * is the one you last played from.
 */
private fun lastPlayedOf(entry: FileSystemEntry, map: Map<String, Long>?, meta: MediaMetadata?): Long? {
    if (map == null) return meta?.lastPlayedDate?.takeIf { it > 0 }
    val path = canonicalPath(entry.file)
    var best = map[path]
    if (entry.isDirectory) {
        val prefix = if (path.endsWith("/")) path else "$path/"
        for ((p, t) in map) if (p.startsWith(prefix) && (best == null || t > best)) best = t
    }
    return best
}

private fun searchRecursive(dir: File, words: List<String>): List<FileSystemEntry> {
    val out = ArrayList<FileSystemEntry>()
    fun scan(d: File) {
        FileSystemService.listDirectory(d).forEach { e ->
            if (nameMatches(e.name, words)) out.add(e)
            // Book folders are opaque units: their book.md / chunks never surface.
            if (e.isDirectory && e.kind != EntryKind.BOOK_FOLDER) scan(e.file)
        }
    }
    scan(dir)
    return out
}

private suspend fun deleteEntry(entry: FileSystemEntry) {
    val repo = ServiceLocator.metadataRepo
    if (entry.isDirectory) {
        if (ChapteredFolder.isChaptered(entry.file)) repo.deleteChapteredMetadata(entry.path)
        if (BookFolder.isBookFolder(entry.file)) repo.deleteBookMetadata(entry.path)
        entry.file.walkTopDown().forEach {
            if (it.isFile && it.isAudio()) repo.deleteMetadata(it.absolutePath)
        }
    } else if (entry.file.isAudio()) {
        repo.deleteMetadata(entry.path)
        File(entry.file.parentFile, entry.file.nameWithoutExtension + ".transcript").delete()
    }
    entry.file.deleteRecursively()
    ServiceLocator.notifyLibraryChanged()
}

/** Title + whole-book listening progress for a chaptered (DAISY) folder row. */
private data class ChapteredRowInfo(val title: String?, val progressPercent: Int?, val totalDuration: Double)

private suspend fun computeChapteredRowInfo(folder: File): ChapteredRowInfo {
    val title = ChapteredFolder.extractDaisyBookTitle(folder)
    val cm = ServiceLocator.metadataRepo.getChapteredMetadata(folder.absolutePath)
    val total = cm?.totalDuration?.takeIf { it > 0 } ?: ChapteredFolder.calculateTotalDuration(folder)
    val percent: Int? = if (cm != null && total > 0) {
        val files = ChapteredFolder.getAudioFiles(folder)
        val curPath = try { File(cm.currentFilePath).canonicalPath } catch (_: Exception) { cm.currentFilePath }
        val idx = files.indexOfFirst { it.canonicalPath == curPath }
        val prior = if (idx > 0) files.take(idx).sumOf { ChapteredFolder.audioDuration(it) } else 0.0
        (((prior + cm.currentFilePosition) / total) * 100).roundToInt().coerceIn(0, 100)
    } else null
    return ChapteredRowInfo(title, percent, total)
}

/** Reading progress + verify confidence for a book folder row. */
private data class BookRowInfo(val percent: Int, val verified: Boolean)

private suspend fun computeBookRowInfo(folder: File): BookRowInfo {
    val marker = BookFolder.readMarker(folder)
    val total = marker?.totalChunks ?: 0
    var pct = 0
    if (total > 0) {
        ServiceLocator.metadataRepo.getBookPosition(folder.absolutePath)?.let { (index, _) ->
            pct = ((index + 1).toDouble() / total * 100).roundToInt()
        }
    }
    return BookRowInfo(pct, marker?.verified ?: true)
}

@Composable
private fun ExplorerRow(
    entry: FileSystemEntry,
    relativePath: String?,
    meta: MediaMetadata?,
    chaptered: ChapteredRowInfo?,
    book: BookRowInfo?,
    converting: Boolean,
    onClick: () -> Unit,
    onDelete: () -> Unit,
    onTranscribe: () -> Unit,
    onExport: () -> Unit,
    onToggleChaptered: () -> Unit,
    onConvert: () -> Unit,
    onAutoConvertStarted: () -> Unit
) {
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    val isAudio = !entry.isDirectory && entry.file.isAudio()
    val kind = entry.kind
    val notPlayed = stringResource(R.string.not_played)

    // Visual secondary line and its spoken form.
    val (secondary, secondaryA11y) = when {
        kind == EntryKind.RADIO -> stringResource(R.string.internet_radio).let { it to it }
        kind == EntryKind.BOOK_FOLDER -> {
            var t = stringResource(R.string.book)
            if (book != null && book.percent > 0) t = stringResource(R.string.book_progress, t, book.percent)
            val a = if (book?.verified == false) "$t, ${stringResource(R.string.book_incomplete)}" else t
            (if (book?.verified == false) "$t ⚠️" else t) to a
        }
        kind == EntryKind.RAW_BOOK -> stringResource(if (converting) R.string.converting else R.string.unconverted_book).let { it to it }
        kind == EntryKind.CHAPTERED -> {
            val pct = chaptered?.progressPercent
            val total = chaptered?.totalDuration ?: 0.0
            if (chaptered == null) "—" to stringResource(R.string.chaptered_book)
            else if (pct == null || pct == 0) notPlayed to "${stringResource(R.string.chaptered_book)} $notPlayed"
            else stringResource(R.string.percent_of_duration, pct, formatHMSCompact(total)) to
                "${stringResource(R.string.chaptered_book)} ${stringResource(R.string.percent_of_duration, pct, formatHMS(context, total))}"
        }
        isAudio && meta != null -> {
            val dur = meta.duration ?: 0.0
            val cur = meta.lastPlayedPosition
            if (cur == 0.0) notPlayed to notPlayed
            else {
                val pct = if (dur > 0) ((cur / dur) * 100).roundToInt() else 0
                stringResource(R.string.percent_of_duration, pct, formatHMSCompact(dur)) to
                    stringResource(R.string.percent_of_duration, pct, formatHMS(context, dur))
            }
        }
        isAudio -> "—" to ""
        else -> null to null
    }
    val title = chaptered?.title ?: entry.name
    val kindPrefix = when (kind) {
        EntryKind.FOLDER -> stringResource(R.string.folder) + " "
        EntryKind.BOOK_FOLDER -> ""
        else -> ""
    }
    val a11y = buildString {
        append(kindPrefix).append(title)
        if (!secondaryA11y.isNullOrEmpty()) append(", ").append(secondaryA11y)
        relativePath?.let { append(", ").append(it) }
    }

    val deleteLabel = stringResource(R.string.delete)
    val transcribeLabel = stringResource(R.string.transcribe)
    val exportLabel = stringResource(R.string.export)
    val chapterToggleLabel = stringResource(if (kind == EntryKind.CHAPTERED) R.string.remove_chapters else R.string.convert_to_chapters)
    val convertLabel = stringResource(R.string.convert_to_book)
    val canToggleChapters = kind == EntryKind.FOLDER || kind == EntryKind.CHAPTERED

    // Auto-convert raw epub/docx/txt books when they appear, if the user opted in
    // (PDFs always wait for a language pick).
    if (kind == EntryKind.RAW_BOOK) {
        LaunchedEffect(entry.path) {
            if (BookConversionCoordinator.autoConvertIfNeeded(entry.file)) onAutoConvertStarted()
        }
    }

    ListItem(
        headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = {
            Column {
                relativePath?.let { Text(it, style = MaterialTheme.typography.labelSmall, maxLines = 1) }
                if (secondary != null) Text(secondary)
            }
        },
        leadingContent = {
            Icon(
                when (kind) {
                    EntryKind.RADIO -> Icons.Default.Radio
                    EntryKind.CHAPTERED -> Icons.AutoMirrored.Filled.MenuBook
                    EntryKind.BOOK_FOLDER -> Icons.Default.Book
                    EntryKind.RAW_BOOK -> Icons.Default.AutoStories
                    EntryKind.FOLDER -> Icons.Default.Folder
                    else -> if (isAudio) Icons.Default.GraphicEq else Icons.AutoMirrored.Filled.InsertDriveFile
                }, null
            )
        },
        trailingContent = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (converting) CircularProgressIndicator(Modifier.size(20.dp))
                else if (isAudio || kind == EntryKind.CHAPTERED || kind == EntryKind.BOOK_FOLDER || kind == EntryKind.RADIO)
                    Icon(Icons.Default.PlayArrow, null)
                Box {
                    IconButton(onClick = { menu = true }, modifier = Modifier.clearAndSetSemantics {}) {
                        Icon(Icons.Default.MoreVert, null)
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        DropdownMenuItem(text = { Text(deleteLabel) }, onClick = { menu = false; onDelete() })
                        if (isAudio) {
                            DropdownMenuItem(text = { Text(transcribeLabel) }, onClick = { menu = false; onTranscribe() })
                            DropdownMenuItem(text = { Text(exportLabel) }, onClick = { menu = false; onExport() })
                        }
                        if (kind == EntryKind.RAW_BOOK && !converting)
                            DropdownMenuItem(text = { Text(convertLabel) }, onClick = { menu = false; onConvert() })
                        if (canToggleChapters)
                            DropdownMenuItem(text = { Text(chapterToggleLabel) }, onClick = { menu = false; onToggleChaptered() })
                    }
                }
            }
        },
        modifier = Modifier
            .clickable(enabled = !converting) { onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = a11y
                customActions = buildList {
                    if (isAudio) {
                        add(CustomAccessibilityAction(transcribeLabel) { onTranscribe(); true })
                        add(CustomAccessibilityAction(exportLabel) { onExport(); true })
                    }
                    if (kind == EntryKind.RAW_BOOK && !converting) add(CustomAccessibilityAction(convertLabel) { onConvert(); true })
                    if (canToggleChapters) add(CustomAccessibilityAction(chapterToggleLabel) { onToggleChaptered(); true })
                    add(CustomAccessibilityAction(deleteLabel) { onDelete(); true })
                }
            }
    )
    HorizontalDivider()
}

@Composable
fun EmptyState(icon: androidx.compose.ui.graphics.vector.ImageVector, title: String, desc: String) {
    Column(
        Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.Center
    ) {
        Icon(icon, null, Modifier.size(56.dp), tint = MaterialTheme.colorScheme.outline)
        Spacer(Modifier.height(12.dp))
        Text(title, style = MaterialTheme.typography.titleMedium)
        if (desc.isNotEmpty()) Text(desc, style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.outline)
    }
}

@Composable
fun ImportProgressDialog(progress: FileImportService.Progress?, cancelling: Boolean = false, onCancel: () -> Unit) {
    Dialog(onDismissRequest = {}) {
        Surface(shape = RoundedCornerShape(16.dp)) {
            Column(Modifier.padding(24.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(stringResource(R.string.importing), style = MaterialTheme.typography.titleMedium)
                Spacer(Modifier.height(16.dp))
                if (progress != null && progress.total > 0) {
                    LinearProgressIndicator(progress = { progress.fraction.toFloat() })
                    Spacer(Modifier.height(8.dp))
                    Text("${progress.completed}/${progress.total}")
                    progress.currentFileName?.let {
                        Text(stringResource(R.string.current_file_fmt, it),
                            style = MaterialTheme.typography.bodySmall, maxLines = 2)
                    }
                } else {
                    CircularProgressIndicator()
                    Spacer(Modifier.height(8.dp))
                    Text(stringResource(R.string.preparing))
                }
                Spacer(Modifier.height(16.dp))
                TextButton(onClick = onCancel, enabled = !cancelling) {
                    Text(stringResource(if (cancelling) R.string.canceling else R.string.cancel))
                }
            }
        }
    }
}
