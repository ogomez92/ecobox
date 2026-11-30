package com.oriolgomez.ecobox.ui.screens

import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.InsertDriveFile
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.books.BookReaderController
import com.oriolgomez.ecobox.fs.FileImportService
import com.oriolgomez.ecobox.model.AUDIO_EXTENSIONS
import com.oriolgomez.ecobox.remote.RemoteApiClient
import com.oriolgomez.ecobox.remote.RemoteApiException
import com.oriolgomez.ecobox.remote.RemoteFileEntry
import com.oriolgomez.ecobox.ui.Routes
import com.oriolgomez.ecobox.ui.TutorialTip
import com.oriolgomez.ecobox.ui.TutorialTipHost
import com.oriolgomez.ecobox.util.formatBytes
import com.oriolgomez.ecobox.util.formatHMSCompact
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.io.File
import java.util.UUID

/** Localized message for a remote API failure (iOS `RemoteAPIError.errorDescription`). */
fun remoteErrorMessage(context: Context, e: Throwable): String = when (e) {
    is RemoteApiException.Unauthorized -> context.getString(R.string.bad_credentials)
    is RemoteApiException.Forbidden -> context.getString(R.string.access_denied)
    is RemoteApiException.NotFound -> context.getString(R.string.not_found)
    is RemoteApiException.BadResponse ->
        if (e.code == 429) context.getString(R.string.too_many_attempts)
        else context.getString(R.string.unexpected_response, e.code)
    is RemoteApiException.Unsupported -> context.getString(R.string.remote_unsupported_op)
    is RemoteApiException.Network -> e.cause0.localizedMessage ?: context.getString(R.string.cannot_reach_server)
    else -> e.localizedMessage ?: context.getString(R.string.cannot_reach_server)
}

private data class DownloadState(val name: String, val received: Long, val total: Long?)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteLibraryScreen(path: String, nav: NavHostController) {
    val store = ServiceLocator.remoteStore
    val client = remember { store.client() }
    if (client == null) {
        LaunchedEffect(Unit) { nav.popBackStack() }
        return
    }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current

    var entries by remember { mutableStateOf<List<RemoteFileEntry>>(emptyList()) }
    var search by remember { mutableStateOf("") }
    var sort by remember { mutableStateOf(ServiceLocator.prefs.sortOption) }
    var loading by remember { mutableStateOf(true) }
    var error by remember { mutableStateOf<String?>(null) }
    var showMenu by remember { mutableStateOf(false) }
    var showUnlock by remember { mutableStateOf(false) }
    var pendingDelete by remember { mutableStateOf<RemoteFileEntry?>(null) }
    var download by remember { mutableStateOf<DownloadState?>(null) }
    var downloadJob by remember { mutableStateOf<Job?>(null) }
    var cancellingDownload by remember { mutableStateOf(false) }
    var downloadError by remember { mutableStateOf<String?>(null) }
    var convertingPath by remember { mutableStateOf<String?>(null) }
    var convertError by remember { mutableStateOf<String?>(null) }
    var deleteError by remember { mutableStateOf<String?>(null) }
    var protectError by remember { mutableStateOf<String?>(null) }
    var showNewFolder by remember { mutableStateOf(false) }
    var showBookBeta by remember { mutableStateOf(false) }
    /** Results of the last completed recursive `/api/search`, and the term they answer. */
    var searchResults by remember { mutableStateOf<List<RemoteFileEntry>?>(null) }
    var searchResultsTerm by remember { mutableStateOf<String?>(null) }
    /** Real match count of the last search (the server caps `results`). */
    var searchTotal by remember { mutableStateOf<Int?>(null) }
    /** True from a term change until its search answered (covers the debounce too). */
    var searching by remember { mutableStateOf(false) }
    val storage by store.storageFlow.collectAsState()
    val unlocked by store.isUnlocked.collectAsState()

    fun reload() {
        scope.launch {
            loading = true; error = null
            try {
                val resp = client.list(path)
                entries = resp.files.orEmpty()
                // The server's contents may have changed: redo any search in progress.
                searchResultsTerm = null
                // Reflect the server's view of unlock state (cookie expired/cleared elsewhere).
                when (resp.unlocked) {
                    true -> store.markUnlocked()
                    false -> store.markLocked()
                    else -> {}
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                error = remoteErrorMessage(context, e)
                entries = emptyList()
            } finally {
                loading = false
            }
        }
    }

    LaunchedEffect(path) {
        reload()
        // Sub-folder navigations reuse the storage value cached on the store.
        if (store.storageFlow.value == null) store.refreshStorage(client)
    }
    // Refresh the storage footer when the app returns to the foreground (iOS scenePhase .active).
    com.oriolgomez.ecobox.ui.AppLifecycleEffect(Lifecycle.Event.ON_RESUME) { scope.launch { store.refreshStorage(client) } }

    // Same folding as the server's `foldForSearch`: case- and accent-insensitive.
    val term = remember(search) { BookReaderController.fold(search.trim()) }
    val searchActive = term.isNotEmpty()
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    // A re-sort or a new search term starts at the top. With keyed rows Compose would
    // otherwise keep the previous first row pinned, scrolling the newest entries out of
    // view above it. Not on re-entry (coming back from the player keeps the position).
    var lastOrderKey by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    val orderKey = "$sort|$term"
    LaunchedEffect(orderKey) {
        if (lastOrderKey != null && lastOrderKey != orderKey) listState.scrollToItem(0)
        lastOrderKey = orderKey
    }

    // Typing filters what is already in memory at once and — like the web app's Ctrl+F —
    // also asks the server (debounced) for a recursive search below this folder; when that
    // answers, its results (which include sub-folders) replace the local filter.
    LaunchedEffect(term, entries) {
        if (term.isEmpty()) {
            searchResults = null; searchResultsTerm = null; searchTotal = null; searching = false
            return@LaunchedEffect
        }
        if (searchResultsTerm == term) return@LaunchedEffect
        searchTotal = null
        searching = true
        kotlinx.coroutines.delay(350)
        try {
            val resp = client.search(path, term)
            // `/api/search` rows carry no duration / last-played / protection; this folder's
            // own listing does, so prefer its copy for the sort and badges.
            val known = entries.associateBy { it.path }
            val results = resp.results.orEmpty().map { known[it.path] ?: it }
            searchResults = results
            searchResultsTerm = term
            searchTotal = resp.total ?: results.size
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            // The local name filter already on screen is the fallback.
        }
        searching = false
    }

    val filtered = remember(entries, term, sort, searchResults, searchResultsTerm) {
        val source = when {
            term.isEmpty() -> entries
            searchResultsTerm == term -> searchResults.orEmpty()
            // The term changed: narrow this folder plus the previous matches by name until
            // the server replies (the old results are not an answer to the new term).
            else -> (entries + searchResults.orEmpty()).distinctBy { it.path }
                .filter { BookReaderController.fold(it.name).contains(term) }
        }
        val collator = java.text.Collator.getInstance().apply { strength = java.text.Collator.SECONDARY }
        val byName = Comparator<RemoteFileEntry> { a, b -> collator.compare(a.name, b.name) }
        val dirsFirstThenName = compareByDescending<RemoteFileEntry> { it.isDirectory }.then(byName)
        when (sort) {
            "Duration" -> source.filter { it.isDirectory }.sortedWith(byName) +
                source.filter { !it.isDirectory }
                    .sortedWith(compareByDescending<RemoteFileEntry> { it.duration ?: 0.0 }.then(byName))
            // One timeline for folders and files: the server's `lastPlayedAt` makes a folder
            // as recent as the newest thing played inside it. Never-played entries go last.
            "Recently Played" ->
                source.filter { it.lastPlayedMs != null }
                    .sortedWith(compareByDescending<RemoteFileEntry> { it.lastPlayedMs }.then(dirsFirstThenName)) +
                    source.filter { it.lastPlayedMs == null }.sortedWith(dirsFirstThenName)
            else -> source.sortedWith(dirsFirstThenName)
        }
    }

    fun toggleProtection(entry: RemoteFileEntry) {
        scope.launch {
            try {
                client.toggleProtection(entry.path)
                reload()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                protectError = remoteErrorMessage(context, e)
            }
        }
    }

    fun convert(entry: RemoteFileEntry) {
        if (convertingPath != null) return
        convertingPath = entry.path
        if (TutorialTip.BOOK_BETA.consume()) showBookBeta = true
        scope.launch {
            try {
                val result = client.convertBook(entry.path)
                if (result.status == "failed") {
                    convertError = result.reason ?: context.getString(R.string.book_convert_failed)
                }
                reload()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                convertError = remoteErrorMessage(context, e)
            } finally {
                convertingPath = null
            }
        }
    }

    fun startDownload(entry: RemoteFileEntry) {
        if (download != null) return
        download = DownloadState(entry.name, 0, null)
        cancellingDownload = false
        downloadJob = scope.launch {
            val root = ServiceLocator.libraryRoot
            try {
                if (entry.isDirectory) {
                    val zip = File(context.cacheDir, "${UUID.randomUUID()}.zip")
                    try {
                        client.downloadFolderZip(entry.path, zip) { r, t -> download = download?.copy(received = r, total = t) }
                        FileImportService.importDownloadedFolderZip(zip, entry.name, root)
                    } finally {
                        zip.delete()
                    }
                } else {
                    val dest = FileImportService.uniqueDestination(File(root, entry.name))
                    client.downloadFile(entry.path, dest) { r, t -> download = download?.copy(received = r, total = t) }
                    FileImportService.maybeStoreInitialMetadata(dest)
                }
                ServiceLocator.notifyLibraryChanged()
            } catch (e: CancellationException) {
                // partial files are removed by the client / the finally above
            } catch (e: Exception) {
                downloadError = remoteErrorMessage(context, e)
            } finally {
                download = null
                downloadJob = null
                cancellingDownload = false
            }
        }
    }

    fun signOut() {
        // Best-effort server cookie clear on an app-lifetime scope so navigation can't cancel it.
        ServiceLocator.appScope.launch { client.lock() }
        store.clear()
        nav.popBackStack(Routes.explorer(ServiceLocator.libraryRoot.absolutePath), inclusive = false)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Text(if (path.isEmpty()) stringResource(R.string.remote_server)
                    else path.substringAfterLast('/'))
                },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    }
                },
                actions = {
                    val recentsLabel = stringResource(R.string.recents)
                    val recentsHint = stringResource(R.string.recents_hint)
                    IconButton(onClick = { nav.navigate(Routes.REMOTE_RECENTS) },
                        modifier = Modifier.semantics { contentDescription = "$recentsLabel, $recentsHint" }) {
                        Icon(Icons.Default.History, null)
                    }
                    Box {
                        IconButton(onClick = { showMenu = true }) {
                            Icon(Icons.Default.MoreVert, stringResource(R.string.more_actions))
                        }
                        DropdownMenu(expanded = showMenu, onDismissRequest = { showMenu = false }) {
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.new_folder)) },
                                leadingIcon = { Icon(Icons.Default.CreateNewFolder, null) },
                                onClick = { showMenu = false; showNewFolder = true })
                            HorizontalDivider()
                            if (unlocked) {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.lock_protected)) },
                                    leadingIcon = { Icon(Icons.Default.Lock, null) },
                                    onClick = {
                                        showMenu = false
                                        scope.launch { client.lock(); store.markLocked(); reload() }
                                    })
                            } else {
                                DropdownMenuItem(
                                    text = { Text(stringResource(R.string.unlock_protected)) },
                                    leadingIcon = { Icon(Icons.Default.LockOpen, null) },
                                    onClick = { showMenu = false; showUnlock = true })
                            }
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.edit_server)) },
                                leadingIcon = { Icon(Icons.Default.Edit, null) },
                                onClick = { showMenu = false; nav.navigate(Routes.remoteLogin(edit = true)) })
                            DropdownMenuItem(
                                text = { Text(stringResource(R.string.sign_out)) },
                                leadingIcon = { Icon(Icons.Default.Logout, null) },
                                onClick = { showMenu = false; signOut() })
                        }
                    }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).fillMaxSize()) {
            // Kept on screen while searching even if this folder itself is empty, so a
            // recursive search can still find things below it and the field can be cleared.
            if (entries.isNotEmpty() || search.isNotEmpty()) {
                OutlinedTextField(
                    value = search, onValueChange = { search = it },
                    placeholder = { Text(stringResource(R.string.search_files)) },
                    leadingIcon = { Icon(Icons.Default.Search, null) },
                    trailingIcon = {
                        if (search.isNotEmpty()) IconButton(onClick = { search = "" }) {
                            Icon(Icons.Default.Clear, stringResource(R.string.clear_search))
                        }
                    },
                    singleLine = true,
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                        autoCorrectEnabled = false,
                        capitalization = androidx.compose.ui.text.input.KeyboardCapitalization.None,
                        imeAction = androidx.compose.ui.text.input.ImeAction.Search),
                    modifier = Modifier.fillMaxWidth().padding(12.dp)
                )
                SortRow(sort) { sort = it; ServiceLocator.prefs.sortOption = it }
                if (searchActive) {
                    val total = searchTotal
                    val status = when {
                        searching -> stringResource(R.string.searching_subfolders)
                        total != null && filtered.size < total ->
                            stringResource(R.string.showing_first_of_total, filtered.size, total)
                        total != null -> stringResource(R.string.results_count, total)
                        else -> null
                    }
                    if (status != null) {
                        Row(
                            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp)
                                .semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            if (searching) {
                                CircularProgressIndicator(Modifier.size(14.dp), strokeWidth = 2.dp)
                                Spacer(Modifier.width(6.dp))
                            }
                            Text(status, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                }
            }
            PullToRefreshBox(
                isRefreshing = loading && entries.isNotEmpty(),
                onRefresh = { reload(); scope.launch { store.refreshStorage(client) } },
                modifier = Modifier.weight(1f)
            ) {
                when {
                    loading && entries.isEmpty() ->
                        Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
                    error != null && entries.isEmpty() ->
                        EmptyState(Icons.Default.CloudOff, stringResource(R.string.unable_to_load), error ?: "")
                    filtered.isEmpty() && searchActive && searching ->
                        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
                            verticalArrangement = Arrangement.Center) {
                            CircularProgressIndicator()
                            Spacer(Modifier.height(8.dp))
                            Text(stringResource(R.string.searching_subfolders))
                        }
                    entries.isEmpty() && !searchActive ->
                        EmptyState(Icons.Default.Folder, stringResource(R.string.no_files), "")
                    filtered.isEmpty() ->
                        EmptyState(Icons.Default.SearchOff, stringResource(R.string.no_results),
                            stringResource(R.string.no_matching_files))
                    else -> LazyColumn(Modifier.fillMaxSize(), state = listState) {
                        items(filtered, key = { it.path }) { entry ->
                            val locked = entry.isProtected == true && !unlocked
                            val audio = isAudioName(entry.name)
                            // While a recursive search is showing: the sub-folder it was found in,
                            // so two same-named results in different folders can be told apart.
                            val parent = com.oriolgomez.ecobox.recent.RecentFilesStore.parentPath(entry.path)
                            val foundIn = if (searchActive && parent != path) relativeFolder(parent, path) else null
                            RemoteRow(
                                entry = entry,
                                foundIn = foundIn,
                                locked = locked,
                                isAudio = audio,
                                converting = convertingPath == entry.path,
                                canDownload = !locked && (entry.isDirectory || audio),
                                // The server answers 403 unless the session is unlocked.
                                canProtect = unlocked,
                                onToggleProtection = { toggleProtection(entry) },
                                onClick = {
                                    when {
                                        locked -> showUnlock = true
                                        entry.isBookFolderResolved -> nav.navigate(Routes.bookRemote(entry.path))
                                        // A DAISY book / .CHAPTERED folder is one playable unit.
                                        entry.isChapteredResolved ->
                                            nav.navigate(Routes.playbackRemote(client.mediaUrl(entry.path), chaptered = true))
                                        entry.isDirectory -> nav.navigate(Routes.remoteLibrary(entry.path))
                                        audio -> nav.navigate(Routes.playbackRemote(client.mediaUrl(entry.path)))
                                        entry.isRawBook == true -> convert(entry)
                                    }
                                },
                                onDelete = { pendingDelete = entry },
                                onDownload = { startDownload(entry) },
                                onConvert = { convert(entry) }
                            )
                        }
                    }
                }
            }
            // Footer
            Row(
                Modifier.fillMaxWidth().padding(12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                val backHint = stringResource(R.string.back_to_local_hint)
                TextButton(
                    onClick = { nav.popBackStack(Routes.explorer(ServiceLocator.libraryRoot.absolutePath), inclusive = false) },
                    modifier = Modifier.semantics { }
                ) {
                    Icon(Icons.Default.Storage, null, Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(stringResource(R.string.local_library),
                        modifier = Modifier.semantics { contentDescription = "${context.getString(R.string.local_library)}, $backHint" })
                }
                Spacer(Modifier.weight(1f))
                storage?.let {
                    val used = it.used / 1_000_000_000.0
                    val free = it.free / 1_000_000_000.0
                    val a11y = stringResource(R.string.storage_a11y, used, free)
                    Text(stringResource(R.string.storage_footer, used, free),
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.clearAndSetSemantics { contentDescription = a11y })
                }
            }
        }
    }

    TutorialTipHost(TutorialTip.REMOTE_LIBRARY)

    if (showUnlock) {
        RemoteUnlockDialog(client, onUnlocked = { showUnlock = false; reload() },
            onDismiss = { showUnlock = false })
    }

    download?.let { state ->
        AlertDialog(
            onDismissRequest = {},
            title = { Text(stringResource(R.string.downloading)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(state.name, maxLines = 2)
                    val total = state.total
                    if (total != null && total > 0) {
                        LinearProgressIndicator(progress = { state.received.toFloat() / total }, Modifier.fillMaxWidth())
                        Text("${formatBytes(state.received)} / ${formatBytes(total)}")
                    } else {
                        CircularProgressIndicator()
                        Text(formatBytes(state.received))
                    }
                }
            },
            confirmButton = {
                TextButton(
                    onClick = { cancellingDownload = true; downloadJob?.cancel() },
                    enabled = !cancellingDownload
                ) {
                    Text(stringResource(if (cancellingDownload) R.string.canceling else R.string.cancel))
                }
            }
        )
    }

    downloadError?.let { msg -> MessageDialog(stringResource(R.string.download_error), msg) { downloadError = null } }
    convertError?.let { msg -> MessageDialog(stringResource(R.string.book_convert_failed), msg) { convertError = null } }
    deleteError?.let { msg -> MessageDialog(stringResource(R.string.unable_to_load), msg) { deleteError = null } }
    protectError?.let { msg -> MessageDialog(stringResource(R.string.unable_to_load), msg) { protectError = null } }

    if (showBookBeta) {
        com.oriolgomez.ecobox.ui.TutorialTipDialog(TutorialTip.BOOK_BETA) { showBookBeta = false }
    }

    if (showNewFolder) {
        RemoteFolderDialog(client, parentPath = path,
            onCreated = {
                showNewFolder = false
                reload()
                scope.launch { store.refreshStorage(client) }
            },
            onDismiss = { showNewFolder = false })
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
                        try {
                            client.delete(e.path)
                            entries = entries.filterNot { it.path == e.path }
                            searchResults = searchResults?.filterNot { it.path == e.path }
                            store.refreshStorage(client)
                        } catch (ex: CancellationException) {
                            throw ex
                        } catch (ex: Exception) {
                            deleteError = remoteErrorMessage(context, ex)
                        }
                    }
                }) { Text(stringResource(R.string.delete)) }
            },
            dismissButton = {
                TextButton(onClick = { pendingDelete = null }) { Text(stringResource(R.string.cancel)) }
            }
        )
    }
}

@Composable
private fun MessageDialog(title: String, message: String, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = { if (message.isNotEmpty()) Text(message) },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.ok)) } }
    )
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SortRow(sort: String, onSort: (String) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(horizontal = 12.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(stringResource(R.string.sort_by), style = MaterialTheme.typography.bodySmall)
        Spacer(Modifier.width(8.dp))
        val sortOpts = listOf(
            "Name A-Z" to R.string.sort_name,
            "Duration" to R.string.sort_duration,
            "Recently Played" to R.string.sort_recent
        )
        SingleChoiceSegmentedButtonRow {
            sortOpts.forEachIndexed { i, (key, label) ->
                SegmentedButton(
                    selected = sort == key,
                    onClick = { onSort(key) },
                    shape = SegmentedButtonDefaults.itemShape(i, sortOpts.size)
                ) { Text(stringResource(label), maxLines = 1) }
            }
        }
    }
}

private fun isAudioName(name: String): Boolean =
    name.substringAfterLast('.', "").lowercase() in AUDIO_EXTENSIONS

/** [folder] relative to the folder being browsed ([base]); "" means [base] itself. */
private fun relativeFolder(folder: String, base: String): String = when {
    base.isEmpty() -> folder
    folder.startsWith("$base/") -> folder.removePrefix("$base/")
    else -> folder
}

@Composable
private fun RemoteRow(
    entry: RemoteFileEntry,
    /** Sub-folder a search hit was found in (relative to the browsed folder), or null. */
    foundIn: String?,
    locked: Boolean,
    isAudio: Boolean,
    converting: Boolean,
    canDownload: Boolean,
    canProtect: Boolean,
    onToggleProtection: () -> Unit,
    onClick: () -> Unit,
    onDelete: () -> Unit,
    onDownload: () -> Unit,
    onConvert: () -> Unit
) {
    var menu by remember { mutableStateOf(false) }
    val context = LocalContext.current
    val protectedAdj = stringResource(R.string.protected_adj)
    val kindLabel = when {
        locked -> stringResource(R.string.protected_folder)
        entry.isBookFolderResolved -> stringResource(R.string.book)
        entry.isChapteredResolved -> stringResource(R.string.chaptered_book)
        entry.isDirectory -> stringResource(R.string.folder)
        else -> null
    }
    val secondary: String? = when {
        locked -> stringResource(R.string.tap_to_unlock)
        entry.isBookFolderResolved && entry.bookVerified == false -> "⚠️ " + stringResource(R.string.book_incomplete)
        entry.isRawBook == true && !entry.isDirectory ->
            stringResource(if (converting) R.string.converting else R.string.unconverted_book)
        isAudio && entry.duration != null && entry.duration > 0 -> formatHMSCompact(entry.duration)
        else -> null
    }
    val clickable = locked || entry.isDirectory || isAudio || entry.isRawBook == true
    val a11y = buildString {
        if (kindLabel != null) append(kindLabel).append(' ')
        append(entry.name)
        if (entry.isProtected == true && !locked) append(", ").append(protectedAdj)
        val spoken = if (isAudio && entry.duration != null && entry.duration > 0)
            com.oriolgomez.ecobox.util.formatHMS(context, entry.duration) else secondary?.removePrefix("⚠️ ")
        spoken?.let { append(", ").append(it) }
        foundIn?.let { append(", ").append(it.ifEmpty { context.getString(R.string.home_folder) }) }
    }
    val deleteLabel = stringResource(R.string.delete)
    val downloadLabel = stringResource(R.string.download_to_device)
    val convertLabel = stringResource(R.string.convert_to_book)
    val protectLabel = stringResource(if (entry.isProtected == true) R.string.unprotect else R.string.protect)
    val homeLabel = stringResource(R.string.home_folder)
    ListItem(
        headlineContent = {
            Text(entry.name, maxLines = 1,
                color = if (clickable) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
        },
        supportingContent = if (secondary == null && foundIn == null) null else { {
            Column {
                foundIn?.let { Text(it.ifEmpty { homeLabel }, style = MaterialTheme.typography.labelSmall, maxLines = 1) }
                secondary?.let { Text(it) }
            }
        } },
        leadingContent = {
            Icon(
                when {
                    locked -> Icons.Default.Lock
                    entry.isBookFolderResolved -> Icons.Default.Book
                    entry.isChapteredResolved -> Icons.AutoMirrored.Filled.MenuBook
                    entry.isDirectory -> Icons.Default.Folder
                    isAudio -> Icons.Default.GraphicEq
                    entry.isRawBook == true -> Icons.Default.AutoStories
                    else -> Icons.AutoMirrored.Filled.InsertDriveFile
                }, null
            )
        },
        trailingContent = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (converting) CircularProgressIndicator(Modifier.size(20.dp))
                else if (entry.isProtected == true && !locked) Icon(Icons.Default.Lock, null, Modifier.size(16.dp))
                Box {
                    IconButton(onClick = { menu = true }, modifier = Modifier.clearAndSetSemantics {}) {
                        Icon(Icons.Default.MoreVert, null)
                    }
                    DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                        if (canDownload)
                            DropdownMenuItem(text = { Text(downloadLabel) },
                                onClick = { menu = false; onDownload() })
                        if (entry.isRawBook == true && !converting)
                            DropdownMenuItem(text = { Text(convertLabel) },
                                onClick = { menu = false; onConvert() })
                        if (canProtect)
                            DropdownMenuItem(text = { Text(protectLabel) },
                                onClick = { menu = false; onToggleProtection() })
                        DropdownMenuItem(text = { Text(deleteLabel) },
                            onClick = { menu = false; onDelete() })
                    }
                }
            }
        },
        modifier = Modifier
            .then(if (clickable && !converting) Modifier.clickable { onClick() } else Modifier)
            .semantics(mergeDescendants = true) {
                contentDescription = a11y
                customActions = buildList {
                    if (canDownload) add(CustomAccessibilityAction(downloadLabel) { onDownload(); true })
                    if (entry.isRawBook == true && !converting) add(CustomAccessibilityAction(convertLabel) { onConvert(); true })
                    if (canProtect) add(CustomAccessibilityAction(protectLabel) { onToggleProtection(); true })
                    add(CustomAccessibilityAction(deleteLabel) { onDelete(); true })
                }
            }
    )
    HorizontalDivider()
}

/**
 * Create a folder on the server (`POST /api/files`) — the remote twin of the local New
 * Folder dialog. The server validates the name and answers 400/409 for refusals, which
 * are mapped to a sentence the user can act on.
 */
@Composable
private fun RemoteFolderDialog(
    client: RemoteApiClient, parentPath: String, onCreated: () -> Unit, onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    var name by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    val focus = remember { androidx.compose.ui.focus.FocusRequester() }
    fun submit() {
        val trimmed = name.trim()
        if (trimmed.isEmpty() || working) return
        working = true
        status = null
        scope.launch {
            try {
                client.createFolder(parentPath, trimmed)
                com.oriolgomez.ecobox.util.Announcer.announce(ctx.getString(R.string.folder_created))
                onCreated()
            } catch (e: CancellationException) {
                throw e
            } catch (e: RemoteApiException.BadResponse) {
                status = when (e.code) {
                    409 -> ctx.getString(R.string.remote_folder_exists)
                    400 -> ctx.getString(R.string.remote_folder_invalid)
                    else -> remoteErrorMessage(ctx, e)
                }
            } catch (e: Exception) {
                status = remoteErrorMessage(ctx, e)
            } finally {
                working = false
            }
        }
    }
    LaunchedEffect(Unit) { runCatching { focus.requestFocus() } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.new_folder)) },
        text = {
            Column {
                OutlinedTextField(value = name, onValueChange = { name = it },
                    label = { Text(stringResource(R.string.folder_name)) }, singleLine = true,
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                        autoCorrectEnabled = false,
                        imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                    keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { submit() }),
                    modifier = Modifier.focusRequester(focus))
                Caption(stringResource(R.string.will_be_created_in,
                    parentPath.ifEmpty { stringResource(R.string.home_folder) }))
                status?.let {
                    Text(it, color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            }
        },
        confirmButton = {
            TextButton(enabled = name.isNotBlank() && !working, onClick = { submit() }) {
                if (working) CircularProgressIndicator(Modifier.size(18.dp)) else Text(stringResource(R.string.create))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}

@Composable
private fun RemoteUnlockDialog(
    client: RemoteApiClient, onUnlocked: () -> Unit, onDismiss: () -> Unit
) {
    val scope = rememberCoroutineScope()
    val ctx = LocalContext.current
    var key by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    var working by remember { mutableStateOf(false) }
    fun submit() {
        if (key.isEmpty() || working) return
        working = true
        status = null
        scope.launch {
            try {
                client.unlock(key)
                ServiceLocator.remoteStore.markUnlocked()
                onUnlocked()
            } catch (e: CancellationException) {
                throw e
            } catch (e: RemoteApiException.Unauthorized) {
                status = ctx.getString(R.string.wrong_key)
            } catch (e: RemoteApiException.Network) {
                status = ctx.getString(R.string.cannot_reach_server)
            } catch (e: Exception) {
                status = remoteErrorMessage(ctx, e)
            } finally {
                working = false
            }
        }
    }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.unlock_protected)) },
        text = {
            Column {
                OutlinedTextField(value = key, onValueChange = { key = it },
                    label = { Text(stringResource(R.string.unlock_key)) },
                    visualTransformation = PasswordVisualTransformation(), singleLine = true,
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                        keyboardType = androidx.compose.ui.text.input.KeyboardType.Password,
                        imeAction = androidx.compose.ui.text.input.ImeAction.Go),
                    keyboardActions = androidx.compose.foundation.text.KeyboardActions(onGo = { submit() }))
                Caption(stringResource(R.string.unlock_key_note))
                status?.let {
                    Text(it, color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            }
        },
        confirmButton = {
            TextButton(enabled = key.isNotEmpty() && !working, onClick = { submit() }) {
                if (working) CircularProgressIndicator(Modifier.size(18.dp)) else Text(stringResource(R.string.unlock))
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}
