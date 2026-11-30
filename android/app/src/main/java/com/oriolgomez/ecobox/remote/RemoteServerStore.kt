package com.oriolgomez.ecobox.remote

import android.content.Context
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.google.gson.Gson
import com.google.gson.reflect.TypeToken
import com.oriolgomez.ecobox.prefs.AppPrefs
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Holds remote-server configuration — the Android port of iOS `RemoteServerStore`.
 * URL + username persist in prefs; passwords live in encrypted storage keyed by base
 * URL; the unlock state is in-memory only.
 *
 * Signing out ([clear]) only deactivates the session: the password and the entry in
 * [savedSessions] survive so the login screen offers one-tap reconnect. [forget] is
 * what actually drops a server's credentials.
 */
class RemoteServerStore(context: Context, private val prefs: AppPrefs) {

    private val securePrefs = try {
        val key = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context, "ecobox_secure", key,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    } catch (_: Exception) {
        context.getSharedPreferences("ecobox_secure_fallback", Context.MODE_PRIVATE)
    }

    private val gson = Gson()

    val configFlow = MutableStateFlow<RemoteServerConfig?>(null)
    val storageFlow = MutableStateFlow<RemoteStorage?>(null)
    val isUnlocked = MutableStateFlow(false)

    private val _savedSessions = MutableStateFlow<List<SavedRemoteSession>>(emptyList())
    /** Previously-used servers, most recently connected first. */
    val savedSessions: StateFlow<List<SavedRemoteSession>> = _savedSessions

    var storageRefreshedAt: Long? = null
        private set

    val config: RemoteServerConfig? get() = configFlow.value

    /** One client per signed-in session, so the unlock cookie is shared by every screen. */
    @Volatile private var cachedClient: RemoteApiClient? = null

    init {
        loadSavedSessions()
        rebuildConfigFromDefaults()
    }

    private fun pwKey(baseUrl: String) = "pw_$baseUrl"

    private fun loadSavedSessions() {
        val decoded: List<SavedRemoteSession> = try {
            val json = prefs.remoteSavedSessions
            if (json.isBlank()) emptyList()
            else gson.fromJson<List<SavedRemoteSession>>(
                json, object : TypeToken<List<SavedRemoteSession>>() {}.type
            ).orEmpty().filter { (it.baseURL as String?) != null }
        } catch (_: Exception) {
            emptyList()
        }
        _savedSessions.value = decoded
        // Migration: seed the list with the pre-existing single server.
        if (decoded.isEmpty()) {
            normalizeBaseURL(prefs.remoteBaseURL)?.let { url ->
                _savedSessions.value = listOf(SavedRemoteSession(url, prefs.remoteUsername))
                persistSavedSessions()
            }
        }
    }

    private fun persistSavedSessions() {
        prefs.remoteSavedSessions = gson.toJson(_savedSessions.value)
    }

    private fun upsertSavedSession(baseUrl: String, username: String) {
        val s = SavedRemoteSession(baseUrl, username)
        _savedSessions.value = listOf(s) + _savedSessions.value.filter { it.baseURL != baseUrl }
        persistSavedSessions()
    }

    /** Password stored for a saved session, or null if it never had one. */
    fun password(session: SavedRemoteSession): String? =
        securePrefs.getString(pwKey(session.baseURL), null)

    /** Remove a saved session and its stored password. */
    fun forget(session: SavedRemoteSession) {
        securePrefs.edit().remove(pwKey(session.baseURL)).apply()
        _savedSessions.value = _savedSessions.value.filter { it.baseURL != session.baseURL }
        persistSavedSessions()
    }

    fun rebuildConfigFromDefaults() {
        val active = prefs.remoteIsActive
        val url = normalizeBaseURL(prefs.remoteBaseURL)
        val next = if (active && url != null) {
            RemoteServerConfig(url, prefs.remoteUsername.ifBlank { null })
        } else null
        if (next != configFlow.value) cachedClient = null
        configFlow.value = next
    }

    /** (baseUrl, username) from persisted prefs — survives sign-out for login prefill. */
    fun lastKnownDefaults(): Pair<String?, String?> =
        normalizeBaseURL(prefs.remoteBaseURL) to prefs.remoteUsername.ifBlank { null }

    /** Persist a new server configuration and make it the active session. */
    fun save(baseUrl: String, username: String, password: String) {
        val normalized = normalizeBaseURL(baseUrl) ?: return
        prefs.remoteBaseURL = normalized
        prefs.remoteUsername = username
        if (password.isEmpty()) {
            securePrefs.edit().remove(pwKey(normalized)).apply()
        } else {
            securePrefs.edit().putString(pwKey(normalized), password).apply()
        }
        upsertSavedSession(normalized, username)
        prefs.remoteIsActive = true
        // New credentials → new client (and a fresh, locked cookie jar).
        cachedClient = null
        isUnlocked.value = false
        storageFlow.value = null
        storageRefreshedAt = null
        rebuildConfigFromDefaults()
    }

    /**
     * Sign out: marks the session inactive but keeps the URL/username for prefill AND
     * the stored password, so reconnecting needs no retyping.
     */
    fun clear() {
        prefs.remoteIsActive = false
        configFlow.value = null
        storageFlow.value = null
        storageRefreshedAt = null
        isUnlocked.value = false
        cachedClient = null
    }

    fun resolvedPassword(): String? =
        config?.let { securePrefs.getString(pwKey(it.baseUrl), null) }

    /** The shared client for the active session, or null when signed out. */
    @Synchronized
    fun client(): RemoteApiClient? {
        val cfg = config ?: return null
        cachedClient?.let { if (it.baseUrl == cfg.baseUrl) return it }
        return RemoteApiClient(cfg, resolvedPassword()).also { cachedClient = it }
    }

    /** Best-effort `/api/storage`; keeps the last good value on failure. */
    suspend fun refreshStorage(client: RemoteApiClient) {
        try {
            storageFlow.value = client.storage()
            storageRefreshedAt = System.currentTimeMillis()
        } catch (_: Exception) {
            // keep last good value
        }
    }

    fun markUnlocked() { isUnlocked.value = true }
    fun markLocked() { isUnlocked.value = false }

    companion object {
        /**
         * Accepts `ecobox.example.com`, `https://ecobox.example.com/` or
         * `http://192.168.1.10:3000`. Returns null if not a usable URL.
         */
        fun normalizeBaseURL(raw: String): String? {
            var s = raw.trim()
            if (s.isEmpty()) return null
            if (!s.startsWith("http://") && !s.startsWith("https://")) s = "https://$s"
            s = s.trimEnd('/')
            val parsed = s.toHttpUrlOrNull()
            if (parsed == null || parsed.host.isEmpty()) return null
            return s
        }
    }
}
