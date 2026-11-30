package com.oriolgomez.ecobox.playback

import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.net.URI
import java.util.concurrent.TimeUnit

enum class RadioAuthResult { OK, BAD_CREDENTIALS, NETWORK_ERROR, MISSING_CREDENTIALS }

/**
 * HTTP Basic-auth preflight and validation for internet-radio streams.
 * Mirrors the iOS FilePlaybackView radio-auth flow (`checkBasicAuthRequired` /
 * `trySaveCredentialsAndReload`).
 */
object RadioAuth {

    private val client = OkHttpClient.Builder()
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(5, TimeUnit.SECONDS)
        .build()

    /** True when the stream answers 401 with a `Basic` WWW-Authenticate challenge. */
    fun requiresBasicAuth(url: String): Boolean {
        val scheme = try { URI(url).scheme?.lowercase() } catch (_: Exception) { null }
        if (scheme != "http" && scheme != "https") return false
        // HEAD first; some servers reject HEAD, so fall back to a 1-byte ranged GET.
        try {
            client.newCall(Request.Builder().url(url).head().build()).execute().use { r ->
                if (r.code == 401) return isBasic(r)
                return false
            }
        } catch (_: Exception) {
        }
        return try {
            client.newCall(
                Request.Builder().url(url).header("Range", "bytes=0-0").get().build()
            ).execute().use { r -> r.code == 401 && isBasic(r) }
        } catch (_: Exception) {
            false
        }
    }

    /** Validates [user]/[pass] with a ranged GET carrying a Basic Authorization header. */
    fun validate(url: String, user: String, pass: String): RadioAuthResult {
        return try {
            val token = android.util.Base64.encodeToString(
                "$user:$pass".toByteArray(), android.util.Base64.NO_WRAP
            )
            client.newCall(
                Request.Builder().url(url)
                    .header("Authorization", "Basic $token")
                    .header("Range", "bytes=0-0")
                    .get().build()
            ).execute().use { r ->
                if (r.isSuccessful || r.code == 206) RadioAuthResult.OK
                else RadioAuthResult.BAD_CREDENTIALS
            }
        } catch (_: Exception) {
            RadioAuthResult.NETWORK_ERROR
        }
    }

    private fun isBasic(r: Response): Boolean =
        r.header("WWW-Authenticate")?.lowercase()?.contains("basic") == true
}
