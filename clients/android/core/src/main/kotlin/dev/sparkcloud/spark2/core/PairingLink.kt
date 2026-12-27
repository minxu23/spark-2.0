package dev.sparkcloud.spark2.core

import java.security.SecureRandom
import java.util.Base64
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

internal val json = Json { ignoreUnknownKeys = true }

/** Reads what somebody else wrote. The parser goes one call deeper for every bracket and keeps an object for every value, so a small file could otherwise end the app. */
internal fun elementOrNull(text: String): JsonElement? {
    var depth = 0
    var values = 0
    var isQuoted = false
    var place = 0
    while (place < text.length) {
        val char = text[place++]
        if (isQuoted) { if (char == '\\') place += 1 else if (char == '"') isQuoted = false; continue }
        when (char) {
            '"' -> isQuoted = true
            '[', '{' -> { depth += 1; values += 1 }
            ']', '}' -> depth -= 1
            ',' -> values += 1
        }
        if (depth > 200 || values > 800_000) return null
    }
    return try { json.parseToJsonElement(text) } catch (_: SerializationException) { null }
}

/** Null for anything that is not the expected JSON. The text itself never reaches a message. */
internal inline fun <reified T> decodeOrNull(text: String): T? = try {
    json.decodeFromString<T>(text)
} catch (_: SerializationException) {
    null
} catch (_: IllegalArgumentException) {
    null
}

@Serializable
enum class ServiceMode(val title: String) {
    @SerialName("team") TEAM("Spark Team"),
    @SerialName("cloud") CLOUD("Spark Cloud"),
    /** The person's own Mac, whose library goes on this phone. It is no service that is read from. */
    @SerialName("personal") PERSONAL("Mac");

    /** The name the service itself uses. */
    val key get() = name.lowercase(java.util.Locale.ROOT)
}

/**
 * Where a service can be reached, and the one certificate to accept there.
 * Without a fingerprint the system's certificate authorities decide. Neither check falls back to the other.
 */
@Serializable
data class ServiceRoute(val addresses: List<String>, val certificate: String? = null) {
    init {
        if (addresses.size !in 1..4 || !addresses.all(::isAddress) || certificate?.matches(FINGERPRINT) == false) {
            throw LinkProblem(LinkProblem.Kind.DAMAGED)
        }
    }

    /** Tells one service from another. The names that a service gives itself prove nothing. */
    internal val place get() = certificate ?: addresses.map { it.toHttpUrlOrNull()?.let { url -> url.host + ":" + url.port }.orEmpty() }.toSortedSet().joinToString(",")

    val hosts get() = addresses.map { it.toHttpUrlOrNull()?.host.orEmpty() }

    companion object {
        private val FINGERPRINT = Regex("[0-9a-f]{64}")
        // A host and a port only: no account, path, query or fragment.
        private val ADDRESS = Regex("""https://[^/?#@\\\s]+/?""")

        fun isAddress(text: String) = text.matches(ADDRESS) && text.toHttpUrlOrNull() != null
    }
}

class LinkProblem(val kind: Kind) : IllegalArgumentException(kind.words) {
    enum class Kind(val words: String) {
        NOT_PAIRING("这不是 Spark 的配对二维码。"),
        NEWER_VERSION("这个二维码来自更新版本的 Spark，请先更新手机上的 App。"),
        DAMAGED("配对信息不完整，请重新扫描或重新生成二维码。"),
    }
}

/**
 * The content of a pairing QR code: `spark2://pair?d=<base64url JSON>`.
 * It holds a one-time code. Read it, drop the text, and never log or send the link itself.
 */
class PairingLink(val service: ServiceMode, val route: ServiceRoute, val code: String) {
    init {
        // A Mac always names its certificate. A link without one would let any server on the internet pose as the person's Mac.
        if (!code.matches(CODE) || service == ServiceMode.PERSONAL && route.certificate == null) throw LinkProblem(LinkProblem.Kind.DAMAGED)
    }

    override fun toString() = "PairingLink(${service.key})"

    @Serializable
    private class Content(val service: ServiceMode, val at: List<String>, val cert: String? = null, val code: String)

    @Serializable
    private class Version(val spark: Int)

    companion object {
        private val CODE = Regex("[a-zA-Z0-9_-]{43}")
        private val LINK = Regex("""(?i:spark2://pair)/?\?d=([^&#]*)""")

        fun parse(text: String): PairingLink {
            val found = text.trim().takeIf { it.length <= 4096 }?.let(LINK::matchEntire)
                ?: throw LinkProblem(LinkProblem.Kind.NOT_PAIRING)
            val damaged = LinkProblem(LinkProblem.Kind.DAMAGED)
            val content = try {
                val encoded = found.groupValues[1].trimEnd('=').replace('+', '-').replace('/', '_')
                String(Base64.getUrlDecoder().decode(encoded), Charsets.UTF_8)
            } catch (_: IllegalArgumentException) {
                throw damaged
            }
            val version = decodeOrNull<Version>(content)?.spark ?: throw damaged
            if (version < 1) throw damaged
            if (version > 1) throw LinkProblem(LinkProblem.Kind.NEWER_VERSION)
            val link = decodeOrNull<Content>(content) ?: throw damaged
            return PairingLink(link.service, ServiceRoute(link.at, link.cert), link.code)
        }
    }
}

object DeviceCredential {
    /** A credential chosen before the request, so that a lost reply can be checked instead of guessed. */
    fun make(): String {
        val bytes = ByteArray(32).also(SecureRandom()::nextBytes)
        return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
    }
}
