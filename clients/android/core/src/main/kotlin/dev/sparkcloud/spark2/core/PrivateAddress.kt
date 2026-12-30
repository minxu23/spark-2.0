package dev.sparkcloud.spark2.core

import java.util.UUID
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** An address that is itself the key, such as the member feed of a podcast. The rules are those of `PrivateAddress.swift`. */
internal object PrivateAddress {
    private val NAMES = setOf("token", "auth", "authkey", "auth_key", "key", "apikey", "api_key", "access_token", "accesstoken", "sig", "signature", "secret",
                              "pass", "password", "pwd", "user_token", "feed_token", "hash")

    fun looks(address: String): Boolean {
        val url = address.toHttpUrlOrNull() ?: return false
        if (listOf("youtube.com", "youtu.be").any { url.host == it || url.host.endsWith(".$it") }) return false
        if ((0 until url.querySize).any { url.queryParameterName(it).lowercase() in NAMES && !url.queryParameterValue(it).isNullOrEmpty() }) return true
        return url.pathSegments.any { part -> part.lowercase() == "private" || isLong(if (part.substringAfterLast('.', "").lowercase() in listOf("rss", "xml", "atom")) part.substringBeforeLast('.') else part) }
    }

    /** A long run of letters and digits. Titles in an address have hyphens, public hosts use shorter names or a UUID. */
    private fun isLong(part: String) = part.length >= 32 && !isUuid(part) && part.any { it.isDigit() } && part.any { it.isLetter() } && part.count { it == '-' } <= part.length / 16

    private fun isUuid(part: String) = part.length == 36 && try { UUID.fromString(part); true } catch (_: IllegalArgumentException) { false }
}

/** What two addresses of the same source have in common, however they were written. Only for comparing. The rules are those of `FeedKey` in `MacFeeds.swift`. */
internal object FeedKey {
    fun of(address: String): String {
        val url = address.toHttpUrlOrNull() ?: return address
        var host = url.host.removePrefix("www.")
        val path = url.encodedPath.split('/').filter { it.isNotEmpty() }
        if (host == "youtube.com" || host == "m.youtube.com") {
            fun value(name: String) = url.queryParameter(name)?.ifEmpty { null }
            (value("playlist_id") ?: value("list") ?: value("channel_id") ?: path.getOrNull(1)?.takeIf { path[0] == "channel" })?.let { return "youtube:$it" }
            host = "youtube.com"
        }
        return host + (if (url.port == 80 || url.port == 443) "" else ":${url.port}") + path.joinToString("") { "/$it" } + url.encodedQuery?.ifEmpty { null }?.let { "?$it" }.orEmpty()
    }
}
