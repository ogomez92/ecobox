package com.oriolgomez.ecobox.ui.screens

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.Link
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
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import androidx.navigation.NavHostController
import com.oriolgomez.ecobox.R
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.remote.RemoteApiClient
import com.oriolgomez.ecobox.remote.RemoteApiException
import com.oriolgomez.ecobox.remote.RemoteServerConfig
import com.oriolgomez.ecobox.remote.RemoteServerStore
import com.oriolgomez.ecobox.remote.SavedRemoteSession
import com.oriolgomez.ecobox.ui.Routes
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * Connect to an Ecobox server — port of iOS `RemoteLoginView`: previously used servers
 * reconnect with one tap (their password is kept), the form takes a URL and an optional
 * password, and "Connect" always verifies before anything is saved.
 *
 * [editing]: opened from the library's "Edit server" — on success we go back to the
 * local library, since the library's client was built from the old credentials.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RemoteLoginScreen(nav: NavHostController, editing: Boolean = false) {
    val store = ServiceLocator.remoteStore
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    val saved by store.savedSessions.collectAsState()
    var serverText by remember {
        mutableStateOf(store.config?.baseUrl ?: store.lastKnownDefaults().first ?: "")
    }
    var password by remember { mutableStateOf("") }
    var status by remember { mutableStateOf<String?>(null) }
    var isError by remember { mutableStateOf(false) }
    var working by remember { mutableStateOf(false) }
    val serverFocus = remember { FocusRequester() }
    val passwordFocus = remember { FocusRequester() }

    // Auto-focus: straight to the password when the URL is known (returning user).
    LaunchedEffect(Unit) {
        delay(250)
        runCatching { if (serverText.isEmpty()) serverFocus.requestFocus() else passwordFocus.requestFocus() }
    }

    /** Probes the server (`/api/storage`). Returns true on success. */
    suspend fun runTest(): Boolean {
        val url = RemoteServerStore.normalizeBaseURL(serverText)
        if (url == null) {
            isError = true; status = context.getString(R.string.invalid_url); return false
        }
        working = true
        status = null
        return try {
            RemoteApiClient(RemoteServerConfig(url, null), password.ifEmpty { null }).ping()
            isError = false
            status = context.getString(R.string.connection_ok)
            true
        } catch (e: CancellationException) {
            throw e
        } catch (e: RemoteApiException.Unauthorized) {
            isError = true; status = context.getString(R.string.bad_credentials); false
        } catch (e: RemoteApiException.Network) {
            isError = true
            status = context.getString(R.string.cannot_reach_server) +
                (e.cause0.localizedMessage?.let { "\n$it" } ?: "")
            false
        } catch (e: Exception) {
            isError = true; status = remoteErrorMessage(context, e); false
        } finally {
            working = false
        }
    }

    fun connectAndPersist(username: String = "") {
        val url = RemoteServerStore.normalizeBaseURL(serverText) ?: return
        scope.launch {
            // Verify first, so a bad URL/password never gets persisted.
            if (!runTest()) return@launch
            store.save(url, username, password)
            if (editing) {
                nav.popBackStack(Routes.explorer(ServiceLocator.libraryRoot.absolutePath), inclusive = false)
            } else {
                nav.navigate(Routes.remoteLibrary("")) {
                    popUpTo(Routes.REMOTE_LOGIN) { inclusive = true }
                }
            }
        }
    }

    fun connectSaved(session: SavedRemoteSession) {
        serverText = session.baseURL
        password = store.password(session) ?: ""
        connectAndPersist(session.username)
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text(stringResource(R.string.connect_to_server)) },
                navigationIcon = {
                    IconButton(onClick = { nav.popBackStack() }) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, stringResource(R.string.close))
                    }
                }
            )
        }
    ) { pad ->
        Column(
            Modifier.padding(pad).verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            if (saved.isNotEmpty()) {
                Text(stringResource(R.string.previous_servers), style = MaterialTheme.typography.titleSmall,
                    modifier = Modifier.semantics { heading() })
                val hint = stringResource(R.string.connects_saved_password_hint)
                val forgetLabel = stringResource(R.string.forget_server)
                saved.forEach { session ->
                    val name = session.baseURL.removePrefix("https://").removePrefix("http://")
                    ListItem(
                        headlineContent = { Text(name) },
                        leadingContent = { Icon(Icons.Default.Dns, null) },
                        trailingContent = {
                            IconButton(onClick = { store.forget(session) }) {
                                Icon(Icons.Default.Delete, "$forgetLabel $name")
                            }
                        },
                        modifier = Modifier
                            .clickable(enabled = !working, onClickLabel = hint) { connectSaved(session) }
                            .semantics {
                                customActions = listOf(CustomAccessibilityAction(forgetLabel) {
                                    store.forget(session); true
                                })
                            }
                    )
                }
                HorizontalDivider()
            }

            Text(stringResource(R.string.connect_to_server), style = MaterialTheme.typography.titleSmall,
                modifier = Modifier.semantics { heading() })
            OutlinedTextField(
                value = serverText,
                onValueChange = { serverText = it },
                label = { Text(stringResource(R.string.server_url)) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri, imeAction = ImeAction.Next,
                    autoCorrectEnabled = false),
                keyboardActions = KeyboardActions(onNext = { passwordFocus.requestFocus() }),
                modifier = Modifier.fillMaxWidth().focusRequester(serverFocus)
            )
            OutlinedTextField(
                value = password,
                onValueChange = { password = it },
                label = { Text(stringResource(R.string.password_optional)) },
                visualTransformation = PasswordVisualTransformation(),
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password, imeAction = ImeAction.Go),
                keyboardActions = KeyboardActions(onGo = { scope.launch { runTest() } }),
                modifier = Modifier.fillMaxWidth().focusRequester(passwordFocus)
            )
            val urlValid = RemoteServerStore.normalizeBaseURL(serverText) != null
            OutlinedButton(
                onClick = { scope.launch { runTest() } },
                enabled = !working && urlValid,
                modifier = Modifier.fillMaxWidth()
            ) {
                if (working) CircularProgressIndicator(Modifier.size(18.dp))
                else Text(stringResource(R.string.test_connection))
            }
            Button(
                onClick = { connectAndPersist() },
                enabled = !working && urlValid,
                modifier = Modifier.fillMaxWidth()
            ) { Text(stringResource(R.string.connect)) }
            status?.let {
                Text(it,
                    color = if (isError) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite })
            }
            TextButton(onClick = {
                runCatching {
                    context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://github.com/ogomez92/ecobox-web")))
                }
            }) {
                Icon(Icons.Default.Link, null)
                Spacer(Modifier.width(6.dp))
                Text(stringResource(R.string.server_repo_link))
            }
        }
    }
}
