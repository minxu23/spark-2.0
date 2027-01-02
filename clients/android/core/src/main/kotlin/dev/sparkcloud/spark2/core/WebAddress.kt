package dev.sparkcloud.spark2.core

import java.net.InetAddress
import java.net.URI
import java.net.URISyntaxException
import java.net.UnknownHostException
import okhttp3.Dns
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Which addresses on the web Spark opens by itself. The rules are those of `FeedSource.swift`. */
object WebAddress {
    internal fun imageAllowed(url: String, article: String): Boolean {
        if (!safeReference(url)) return false
        return identity(encrypted(url) ?: url) != identity(encrypted(article) ?: article)
    }

    private val privateField = Regex("token|cookie|password|passwd|session|credential|secret|signature|authorization|api[_-]?key|^(code|auth|ticket|sid|sig|key|pass_ticket|uin|wxtoken)$", RegexOption.IGNORE_CASE)

    /** Never hand a browser session link to the archive or the image loader. */
    fun shareable(address: String) = encrypted(address) != null && safeReference(address)

    // Private network references can remain as text. The network loader still refuses them on every hop.
    private fun safeReference(address: String): Boolean {
        val url = address.toHttpUrlOrNull() ?: return false
        return url.username.isEmpty() && url.password.isEmpty() && url.queryParameterNames.none(privateField::containsMatchIn) &&
            url.fragment.orEmpty().split('&', '?', ';').none { privateField.containsMatchIn(it.substringBefore('=')) } &&
            url.pathSegments.none { privateField.containsMatchIn(it.substringBefore('=')) && '=' in it }
    }

    /** Spark looks for nothing but the paired computer in the network at home. OkHttp has already written every form of an IPv4 address with four numbers. */
    internal fun isPrivate(host: String): Boolean {
        val name = host.lowercase().removeSuffix(".")
        val numbers = name.split('.').map { it.toIntOrNull() }
        if (numbers.size == 4 && numbers.all { it != null && it in 0..255 }) {
            val (first, second) = numbers.map { it!! }
            return first in listOf(0, 10, 127) || first >= 224 || first == 169 && second == 254 || first == 192 && second == 168 ||
                first == 172 && second in 16..31 || first == 100 && second in 64..127
        }
        // Names without a dot are known at home only.
        return '.' !in name || ':' in name || HOME.any(name::endsWith) || isNumber(name)
    }

    private val HOME = listOf(".local", ".localhost", ".internal", ".home.arpa", ".lan")

    /** An older way to write an address, such as 0x7f.1, that a resolver may still understand. */
    private fun isNumber(name: String) = name.split('.').all { part -> part.matches(Regex("(0[xX][0-9a-fA-F]*|[0-9]+)")) }

    /** Nearly every address that is named without encryption also has it. */
    fun encrypted(text: String): String? {
        val url = text.trim().toHttpUrlOrNull() ?: return null
        if (url.username.isNotEmpty() || url.password.isNotEmpty() || isPrivate(url.host)) return null
        if (url.isHttps) return url.toString()
        // The port of the plain address belongs to it only when it is the usual one.
        return url.newBuilder().scheme("https").port(if (url.port == 80) 443 else url.port).build().toString()
    }

    fun host(address: String): String? = address.toHttpUrlOrNull()?.host

    /** What a link without a title is called, as in Spark 1.0: the host without "www." and the path, without the query. */
    fun linkTitle(address: String): String? = address.toHttpUrlOrNull()?.let { url ->
        (url.host.removePrefix("www.") + url.pathSegments.joinToString("") { "/$it" }).trimEnd('/').firstPoints(200)
    }

    /** The part of a host that belongs to one owner. */
    private fun site(url: HttpUrl) = url.topPrivateDomain() ?: url.host

    /** Where every author has a part of the path or a name before the host. */
    private val SHARED = listOf("medium.com", "github.com", "gitlab.com", "substack.com")

    /** Who speaks at this address, as far as it can tell. */
    fun owner(address: String): String? {
        val url = address.toHttpUrlOrNull() ?: return null
        val site = site(url)
        if (site !in SHARED) return site
        if (url.host.removePrefix("www.") != site) return url.host
        return site + "/" + (url.pathSegments.firstOrNull { it.startsWith("@") } ?: url.pathSegments.first())
    }

    /** Whether a page may load this script or style: only from its own site and never from the network at home. */
    fun isOwnPart(page: String, part: String): Boolean {
        val from = page.toHttpUrlOrNull() ?: return false
        val url = part.toHttpUrlOrNull() ?: return false
        return url.isHttps && !isPrivate(url.host) && site(url) == site(from)
    }

    /** The page that opened may belong to the same site under another name, and to no other. */
    fun isSameSite(one: String, other: String): Boolean {
        val first = one.toHttpUrlOrNull() ?: return false
        val second = other.toHttpUrlOrNull() ?: return false
        return first.isHttps && second.isHttps && first.port == second.port && second.username.isEmpty() && second.password.isEmpty() &&
            first.host.removePrefix("www.") == second.host.removePrefix("www.")
    }

    fun isMedium(address: String): Boolean = address.toHttpUrlOrNull()?.host.orEmpty().let { it == "medium.com" || it.endsWith(".medium.com") }

    /** The one step to medium.com that a publication under its own name asks of a reader without cookies, and that leads straight back. */
    fun isMediumIdentity(address: String, origin: String): Boolean {
        val url = address.toHttpUrlOrNull() ?: return false
        if (!url.isHttps || url.port != 443 || url.host.removePrefix("www.") != "medium.com" || !url.encodedPath.startsWith("/m/global-identity")) return false
        return isSameSite(origin, url.queryParameter("redirectUrl") ?: return false)
    }

    /** It names a whole site and no page of it. */
    internal fun isSite(address: String): Boolean = address.trim().toHttpUrlOrNull()?.let { it.encodedPath == "/" && it.encodedQuery.isNullOrEmpty() && it.encodedFragment.isNullOrEmpty() } == true

    /** Two places of one page may hold two articles, such as the parts of a weekly. */
    internal fun areParts(one: String?, title: String, other: String?, otherTitle: String): Boolean {
        fun place(link: String?) = link?.substringAfter('#', "").orEmpty()
        return title != otherTitle && place(one).isNotEmpty() && place(other).isNotEmpty() && place(one) != place(other)
    }

    /** The same for two addresses of one page: without the marks of advertising and the place in the page. */
    fun identity(address: String): String {
        video(address)?.let { return "video:$it" }
        val url = address.trim().toHttpUrlOrNull() ?: return address
        // A paper has a page, a text and a PDF, and a post has the names of two sites.
        Paper.arxiv(url)?.let { return "arxiv:$it" }
        XPost.id(url)?.let { return "x:$it" }
        val kept = url.encodedQuery.orEmpty().split('&').filter { item ->
            val name = item.substringBefore('=').lowercase()
            item.isNotEmpty() && !name.startsWith("utm_") && name !in listOf("fbclid", "gclid", "spm")
        }
        val builder = url.newBuilder().scheme("https").encodedQuery(kept.joinToString("&").ifEmpty { null })
        if (url.port == 80) builder.port(443)
        // Some sites tell their pages apart by it.
        val place = url.encodedFragment
        if (place != null && !place.startsWith("/") && !place.startsWith("!")) builder.fragment(null)
        return builder.build().toString()
    }

    private val VIDEO = Regex("[A-Za-z0-9_-]{11}")

    /** The episode that a YouTube address names, or null for every other page. */
    fun video(address: String): String? {
        val url = address.trim().toHttpUrlOrNull() ?: return null
        val steps = url.pathSegments
        val id = when (url.host) {
            "youtu.be" -> steps.firstOrNull()
            "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com" -> when {
                steps.first() == "watch" -> url.queryParameter("v")
                steps.first() in listOf("shorts", "live", "embed") -> steps.getOrNull(1)
                else -> null
            }
            else -> null
        }
        return id?.takeIf(VIDEO::matches)
    }

    /** A name on the web may lead into the network at home. Asked where the connection is made, because the answer can change. */
    internal val dns = Dns { host ->
        val found = Dns.SYSTEM.lookup(host).filterNot(::isAtHome)
        if (found.isEmpty()) throw UnknownHostException(host)
        found
    }

    /** Fails when the name is unknown or leads into the network at home. Waits for the answer. */
    fun check(address: String) { dns.lookup(address.toHttpUrlOrNull()?.host ?: throw UnknownHostException(address)) }

    internal fun isAtHome(address: InetAddress): Boolean {
        if (address.isLoopbackAddress || address.isAnyLocalAddress || address.isLinkLocalAddress || address.isSiteLocalAddress || address.isMulticastAddress) return true
        val bytes = address.address
        // Shared addresses of a provider or of a private overlay network, 100.64.0.0/10.
        if (bytes.size == 4 && bytes[0].toInt() == 100 && bytes[1].toInt() and 0xC0 == 0x40) return true
        // Local addresses of version 6, fc00::/7.
        return bytes.size == 16 && bytes[0].toInt() and 0xFE == 0xFC
    }
}

/** Addresses inside shared or pasted text, after `LinkText.swift`. Many apps share 「标题… 链接 提示语」. */
object LinkText {
    fun containsPrivateLink(text: String) = ADDRESS.findAll(text).any { !WebAddress.shareable(trimmed(it.value)) }

    class Found(val address: String, val rest: String)

    /** No address holds these as they are. */
    private val ADDRESS = Regex("https?://[^\\s“”‘’「」『』（）【】《》〈〉，。！？；：、…<>\"]+", RegexOption.IGNORE_CASE)
    private val SPACES = Regex("\\s+")

    /** The address and the words around it. Null for a text of its own that only mentions a page, or that names more than one. */
    fun only(text: String): Found? {
        // Looking for addresses in a whole book would take long, and it is no shared link.
        if (text.length > 4000) return null
        val found = ADDRESS.findAll(text).mapNotNull { match ->
            val words = trimmed(match.value)
            normal(words)?.let { Triple(it, match.range.first, words.length) }
        }.toList()
        val (address, start, length) = found.firstOrNull() ?: return null
        if (found.any { it.first != address }) return null
        val rest = text.replaceRange(start, start + length, " ").trim().replace(SPACES, " ")
        return if (rest.length <= 200) Found(address, rest) else null
    }

    /** What the person typed into a field for an address, also without its beginning. */
    fun typed(text: String): String? {
        val words = text.trim()
        if (words.isEmpty() || words.any(Char::isWhitespace)) return only(words)?.address
        val whole = if ("://" in words) words else "https://$words"
        return normal(whole)?.takeIf { '.' in WebAddress.host(it).orEmpty() }
    }

    /** Other letters than those of an address are written as the web expects them. */
    private fun normal(text: String): String? {
        val url: HttpUrl = text.toHttpUrlOrNull() ?: return null
        return try { if (URI(text).host != null) text else url.toString() } catch (_: URISyntaxException) { url.toString() }
    }

    private fun trimmed(source: String): String {
        var text = source
        while (text.isNotEmpty()) {
            val last = text.last()
            fun isOpen(open: Char, close: Char) = last == close && text.count { it == open } < text.count { it == close }
            if (last !in ".,;:!?'*\"" && !isOpen('(', ')') && !isOpen('[', ']')) break
            text = text.dropLast(1)
        }
        return text
    }
}
