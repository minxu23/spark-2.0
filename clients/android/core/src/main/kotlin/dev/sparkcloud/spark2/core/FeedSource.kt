package dev.sparkcloud.spark2.core

import java.io.IOException
import java.io.InterruptedIOException
import java.net.UnknownHostException
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.SerializationException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonObject
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** A subscription of this phone. */
@Serializable
data class Feed internal constructor(
    val id: String,
    val title: String,
    /** One of [KINDS]. Its articles come to that part of the shelf. */
    val kind: String,
    /** A name that the person chose, to find it among many. */
    val group: String = "",
    @SerialName("skipsShorts") internal val legacySkip: Boolean = false,
    val shortsChoice: Boolean? = null,
    /** As it was entered: the page of a channel, or the feed itself. */
    val address: String,
    /** Where the feed lies, once that is known. */
    internal val feed: String? = null,
    internal val added: Long,
    /** How many of the articles that are already there come in the first time. */
    internal val start: Int,
    /** Unix seconds, as all moments here. */
    val checked: Long? = null,
    val attempted: Long? = null,
    val failure: String? = null,
    /** When something new came last. */
    val arrived: Long? = null,
    /** Articles that are older came before the subscription. */
    internal val since: Long? = null,
    /** The date of the newest one that was seen. */
    internal val latest: Long? = null,
    /** What the server gave with the feed when it was read last. */
    internal val mark: String? = null,
    /** The marks of what was taken or left out. */
    internal val seen: List<String> = emptyList(),
    val paused: Boolean = false,
    /** Asked only when the person asks this one source, neither on opening nor with the others. */
    val manual: Boolean = false,
    /** What the Mac said last. A choice made here stays until the Mac's changes. */
    internal val macManual: Boolean? = null,
    internal val macShorts: Boolean? = null,
    internal val pending: List<FeedItem> = emptyList(),
    /** Last completed playlist check, in Unix seconds. */
    internal val wholeAt: Long? = null,
) {
    val skipsShorts get() = skipsShortsAs(kind)
    fun skipsShortsAs(kind: String) = shortsChoice ?: macShorts ?: skipsShortsByDefault(kind)
    internal val places get() = listOfNotNull(address, feed).distinct()

    companion object {
        val KINDS = listOf("信息", "播客", "会议")
        fun skipsShortsByDefault(kind: String) = kind == "播客"
    }
}

data class VideoName(val title: String, val channel: String)

/** Finds and reads feeds on the network. The rules are those of `FeedSource.swift`. */
internal class FeedSource(private val load: Load) {
    fun interface Load {
        /** With a [body] of JSON it is sent there. The [mark] of an earlier answer is refused with 304 when there is nothing newer. */
        suspend fun load(address: String, body: String?, mark: String?): WebLoader.Answer

        /** With headers that the server wants to see. */
        suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>): WebLoader.Answer = load(address, body, mark)
    }

    /** The words are shown to the person. */
    class Failure(val words: String) : Exception(words)

    class Found(
        val title: String,
        /** Where the feed lies. */
        val address: String,
        val items: List<FeedItem>,
        /** The videos of a channel, without dates, and reaching further back than its feed. */
        val isNewestFirst: Boolean = false,
        val mark: String? = null,
        val more: List<FeedItem> = emptyList(),
        val isAll: Boolean = false,
        val isChannelUploads: Boolean = false,
    ) {
        val kind get() = if (items.any { it.isEpisode }) "播客" else "信息"
    }

    private suspend fun get(address: String, mark: String? = null): WebLoader.Answer = load.load(WebAddress.encrypted(address) ?: throw Failure("地址不对。"), null, mark)

    // Finding

    /** Reads a feed from its own address or from a page that names it. */
    suspend fun find(address: String, skipsShorts: Boolean = false, mark: String? = null, whole: Boolean = true): Found {
        val url = address.toHttpUrlOrNull() ?: throw Failure("地址不对。")
        known(url, skipsShorts, whole)?.let { return it }
        val answer = get(address, mark)
        val base = answer.address.toHttpUrl()
        FeedReader.read(answer.data, base)?.let { return Found(it.title.ifEmpty { url.host }, answer.lasting, it.items, mark = answer.mark) }
        val next = named(String(answer.data, 0, minOf(answer.data.size, 1_000_000)), base) ?: throw Failure("这个网页没有提供订阅地址。可以换成它的 RSS 或 Atom 地址再试。")
        val feed = get(next)
        val read = FeedReader.read(feed.data, feed.address.toHttpUrl()) ?: throw Failure("这个网页给出的订阅地址读不出来。")
        return Found(read.title.ifEmpty { url.host }, feed.lasting, read.items)
    }

    /** Reads a subscription again. Null when the server has nothing newer. */
    suspend fun read(feed: Feed, whole: Boolean): Found? {
        val place = feed.feed ?: feed.address
        val found = try { find(place, feed.skipsShorts, feed.mark, whole) } catch (problem: Exception) {
            if (feed.mark != null && (problem as? WebLoader.Refused)?.status == 304) return null
            // The place may have been one for a short time. What the person entered counts.
            val isGone = problem is Failure || problem is UnknownHostException || problem is WebLoader.Refused && problem.status in 400..499 && problem.status != 429
            if (!isGone || place == feed.address) throw problem
            try { find(feed.address, feed.skipsShorts, whole = whole) } catch (_: Failure) { throw problem } catch (_: WebLoader.Refused) { throw problem }
        } catch (_: OutOfMemoryError) { throw WebLoader.TooLarge() }
        found.items.forEach { it.stamps }
        return found
    }

    private fun HttpUrl.playlistId(skipsShorts: Boolean) = queryParameter("playlist_id")
        ?: queryParameter("channel_id")?.let { (if (skipsShorts) "UULF" else "UU") + it.drop(2) }

    /** Places that do not name their feeds on the page. Null for all others. */
    private suspend fun known(url: HttpUrl, skipsShorts: Boolean, whole: Boolean): Found? {
        val parts = url.pathSegments.filter { it.isNotEmpty() }
        if (url.host == "podcasts.apple.com") {
            val id = parts.lastOrNull()?.let { SHOW.matchEntire(it) }?.groupValues?.get(1) ?: throw Failure("请使用这个播客的节目页地址。")
            val results = tree(get("https://itunes.apple.com/lookup?entity=podcast&id=$id").data)["results"] as? JsonArray
            return find((results?.firstOrNull() as? JsonObject)?.word("feedUrl") ?: throw Failure("Apple 播客没有给出这个节目的订阅地址。"))
        }
        if (url.host.endsWith(".substack.com") && parts.singleOrNull() in listOf("podcast", "archive")) return find("https://${url.host}/feed")
        if (url.host !in YOUTUBE) return null
        if (parts == listOf("feeds", "videos.xml")) {
            // Everything that a channel shows is also a list of its own, and so are its longer videos. The list does not tell which are short.
            val list = url.playlistId(skipsShorts)
            return try {
                val read = FeedReader.read(get(url.toString()).data, url) ?: throw Failure("YouTube 没有给出这个频道的内容。")
                // Even a short feed can omit older videos and additions at the end.
                val all = if (whole && list != null && !list.startsWith("UU")) {
                    try { playlist(list, whole = true) }
                    catch (stop: CancellationException) { throw stop }
                    catch (_: Exception) { null } // The feed still counts. Retry the list next time.
                } else null
                val named = read.items.mapTo(hashSetOf()) { it.video }
                Found(read.title, url.toString(), read.items, more = all?.items.orEmpty().filterNot { it.video in named },
                    isAll = all != null && !all.stalled)
            } catch (refused: WebLoader.Refused) {
                if (list == null || refused.status != 404 && refused.status < 500) throw refused
                // Some lists have no feed, as Spark 1.0 found out, and at times YouTube answers for none of them.
                val (title, items) = playlist(list)
                Found(title, url.toString(), items, isNewestFirst = list.startsWith("UU"),
                    isChannelUploads = !skipsShorts && url.queryParameter("playlist_id") == null)
            }
        }
        url.queryParameter("list")?.takeIf(LIST::matches)?.let { return known("$VIDEOS?playlist_id=$it".toHttpUrl(), skipsShorts, whole) }
        var channel = if (parts.firstOrNull() == "channel") parts.getOrNull(1).orEmpty() else ""
        val name = parts.firstOrNull()
        if (channel.isEmpty() && name != null && (name.startsWith("@") || name in listOf("c", "user"))) {
            val page = "https://www.youtube.com/" + if (name.startsWith("@")) name else parts.take(2).joinToString("/")
            channel = ((ask("navigation/resolve_url") { put("url", page) }["endpoint"] as? JsonObject)?.get("browseEndpoint") as? JsonObject)?.word("browseId").orEmpty()
        }
        if (!CHANNEL.matches(channel)) throw Failure("没有认出这个频道，请使用频道页或播放列表的地址。")
        return known("$VIDEOS?channel_id=$channel".toHttpUrl(), skipsShorts, whole)
    }

    suspend fun videoName(video: String): VideoName? {
        val site = "https://www.youtube.com"
        val answer = try {
            withTimeoutOrNull(8_000) { load.load("$site/oembed?format=json&url=$site/watch?v=$video", null, null) }
        } catch (_: IOException) { null } ?: return null
        val fields = elementOrNull(String(answer.data)) as? JsonObject ?: return null
        fun line(key: String) = (fields[key] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
            .replace(Regex("[\r\n\u000B\u000C\u0085\u2028\u2029]"), " ").trim().firstPoints(200)
        val title = line("title")
        val channel = line("author_name")
        return if (title.isEmpty() && channel.isEmpty()) null else VideoName(title, channel)
    }

    // YouTube without a feed

    private fun tree(data: ByteArray): JsonObject = elementOrNull(String(data)) as? JsonObject ?: throw Failure("网站的回答读不出来。")
    private fun JsonObject.word(name: String) = (this[name] as? JsonPrimitive)?.contentOrNull

    private suspend fun ask(operation: String, fields: kotlinx.serialization.json.JsonObjectBuilder.() -> Unit): JsonObject {
        val body = buildJsonObject {
            fields()
            putJsonObject("context") { putJsonObject("client") { put("clientName", "WEB"); put("clientVersion", "2.20260101.00.00"); put("hl", "en") } }
        }
        return tree(load.load("https://www.youtube.com/youtubei/v1/$operation?prettyPrint=false", body.toString(), null).data)
    }

    private data class Playlist(val title: String, val items: List<FeedItem>, val stalled: Boolean, val isCut: Boolean)

    private suspend fun playlist(id: String, whole: Boolean = false): Playlist {
        val items = linkedMapOf<String, FeedItem>()
        var rows = 0
        var next: String? = null
        fun JsonObject.inner(name: String) = this[name] as? JsonObject
        fun token(value: JsonElement): String? = when (value) {
            is JsonObject -> value.inner("continuationCommand")?.word("token") ?: value.values.firstNotNullOfOrNull(::token)
            is JsonArray -> value.firstNotNullOfOrNull(::token)
            else -> null
        }
        fun add(name: String, title: String) {
            rows++
            if (title !in listOf("", "[Private video]", "[Deleted video]")) items.putIfAbsent(name, FeedItem(title, "https://www.youtube.com/watch?v=$name", video = name))
        }
        fun walk(value: JsonElement) {
            if (value is JsonArray) {
                // Only a continuation beside videos belongs to the list itself.
                if (value.any { it is JsonObject && ("lockupViewModel" in it || "playlistVideoRenderer" in it) }) {
                    for (row in value) if (row is JsonObject) {
                        val more = row["continuationItemRenderer"] ?: row["continuationItemViewModel"] ?: continue
                        next = token(more)
                    }
                }
                return value.forEach(::walk)
            }
            if (value !is JsonObject) return
            val video = value.inner("lockupViewModel")
            val name = video?.word("contentId")
            val row = value.inner("playlistVideoRenderer")
            val videoId = row?.word("videoId")
            if (name != null && video.word("contentType") == "LOCKUP_CONTENT_TYPE_VIDEO") {
                add(name, video.inner("metadata")?.inner("lockupMetadataViewModel")?.inner("title")?.word("content").orEmpty())
            } else if (videoId != null) {
                val title = row.inner("title")
                val run = (title?.get("runs") as? JsonArray)?.firstOrNull() as? JsonObject
                add(videoId, run?.word("text") ?: title?.word("simpleText").orEmpty())
            } else value.values.forEach(::walk)
        }
        var name = ""
        var stalled = false
        for (page in 1..25) {
            val continuation = next
            val answer = try {
                ask("browse") {
                    if (continuation == null) put("browseId", "VL$id") else put("continuation", continuation)
                }
            } catch (problem: IOException) {
                if (page == 1 || problem is WebLoader.Refused || problem is WebLoader.TooLarge) throw problem
                stalled = true
                break
            }
            if (page == 1) name = answer.inner("metadata")?.inner("playlistMetadataRenderer")?.word("title").orEmpty()
            val before = rows
            val known = items.size
            next = null
            walk(answer)
            stalled = page > 1 && rows == before
            if (!whole || next == null || items.size == known || items.size >= MOST_LISTED) break
        }
        if (items.isEmpty()) throw Failure("这个播放列表打不开，或者是空的。")
        return Playlist(name.removePrefix("Uploads from "), items.values.take(if (whole) MOST_LISTED else 15),
            stalled, stalled || whole && (next != null || items.size > MOST_LISTED))
    }

    class Whole(val items: List<FeedItem>, val isPartial: Boolean = false)

    suspend fun everything(feed: Feed): Whole {
        val url = (feed.feed ?: feed.address).toHttpUrlOrNull() ?: throw Failure("地址不对。")
        val list = if (url.host in YOUTUBE && url.encodedPath == "/feeds/videos.xml") url.playlistId(feed.skipsShorts) else null
        // A conditional request could return 304 without the entries we need here.
        val items = try {
            read(feed.copy(mark = null), whole = false)!!.items
        } catch (stop: CancellationException) { throw stop }
        catch (problem: Exception) {
            if (list == null) throw problem
            emptyList()
        }
        if (list == null) return Whole(items)
        val named = items.filterNot { feed.skipsShorts && it.isShort }
        val all = try { playlist(list, whole = true) }
        catch (stop: CancellationException) { throw stop }
        catch (problem: Exception) {
            if (named.isEmpty()) throw problem
            return Whole(named, isPartial = true)
        }
        val dated = named.asReversed().associateBy { it.video }
        val there = all.items.mapTo(hashSetOf()) { it.video }
        return Whole(named.filterNot { it.video in there } + all.items.map { dated[it.video] ?: it }, all.isCut)
    }

    // Lists from elsewhere

    data class Listed(val title: String, val address: String, val kind: String, val group: String)

    class Listing(val feeds: List<Listed>, /** Rows that have no feed. */ val left: Int)

    companion object {
        const val MOST_LISTED = 2000
        val YOUTUBE = listOf("youtube.com", "www.youtube.com", "m.youtube.com")
        private const val VIDEOS = "https://www.youtube.com/feeds/videos.xml"
        private val SHOW = Regex("id([0-9]+)")
        private val LIST = Regex("[A-Za-z0-9_-]{5,120}")
        private val CHANNEL = Regex("UC[A-Za-z0-9_-]{22}")
        private val NAMING = Regex("<link\\s([^<>]*)>", RegexOption.IGNORE_CASE)

        /** What the person typed or pasted, also without its beginning. */
        fun address(text: String): String? {
            val words = text.trim().let { if (it.startsWith("feed://", ignoreCase = true)) "https" + it.drop(4) else it }
            if (words.isEmpty() || words.any { it.isWhitespace() }) return null
            return WebAddress.encrypted(if ("://" in words) words else "https://$words")
        }

        /** The feed that a page names in its head. A feed of the articles goes before one of the comments. */
        fun named(page: String, base: HttpUrl): String? {
            val found = NAMING.findAll(page).mapNotNull { link ->
                val more = link.groupValues[1]
                if (FeedText.attribute("rel", more)?.lowercase()?.split(' ')?.contains("alternate") != true ||
                    FeedText.attribute("type", more)?.lowercase() !in listOf("application/rss+xml", "application/atom+xml")) return@mapNotNull null
                FeedText.attribute("href", more)?.let(base::resolve)?.let { FeedText.attribute("title", more).orEmpty() to it }
            }.take(50).toList()
            return (found.firstOrNull { (title, url) -> !title.contains("comment", ignoreCase = true) && "评论" !in title && "/comments/" !in url.encodedPath } ?: found.firstOrNull())?.second?.toString()
        }

        /** The subscriptions in an OPML file or in a list of Spark 1.0. Null for any other file. */
        fun list(data: ByteArray): Listing? {
            if (data.size > WebLoader.LIMIT) return null
            val rows = mutableListOf<Listed>()
            var left = 0
            val text = XmlText.decoded(data) ?: return null
            if (text.startsWith("{") || text.startsWith("[")) {
                val value = elementOrNull(text) ?: return null
                val list = value as? JsonArray ?: (value as? JsonObject)?.get("subscriptions") as? JsonArray ?: return null
                for (row in list) {
                    if (row !is JsonObject) return null
                    fun word(name: String) = (row[name] as? JsonPrimitive)?.contentOrNull.orEmpty()
                    val address = address(word("url"))
                    if (address == null || word("source_type") in listOf("article", "file")) { left += 1; continue }
                    val kind = when (word("kind")) { "track" -> "信息"; "conference" -> "会议"; else -> "播客" }
                    rows += Listed(word("name").ifBlank { WebAddress.host(address).orEmpty() }, address, kind, word("category"))
                }
            } else {
                var isOutline = false
                val groups = mutableListOf<String>()
                val isComplete = XmlText.read(text, object : XmlText.Reader {
                    override fun start(name: String, attributes: Map<String, String>) {
                        if (name.equals("opml", ignoreCase = true)) isOutline = true
                        if (!name.equals("outline", ignoreCase = true)) return
                        val title = listOfNotNull(attributes["title"], attributes["text"]).firstOrNull { it.isNotBlank() }.orEmpty()
                        val feed = attributes.entries.firstOrNull { it.key.equals("xmlurl", ignoreCase = true) }?.value
                        val address = feed?.let(::address)
                        if (address != null) {
                            val host = WebAddress.host(address).orEmpty()
                            rows += Listed(title.ifEmpty { host }, address, if (host.endsWith("youtube.com")) "播客" else "信息", groups.lastOrNull { it.isNotEmpty() }.orEmpty())
                        } else if (feed != null) left += 1
                        groups += if (feed == null) title else ""
                    }

                    override fun text(words: String) = Unit
                    override fun end(name: String) { if (name.equals("outline", ignoreCase = true)) groups.removeAt(groups.lastIndex) }
                })
                if (!isComplete || !isOutline) return null
            }
            return Listing(rows.distinctBy { it.address }, left)
        }

        // Words

        fun message(problem: Exception): String = when (problem) {
            is Failure -> problem.words
            is PageReader.Offline -> "没有网络，连上后再试。"
            is WebLoader.Refused -> when (problem.status) {
                404, 410 -> "地址已经失效（${problem.status}）。"
                401, 403, 429 -> "网站拒绝了读取（${problem.status}），过一会儿再试。"
                else -> "网站没有正常回应（${problem.status}）。"
            }
            is WebLoader.TooLarge -> "内容太大，没有读取。"
            is InterruptedIOException -> "网站没有及时回应。"
            is IOException -> "来源没有打开，请检查网络和地址。"
            else -> "来源的内容读不出来。"
        }
    }
}
