package com.oriolgomez.ecobox.ui.screens

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.webserver.WebServer
import com.oriolgomez.ecobox.webserver.WebServerManager
import kotlinx.coroutines.delay
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun WebServerScreen(nav: NavHostController) {
    val context = LocalContext.current
    val manager = remember { WebServerManager() }
    var running by remember { mutableStateOf(false) }
    var copied by remember { mutableStateOf<String?>(null) }
    val ips = remember { WebServer.ipAddresses() }

    DisposableEffect(Unit) {
        running = manager.start()
        onDispose { manager.stop() }
    }
    LaunchedEffect(copied) {
        if (copied != null) { delay(2000); copied = null }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.web_server)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.Default.ArrowBack, stringResource(R.string.close))
                    }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState()).padding(16.dp)) {
            if (running) {
                SectionHeader(stringResource(R.string.available_addresses))
                Text(stringResource(R.string.server_available_at),
                    style = MaterialTheme.typography.bodyLarge)
                Spacer(Modifier.height(8.dp))
                val displayIps = ips.ifEmpty { listOf("localhost") }
                displayIps.forEach { ip ->
                    val url = "http://$ip:8080"
                    ListItem(
                        headlineContent = {
                            Text(url, fontFamily = FontFamily.Monospace)
                        },
                        supportingContent = {
                            Text(if (ip.startsWith("100.")) "Tailscale"
                            else stringResource(R.string.local_network),
                                style = MaterialTheme.typography.bodySmall)
                        },
                        trailingContent = { Icon(Icons.Default.ContentCopy, null) },
                        modifier = Modifier.clickable(onClickLabel = context.getString(R.string.url_copied)) {
                            val cb = context.getSystemService(Context.CLIPBOARD_SERVICE)
                                    as ClipboardManager
                            cb.setPrimaryClip(ClipData.newPlainText("url", url))
                            copied = url
                        }
                    )
                    if (copied == url) {
                        Text(stringResource(R.string.url_copied),
                            color = MaterialTheme.colorScheme.primary,
                            style = MaterialTheme.typography.bodySmall,
                            modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
                    }
                }
                Spacer(Modifier.height(12.dp))
                Caption(stringResource(R.string.web_server_intro))
                Caption(stringResource(R.string.web_server_stop_note))
                Spacer(Modifier.height(12.dp))
                Button(
                    onClick = { manager.stop(); nav.popBackStack() },
                    colors = ButtonDefaults.buttonColors(
                        containerColor = MaterialTheme.colorScheme.error)
                ) { Text(stringResource(R.string.stop_web_server)) }
            } else {
                Caption(stringResource(R.string.web_server_start_note))
                Button(onClick = { running = manager.start() }) {
                    Text(stringResource(R.string.start_web_server))
                }
            }
            SectionHeader(stringResource(R.string.remote_access))
            Caption(stringResource(R.string.tailscale_subtitle))
            if (ips.any { it.startsWith("100.") }) {
                Text(stringResource(R.string.tailscale_active), color = MaterialTheme.colorScheme.primary)
            } else {
                Caption(stringResource(R.string.tailscale_install))
                TextButton(onClick = {
                    runCatching {
                        context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,
                            android.net.Uri.parse("https://tailscale.com/download")))
                    }
                }) { Text(stringResource(R.string.download_tailscale)) }
            }
        }
    }
    com.oriolgomez.ecobox.ui.TutorialTipHost(com.oriolgomez.ecobox.ui.TutorialTip.WEB_SERVER)
}
