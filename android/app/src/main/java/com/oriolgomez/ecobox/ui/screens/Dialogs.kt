package com.oriolgomez.ecobox.ui.screens

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.util.Announcer
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import com.oriolgomez.ecobox.transcription.LanguageInfo
import com.oriolgomez.ecobox.transcription.TranscriptionService
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

@Composable
fun FolderCreationDialog(parent: File, onDone: () -> Unit, onDismiss: () -> Unit) {
    var name by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    val existsMsg = stringResource(R.string.err_folder_exists)
    val failMsg = stringResource(R.string.failed_create_folder)
    val createdMsg = stringResource(R.string.folder_created)
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { kotlinx.coroutines.delay(200); runCatching { focus.requestFocus() } }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.new_folder)) },
        text = {
            Column {
                OutlinedTextField(value = name, onValueChange = { name = it }, singleLine = true,
                    label = { Text(stringResource(R.string.folder_name)) },
                    modifier = Modifier.focusRequester(focus))
                Text(stringResource(R.string.folder_help), style = MaterialTheme.typography.bodySmall)
                status?.let {
                    Text(it, color = MaterialTheme.colorScheme.error,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            }
        },
        confirmButton = {
            TextButton(
                enabled = name.trim().isNotEmpty(),
                onClick = {
                    val n = name.trim().replace("/", "_")
                    val dest = File(parent, n)
                    if (dest.exists()) { status = existsMsg; Announcer.announce(existsMsg); return@TextButton }
                    if (dest.mkdirs()) {
                        ServiceLocator.notifyLibraryChanged()
                        Announcer.announce(createdMsg)
                        onDone()
                    } else { status = failMsg; Announcer.announce(failMsg) }
                }
            ) { Text(stringResource(R.string.create)) }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) }
        }
    )
}

@Composable
fun RadioCreationDialog(parent: File, onDone: () -> Unit, onDismiss: () -> Unit) {
    val context = LocalContext.current
    var url by remember { mutableStateOf("") }
    var user by remember { mutableStateOf("") }
    var pass by remember { mutableStateOf("") }
    var fileName by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    var statusIsError by remember { mutableStateOf(false) }
    val existsMsg = stringResource(R.string.err_file_exists)
    val focus = remember { FocusRequester() }
    LaunchedEffect(Unit) { kotlinx.coroutines.delay(200); runCatching { focus.requestFocus() } }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.add_radio)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                OutlinedTextField(value = url, onValueChange = { url = it }, singleLine = true,
                    label = { Text(stringResource(R.string.radio_url)) },
                    placeholder = { Text(stringResource(R.string.radio_url_placeholder)) },
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(
                        keyboardType = androidx.compose.ui.text.input.KeyboardType.Uri, autoCorrectEnabled = false),
                    modifier = Modifier.focusRequester(focus))
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    OutlinedTextField(value = user, onValueChange = { user = it }, singleLine = true,
                        label = { Text(stringResource(R.string.username)) },
                        modifier = Modifier.weight(1f))
                    OutlinedTextField(value = pass, onValueChange = { pass = it }, singleLine = true,
                        label = { Text(stringResource(R.string.password)) },
                        visualTransformation = PasswordVisualTransformation(),
                        modifier = Modifier.weight(1f))
                }
                OutlinedTextField(value = fileName, onValueChange = { fileName = it }, singleLine = true,
                    label = { Text(stringResource(R.string.file_name)) })
                Text(stringResource(R.string.radio_help), style = MaterialTheme.typography.bodySmall)
                status?.let {
                    Text(it, color = if (statusIsError) MaterialTheme.colorScheme.error
                    else MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                }
            }
        },
        confirmButton = {
            TextButton(
                // Require a parseable URL before enabling Create, like iOS canCreate.
                enabled = isValidRadioUrl(url) && fileName.trim().isNotEmpty(),
                onClick = {
                    var name = sanitize(fileName)
                    if (!name.lowercase().endsWith(".radio")) name += ".radio"
                    var finalUrl = url.trim()
                    if (user.trim().isNotEmpty()) {
                        finalUrl = try {
                            val u = java.net.URI(finalUrl)
                            java.net.URI(u.scheme, "${user.trim()}:$pass", u.host, u.port,
                                u.path, u.query, u.fragment).toString()
                        } catch (_: Exception) { finalUrl }
                    }
                    val dest = File(parent, name)
                    if (dest.exists()) {
                        status = existsMsg; statusIsError = true; Announcer.announce(existsMsg); return@TextButton
                    }
                    try {
                        dest.writeText(finalUrl)
                        ServiceLocator.notifyLibraryChanged()
                        Announcer.announce(context.getString(R.string.radio_created))
                        onDone()
                    } catch (e: Exception) {
                        status = context.getString(R.string.error_fmt, e.message ?: "")
                        statusIsError = true
                        Announcer.announce(status ?: "")
                    }
                }
            ) { Text(stringResource(R.string.create)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.cancel)) } }
    )
}

private fun sanitize(name: String): String {
    val allowed = name.trim().filter { it.isLetterOrDigit() || it in " .-_+" }
    val collapsed = allowed.replace("  ", " ")
    return collapsed.ifEmpty { "stream" }
}

/** A stream URL is valid if it parses with a scheme and host (loosely matching iOS's URL(string:)). */
private fun isValidRadioUrl(s: String): Boolean = runCatching {
    val u = java.net.URI(s.trim())
    !u.scheme.isNullOrBlank() && !u.host.isNullOrBlank()
}.getOrDefault(false)

@Composable
fun TranscriptionDialog(file: File, onDismiss: () -> Unit) {
    val scope = rememberCoroutineScope()
    var languages by remember { mutableStateOf<List<LanguageInfo>>(emptyList()) }
    var progress by remember { mutableStateOf<Double?>(null) }
    var partial by remember { mutableStateOf("") }
    var error by remember { mutableStateOf<String?>(null) }
    var controller by remember { mutableStateOf<TranscriptionService.Controller?>(null) }

    LaunchedEffect(Unit) {
        languages = withContext(Dispatchers.IO) { TranscriptionService.loadLanguageInfos() }
    }

    AlertDialog(
        onDismissRequest = { controller?.cancel(); onDismiss() },
        title = {
            Text(stringResource(
                if (progress != null) R.string.transcribing else R.string.language))
        },
        text = {
            when {
                error != null -> Text(error!!)
                progress != null -> Column {
                    LinearProgressIndicator(progress = { (progress ?: 0.0).toFloat() })
                    Spacer(Modifier.height(8.dp))
                    Text(partial, style = MaterialTheme.typography.bodySmall, maxLines = 6)
                }
                languages.isEmpty() -> Row(verticalAlignment = Alignment.CenterVertically) {
                    CircularProgressIndicator(Modifier.size(20.dp))
                    Spacer(Modifier.width(8.dp))
                    Text(stringResource(R.string.loading))
                }
                else -> LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    items(languages) { info ->
                        Row(
                            Modifier.fillMaxWidth().clickable {
                                progress = 0.0
                                controller = TranscriptionService.startStreaming(
                                    info.code, file,
                                    onUpdate = { p, t -> progress = p; partial = t },
                                    onDone = { text ->
                                        if (text != null) {
                                            scope.launch(Dispatchers.IO) {
                                                TranscriptionService.transcriptSidecar(file)
                                                    .writeText(text)
                                            }
                                        }
                                    },
                                    onError = { error = it }
                                )
                            }.padding(vertical = 12.dp, horizontal = 4.dp),
                            horizontalArrangement = Arrangement.SpaceBetween
                        ) {
                            Text(info.localizedName)
                            Text(stringResource(
                                if (info.onDevice) R.string.on_device else R.string.requires_network),
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { controller?.cancel(); onDismiss() }) {
                Text(stringResource(if (error != null) R.string.ok else R.string.cancel))
            }
        }
    )
}
