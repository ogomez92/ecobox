package com.oriolgomez.ecobox.ui

import android.util.Base64
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.navigation.NavHostController
import androidx.navigation.NavType
import androidx.navigation.navArgument
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import com.oriolgomez.ecobox.ServiceLocator
import com.oriolgomez.ecobox.ui.screens.BackupScreen
import com.oriolgomez.ecobox.ui.screens.BookReaderScreen
import com.oriolgomez.ecobox.util.AnnouncementHost
import com.oriolgomez.ecobox.ui.screens.EffectsScreen
import com.oriolgomez.ecobox.ui.screens.ExplorerScreen
import com.oriolgomez.ecobox.ui.screens.PlaybackScreen
import com.oriolgomez.ecobox.ui.screens.RecordingScreen
import com.oriolgomez.ecobox.ui.screens.RemoteLibraryScreen
import com.oriolgomez.ecobox.ui.screens.RemoteLoginScreen
import com.oriolgomez.ecobox.ui.screens.SettingsScreen
import com.oriolgomez.ecobox.ui.screens.WebServerScreen

fun String.enc(): String =
    Base64.encodeToString(toByteArray(), Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)

fun String.dec(): String =
    String(Base64.decode(this, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING))

object Routes {
    const val EXPLORER = "explorer/{path}"
    const val PLAYBACK = "playback/{path}/{remote}/{mediaUrl}/{chaptered}"
    const val BOOK_READER = "bookReader/{remote}/{path}"
    const val EFFECTS = "effects"
    const val SETTINGS = "settings"
    const val WEB_SERVER = "webserver"
    const val BACKUP = "backup"
    const val REMOTE_LOGIN = "remoteLogin?edit={edit}"
    const val REMOTE_LIBRARY = "remoteLibrary/{path}"
    const val RECORDING = "recording/{stereo}/{path}"
    const val RECENTS = "recents"
    const val REMOTE_RECENTS = "remoteRecents"

    fun explorer(path: String) = "explorer/${path.enc()}"
    fun playbackLocal(path: String) = "playback/${path.enc()}/false/${" ".enc()}/false"
    /** [chaptered]: a remote DAISY / .CHAPTERED folder — the listing knows, HTTP can't tell. */
    fun playbackRemote(mediaUrl: String, chaptered: Boolean = false) =
        "playback/${" ".enc()}/true/${mediaUrl.enc()}/$chaptered"
    fun bookLocal(folderPath: String) = "bookReader/false/${folderPath.enc()}"
    fun bookRemote(serverPath: String) = "bookReader/true/${serverPath.ifEmpty { " " }.enc()}"
    fun remoteLogin(edit: Boolean = false) = "remoteLogin?edit=$edit"
    fun remoteLibrary(path: String) = "remoteLibrary/${path.ifEmpty { " " }.enc()}"
    fun recording(stereo: Boolean, path: String) = "recording/$stereo/${path.enc()}"
}

@Composable
fun AppNav() {
    val nav: NavHostController = rememberNavController()
    val start = Routes.explorer(ServiceLocator.libraryRoot.absolutePath)

    AnnouncementHost()
    // Share / open-in imports from other apps: full-screen progress with cancel (iOS overlay).
    val incoming by com.oriolgomez.ecobox.fs.ImportCenter.state.collectAsState()
    incoming?.let { st ->
        com.oriolgomez.ecobox.ui.screens.ImportProgressDialog(st.progress, st.cancelling) {
            com.oriolgomez.ecobox.fs.ImportCenter.cancel()
        }
    }
    NavHost(navController = nav, startDestination = start) {
        composable(Routes.EXPLORER) { entry ->
            val path = entry.arguments?.getString("path")?.dec()
                ?: ServiceLocator.libraryRoot.absolutePath
            ExplorerScreen(path = path, nav = nav)
        }
        composable(Routes.PLAYBACK) { entry ->
            val path = entry.arguments?.getString("path")?.dec()?.trim().orEmpty()
            val remote = entry.arguments?.getString("remote") == "true"
            val mediaUrl = entry.arguments?.getString("mediaUrl")?.dec()?.trim().orEmpty()
            val chaptered = entry.arguments?.getString("chaptered") == "true"
            PlaybackScreen(
                localPath = if (remote) null else path,
                remoteMediaUrl = if (remote) mediaUrl else null,
                remoteChaptered = chaptered,
                nav = nav
            )
        }
        composable(Routes.BOOK_READER) { entry ->
            val remote = entry.arguments?.getString("remote") == "true"
            val path = entry.arguments?.getString("path")?.dec()?.trim().orEmpty()
            BookReaderScreen(
                localPath = if (remote) null else path,
                remotePath = if (remote) path else null,
                nav = nav
            )
        }
        composable(Routes.EFFECTS) { EffectsScreen(nav = nav) }
        composable(Routes.SETTINGS) { SettingsScreen(nav = nav) }
        composable(Routes.RECENTS) { com.oriolgomez.ecobox.ui.screens.RecentFilesScreen(nav = nav) }
        composable(Routes.REMOTE_RECENTS) { com.oriolgomez.ecobox.ui.screens.RemoteRecentFilesScreen(nav = nav) }
        composable(Routes.WEB_SERVER) { WebServerScreen(nav = nav) }
        composable(Routes.BACKUP) { BackupScreen(nav = nav) }
        composable(
            Routes.REMOTE_LOGIN,
            arguments = listOf(navArgument("edit") { type = NavType.BoolType; defaultValue = false })
        ) { entry ->
            RemoteLoginScreen(nav = nav, editing = entry.arguments?.getBoolean("edit") == true)
        }
        composable(Routes.REMOTE_LIBRARY) { entry ->
            val path = entry.arguments?.getString("path")?.dec()?.trim().orEmpty()
            RemoteLibraryScreen(path = path, nav = nav)
        }
        composable(Routes.RECORDING) { entry ->
            val stereo = entry.arguments?.getString("stereo") == "true"
            val path = entry.arguments?.getString("path")?.dec()
                ?: ServiceLocator.libraryRoot.absolutePath
            RecordingScreen(stereo = stereo, path = path, nav = nav)
        }
    }
}
