package com.oriolgomez.ecobox.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.MenuBook
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.recent.RecentFilesStore
import com.oriolgomez.ecobox.recent.RecentKind
import com.oriolgomez.ecobox.recent.ResolvedRecentEntry
import com.oriolgomez.ecobox.recent.formatRelativeAccessTime
import com.oriolgomez.ecobox.remote.RemoteRecentEntry
import com.oriolgomez.ecobox.ui.Routes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private fun RecentKind.icon(): ImageVector = when (this) {
    RecentKind.FILE -> Icons.Default.GraphicEq
    RecentKind.RADIO -> Icons.Default.Radio
    RecentKind.CHAPTERED, RecentKind.DAISY -> Icons.AutoMirrored.Filled.MenuBook
    RecentKind.BOOK -> Icons.Default.Book
    RecentKind.RAWBOOK -> Icons.Default.AutoStories
    RecentKind.FOLDER -> Icons.Default.Folder
}

/**
 * One row of a Recents list, local or remote. Every entry is openable, including entries
 * whose file has since been deleted: those say "no longer available" (visually and in the
 * spoken label), followed by where they open instead.
 */
@Composable
private fun RecentEntryRow(
    name: String,
    kind: RecentKind,
    /** Folder the entry lived in; empty for a top-level entry. */
    folder: String,
    accessedAt: Long,
    exists: Boolean,
    /** Name of the folder a missing entry opens instead; empty = the library root. */
    fallbackName: String,
    onClick: () -> Unit,
    onRemove: (() -> Unit)? = null
) {
    val ctx = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    val folderLabel = folder.ifEmpty { stringResource(R.string.home_folder) }
    val fallbackLabel = if (fallbackName.isEmpty()) stringResource(R.string.opens_home_instead)
    else stringResource(R.string.opens_folder_instead, fallbackName)
    val missing = stringResource(R.string.no_longer_available)
    val subtitle = if (exists) folderLabel else "$missing — $fallbackLabel"
    val time = formatRelativeAccessTime(accessedAt)
    val a11y = buildList {
        add(name)
        add(kind.label(ctx))
        add(ctx.getString(R.string.in_folder, folderLabel))
        if (time.isNotEmpty()) add(time)
        if (!exists) { add(missing); add(fallbackLabel) }
    }.joinToString(", ")
    val removeLabel = stringResource(R.string.remove_from_recents)

    ListItem(
        headlineContent = {
            Text(
                name, maxLines = 1, overflow = TextOverflow.Ellipsis,
                textDecoration = if (exists) null else TextDecoration.LineThrough,
                color = if (exists) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant
            )
        },
        supportingContent = { Text(subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        leadingContent = {
            Icon(kind.icon(), null,
                tint = if (exists) MaterialTheme.colorScheme.onSurfaceVariant else MaterialTheme.colorScheme.error)
        },
        trailingContent = {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(time, style = MaterialTheme.typography.labelSmall)
                if (onRemove != null) {
                    Box {
                        IconButton(onClick = { menu = true }, modifier = Modifier.clearAndSetSemantics {}) {
                            Icon(Icons.Default.MoreVert, null)
                        }
                        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                            DropdownMenuItem(text = { Text(removeLabel) }, onClick = { menu = false; onRemove() })
                        }
                    }
                }
            }
        },
        modifier = Modifier
            .clickable { onClick() }
            .semantics(mergeDescendants = true) {
                contentDescription = a11y
                if (onRemove != null) {
                    customActions = listOf(CustomAccessibilityAction(removeLabel) { onRemove(); true })
                }
            }
    )
    HorizontalDivider()
}

/**
 * Recently opened items of the local library — the twin of the web app's "Recent" tab.
 * Tapping an entry opens the player, the book reader or the folder browser depending on
 * what the target is *now* (a deleted file opens its nearest surviving folder).
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RecentFilesScreen(nav: NavHostController) {
    val store = ServiceLocator.recentFiles
    val records by store.records.collectAsState()
    var entries by remember { mutableStateOf<List<ResolvedRecentEntry>?>(null) }
    var confirmClear by remember { mutableStateOf(false) }

    // Re-resolved whenever the log changes and on every appearance (a deletion in between
    // changes where an entry points).
    LaunchedEffect(records) {
        entries = withContext(Dispatchers.IO) { store.resolved() }
    }

    fun open(e: ResolvedRecentEntry) {
        val path = e.target.absolutePath
        when (e.targetKind) {
            RecentKind.FILE, RecentKind.RADIO, RecentKind.CHAPTERED, RecentKind.DAISY ->
                nav.navigate(Routes.playbackLocal(path))
            RecentKind.BOOK -> nav.navigate(Routes.bookLocal(path))
            // Not playable until converted — open its folder, where Convert lives.
            RecentKind.RAWBOOK -> nav.navigate(Routes.explorer(e.target.parentFile?.absolutePath ?: path))
            RecentKind.FOLDER -> nav.navigate(Routes.explorer(path))
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.recents)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    }
                },
                actions = {
                    if (!entries.isNullOrEmpty()) {
                        IconButton(onClick = { confirmClear = true }) {
                            Icon(Icons.Default.DeleteSweep, stringResource(R.string.clear_recents))
                        }
                    }
                }
            )
        }
    ) { pad ->
        Box(Modifier.padding(pad).fillMaxSize()) {
            val list = entries
            when {
                list == null -> Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
                list.isEmpty() -> EmptyState(Icons.Default.History,
                    stringResource(R.string.recents_empty_title), stringResource(R.string.recents_empty_msg))
                else -> LazyColumn(Modifier.fillMaxSize()) {
                    items(list, key = { it.record.relativePath }) { e ->
                        RecentEntryRow(
                            name = e.record.name,
                            kind = if (e.exists) e.targetKind else e.record.recentKind,
                            folder = RecentFilesStore.parentPath(e.record.relativePath),
                            accessedAt = e.record.accessedAt,
                            exists = e.exists,
                            fallbackName = e.targetName,
                            onClick = { open(e) },
                            onRemove = { store.remove(e.record) }
                        )
                    }
                }
            }
        }
    }

    if (confirmClear) {
        AlertDialog(
            onDismissRequest = { confirmClear = false },
            title = { Text(stringResource(R.string.clear_recents_q)) },
            text = { Text(stringResource(R.string.clear_recents_msg)) },
            confirmButton = {
                TextButton(onClick = { confirmClear = false; store.removeAll() }) {
                    Text(stringResource(R.string.clear_recents))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmClear = false }) { Text(stringResource(R.string.cancel)) }
            }
        )
    }
}

/**
 * Recently opened items on the Ecobox server (`GET /api/recent`). The server resolves each
 * entry to a target that still exists and hides protected content for a locked session,
 * so this screen only renders and routes. Re-fetched on every appearance: coming back
 * from the player reorders the list, and a play on another device changes it too.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteRecentFilesScreen(nav: NavHostController) {
    val client = remember { ServiceLocator.remoteStore.client() }
    if (client == null) {
        LaunchedEffect(Unit) { nav.popBackStack() }
        return
    }
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var entries by remember { mutableStateOf<List<RemoteRecentEntry>>(emptyList()) }
    var loading by remember { mutableStateOf(true) }
    var loaded by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }

    suspend fun load() {
        loading = true
        try {
            entries = client.recent()
            error = null
            loaded = true
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = remoteErrorMessage(context, e)
        } finally {
            loading = false
        }
    }

    LaunchedEffect(Unit) { load() }

    fun open(e: RemoteRecentEntry) {
        val path = e.targetPath
        when (e.targetKind) {
            RecentKind.FILE, RecentKind.RADIO -> nav.navigate(Routes.playbackRemote(client.mediaUrl(path)))
            RecentKind.CHAPTERED, RecentKind.DAISY ->
                nav.navigate(Routes.playbackRemote(client.mediaUrl(path), chaptered = true))
            RecentKind.BOOK -> nav.navigate(Routes.bookRemote(path))
            RecentKind.RAWBOOK -> nav.navigate(Routes.remoteLibrary(RecentFilesStore.parentPath(path)))
            RecentKind.FOLDER -> nav.navigate(Routes.remoteLibrary(path))
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.recents)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.back))
                    }
                }
            )
        }
    ) { pad ->
        PullToRefreshBox(
            isRefreshing = loading && loaded,
            onRefresh = { scope.launch { load() } },
            modifier = Modifier.padding(pad).fillMaxSize()
        ) {
            when {
                loading && !loaded -> Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator() }
                error != null && entries.isEmpty() -> Column(
                    Modifier.fillMaxSize(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.Center
                ) {
                    Icon(Icons.Default.CloudOff, null, Modifier.size(56.dp), tint = MaterialTheme.colorScheme.outline)
                    Spacer(Modifier.height(12.dp))
                    Text(stringResource(R.string.recents_load_failed), style = MaterialTheme.typography.titleMedium)
                    Text(error ?: "", style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.outline)
                    Spacer(Modifier.height(12.dp))
                    Button(onClick = { scope.launch { load() } }) { Text(stringResource(R.string.retry)) }
                }
                entries.isEmpty() -> EmptyState(Icons.Default.History,
                    stringResource(R.string.recents_empty_title), stringResource(R.string.recents_empty_msg))
                else -> LazyColumn(Modifier.fillMaxSize()) {
                    items(entries, key = { it.path }) { e ->
                        RecentEntryRow(
                            name = e.displayName,
                            kind = if (e.existsResolved) e.targetKind else e.recentKind,
                            folder = RecentFilesStore.parentPath(e.path),
                            accessedAt = e.accessedAtMs,
                            exists = e.existsResolved,
                            fallbackName = e.target?.name.orEmpty(),
                            onClick = { open(e) }
                        )
                    }
                }
            }
        }
    }
}
