package com.oriolgomez.ecobox.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowBack
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.backup.BackupService
import kotlinx.coroutines.launch
import java.text.DateFormat
import java.util.Date

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun BackupScreen(nav: NavHostController) {
    val service = remember { BackupService() }
    val scope = rememberCoroutineScope()
    val working by service.isWorking.collectAsState()
    val progress by service.progress.collectAsState()
    val fraction by service.fraction.collectAsState()
    val lastBackup by service.lastBackup.collectAsState()
    var confirm by remember { mutableStateOf<String?>(null) }

    LaunchedEffect(Unit) { service.refreshLastBackupDate() }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.backup_title)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.Default.ArrowBack, stringResource(R.string.close))
                    }
                }
            )
        }
    ) { pad ->
        Column(Modifier.padding(pad).verticalScroll(rememberScrollState()).padding(16.dp)) {
            Caption(stringResource(R.string.backup_intro))

            SectionHeader(stringResource(R.string.backup_actions))
            Button(onClick = { confirm = "backup" }, enabled = !working,
                modifier = Modifier.fillMaxWidth()) {
                Text(stringResource(R.string.create_backup))
            }
            Spacer(Modifier.height(8.dp))
            OutlinedButton(onClick = { confirm = "restore" }, enabled = !working,
                modifier = Modifier.fillMaxWidth()) {
                Text(stringResource(R.string.restore_backup))
            }
            Spacer(Modifier.height(8.dp))
            OutlinedButton(
                onClick = { confirm = "delete" }, enabled = !working,
                modifier = Modifier.fillMaxWidth(),
                colors = ButtonDefaults.outlinedButtonColors(
                    contentColor = MaterialTheme.colorScheme.error)
            ) { Text(stringResource(R.string.delete_backup)) }

            if (working) {
                SectionHeader(stringResource(R.string.backup_progress))
                LinearProgressIndicator(progress = { fraction.toFloat() },
                    modifier = Modifier.fillMaxWidth())
                Caption(progress)
            } else if (progress.isNotBlank()) {
                Caption(progress)
            }

            SectionHeader(stringResource(R.string.backup_info))
            if (lastBackup != null) {
                Text(stringResource(R.string.last_backup) + ": " +
                    DateFormat.getDateTimeInstance().format(Date(lastBackup!!)))
            } else {
                Text(stringResource(R.string.no_backup_yet))
            }
            Caption(stringResource(R.string.backup_details))
        }
    }

    confirm?.let { action ->
        val (msgRes, run) = when (action) {
            "backup" -> R.string.create_backup_confirm to { scope.launch { service.backup() } }
            "restore" -> R.string.restore_backup_confirm to { scope.launch { service.restore() } }
            else -> R.string.delete_backup_confirm to { scope.launch { service.deleteBackup() } }
        }
        AlertDialog(
            onDismissRequest = { confirm = null },
            text = { Text(stringResource(msgRes)) },
            confirmButton = {
                TextButton(onClick = { confirm = null; run() }) {
                    Text(stringResource(R.string.ok))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirm = null }) {
                    Text(stringResource(R.string.cancel))
                }
            }
        )
    }
    com.oriolgomez.ecobox.ui.TutorialTipHost(com.oriolgomez.ecobox.ui.TutorialTip.BACKUP)
}
