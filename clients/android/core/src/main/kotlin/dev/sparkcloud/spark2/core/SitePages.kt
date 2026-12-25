package dev.sparkcloud.spark2.core

import java.io.IOException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** The sites whose pages the ordinary reader cannot open: X, Xiaohongshu and the articles of WeChat. The rules are those of `SitePages.swift`. */
object SitePages {
    internal sealed interface Site {
        class X(val id: String) : Site

        /** Is opened in a browser. [script] says what stands on the page, and [page] makes an article of it. */
        abstract class Browser(val hosts: List<String>, val script: String) : Site {
            abstract fun page(found: List<String>, address: HttpUrl): PageReader.Page
        }
    }

    internal fun site(address: String): Site? {
        val url = address.toHttpUrlOrNull() ?: return null
        XPost.id(url)?.let { return Site.X(it) }
        if (isOf(url, RedNote.hosts)) return RedNote
        return WeChatPage.takeIf { url.host in WeChatPage.hosts && url.encodedPath.startsWith("/s") }
    }

    /** What a script looks for on a page that the person opened, or null for a site that needs no proof. */
    fun script(address: String): String? = (site(address) as? Site.Browser)?.script

    /**
     * Such a page is only read for the person who opens it: a subscription must not lead Spark through a whole list of them.
     * The same holds for papers, whose files are large.
     */
    internal fun isAskedFor(address: String): Boolean = site(address) != null || address.toHttpUrlOrNull()?.let { Paper.arxiv(it) != null || Paper.isPdf(it) } == true

    /** What the person should know before Spark reads this page. */
    fun notice(address: String?): String? = if (address != null && site(address) is Site.X) "X 的帖子不登录看不到，所以正文经 FxTwitter 读取，对方能看到这条帖子的编号。" else null

    /** Whether the page lies encrypted at one of these sites. */
    fun allows(address: String, hosts: List<String>): Boolean {
        val url = address.toHttpUrlOrNull() ?: return false
        return url.isHttps && url.port == 443 && url.username.isEmpty() && isOf(url, hosts)
    }

    private fun isOf(url: HttpUrl, hosts: List<String>) = hosts.any { url.host == it || url.host.endsWith(".$it") }

    /** The page as it stands in front of the person, who opened it for the article at [address]. [found] is what the script says. */
    internal fun read(found: List<String>, shown: String, address: String): PageReader.Page {
        val site = site(address) as? Site.Browser ?: throw PageReader.Refused("这个网页不能这样读取。")
        if (!allows(shown, site.hosts)) throw PageReader.Refused("现在打开的不是这篇文章的网页，没有读取。")
        if (isAnother(shown, address)) throw PageReader.Refused("现在打开的是另一篇，没有读取。请回到原来那一篇，或者把这一篇另外收录。")
        return site.page(found, shown.toHttpUrlOrNull()!!)
    }

    private val NOTE = Regex("[0-9a-f]{24}")

    /** Both addresses name an article in the same way, and not the same one. One that was short may become a long one. */
    internal fun isAnother(one: String, other: String): Boolean {
        fun name(address: String): Pair<String, String>? {
            val url = address.toHttpUrlOrNull() ?: return null
            val parts = url.pathSegments.filter { it.isNotEmpty() }
            return when (site(address)) {
                WeChatPage -> if (parts.size == 2) "short" to parts[1]
                              else url.queryParameter("mid")?.let { "long" to listOf(url.queryParameter("__biz").orEmpty(), it, url.queryParameter("idx") ?: "1").joinToString("\n") }
                RedNote -> parts.lastOrNull()?.takeIf(NOTE::matches)?.let { "note" to it }
                else -> null
            }
        }
        val (form, name) = name(one) ?: return false
        val (otherForm, otherName) = name(other) ?: return false
        return form == otherForm && name != otherName
    }

    /** Null for every other page. */
    internal suspend fun read(address: String, tools: SiteTools): PageReader.Page? = when (val site = site(address)) {
        null -> null
        is Site.X -> XPost.read(site.id, tools)
        is Site.Browser -> tools.look(address, site.hosts, site.script).let { site.page(it.values, it.address.toHttpUrlOrNull() ?: throw IOException("no address")) }
    }

    // What the sites have in common

    /** Words that are no Markdown. In them no picture may be named, because Spark would fetch it, and no comment may hide the rest. */
    internal fun words(text: String) = text.replace("![", "! [").replace("<!--", "< !--")

    /** In seconds or in thousandths of one, as a number or as words. Null for what cannot be the day of a post. */
    internal fun moment(value: String?): Long? {
        var seconds = value?.toDoubleOrNull() ?: return null
        if (seconds > 100_000_000_000) seconds /= 1000
        return if (seconds in 946_684_800.0..4_102_444_800.0) seconds.toLong() else null
    }

    internal fun picture(address: String?): String? {
        val url = WebAddress.encrypted(if (address?.startsWith("//") == true) "https:$address" else address ?: return null) ?: return null
        return if (url.length > FeedText.ADDRESS || url.any { it in "<>" || it.isWhitespace() }) null else "![](<$url>)"
    }

    private val END = Regex("[。！？!?；]")

    /** The first sentence, for a post without a title. */
    internal fun title(text: String): String {
        val line = lines(text).firstOrNull().orEmpty()
        val sentence = END.find(line)?.let { line.substring(0, it.range.last + 1) } ?: line
        val title = if (sentence.length >= 6) sentence else line
        return title.firstPoints(40).let { if (it.length < title.length) "$it…" else it }
    }

    internal fun lines(text: String) = text.split('\n', '\r', '\u2028', '\u2029').map { it.trim() }.filter { it.isNotEmpty() }
}

/** Looks into the JSON of a stranger. What has another form than expected is not there. */
private operator fun JsonElement?.get(name: String): JsonElement? = (this as? JsonObject)?.get(name)
private val JsonElement?.rows: List<JsonElement> get() = (this as? JsonArray).orEmpty()
private val JsonElement?.words: String get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
/** Also of a number. */
private val JsonElement?.value: String? get() = (this as? JsonPrimitive)?.content

/**
 * A post on X. Its page shows nothing without an account, so its words come from the public interface of FxTwitter, as in Spark 1.0.
 * FxTwitter learns the number of the post, and nothing about the person but the network address.
 */
internal object XPost {
    private val HOST = Regex("(?:www\\.|m\\.|mobile\\.)?(?:x|twitter)\\.com")
    private val PLACE = Regex("/status(?:es)?/([0-9]{1,25})(?:/|$)")

    fun id(url: HttpUrl): String? = if (HOST.matches(url.host)) PLACE.find(url.encodedPath)?.groupValues?.get(1) else null

    suspend fun read(id: String, tools: SiteTools): PageReader.Page {
        val data = try { tools.load("https://api.fxtwitter.com/i/status/$id") } catch (refused: WebLoader.Refused) {
            throw PageReader.Refused(if (refused.status in listOf(401, 404)) "没有取到这条帖子：可能已经删除，或者只给关注的人看。" else "FxTwitter 暂时没有给出这条帖子（${refused.status}），过一会儿再试。")
        }
        return page(String(data), id)
    }

    fun page(answer: String, id: String): PageReader.Page {
        val post = elementOrNull(answer)["tweet"] as? JsonObject ?: throw PageReader.Refused("FxTwitter 给出的内容读不出来。")
        val facts = ArticleFacts(ArticleFacts.name(post["author"]["name"].words), SitePages.moment(post["created_timestamp"].value))
        val article = post["article"]
        markdown(article).takeIf { it.isNotEmpty() }?.let { text ->
            return PageReader.Page(article["title"].words, listOfNotNull(SitePages.picture(article["cover_media"]["media_info"]["original_img_url"].words), text).joinToString("\n\n"), facts)
        }
        val text = post["text"].words
        val parts = SitePages.lines(SitePages.words(text)).toMutableList()
        val quoted = post["quote"]
        SitePages.lines(SitePages.words(quoted["text"].words)).takeIf { it.isNotEmpty() }?.let { lines ->
            val name = ArticleFacts.name(quoted["author"]["name"].words)?.let { listOf(SitePages.words(it) + "：") }.orEmpty()
            parts += (name + lines).joinToString("\n>\n") { "> $it" }
        }
        val media = post["media"]
        media["all"].rows.mapNotNullTo(parts) { SitePages.picture((if (it["type"].words == "photo") it["url"] else it["thumbnail_url"]).words) }
        // A film stays where it is.
        media["videos"].rows.firstOrNull()?.let { film ->
            val seconds = (film["duration"] as? JsonPrimitive)?.doubleOrNull?.coerceIn(0.0, 1_000_000.0)?.let { Math.round(it).toInt() } ?: 0
            parts += (if (film["type"].words == "gif") "动图" else "视频" + if (seconds > 0) "（${ArticleFacts.duration(seconds)}）" else "") + "：[在 X 上看](<https://x.com/i/status/$id>)"
        }
        if (parts.isEmpty()) throw PageReader.Refused("这条帖子没有内容。")
        return PageReader.Page(SitePages.title(text), parts.joinToString("\n\n"), facts)
    }

    /** The paragraphs of a long article on X. */
    private fun markdown(article: JsonElement?): String {
        val pictures = article["media_entities"].rows.associate { it["media_id"].words to it["media_info"]["original_img_url"].words }
        val places = article["content"]["entityMap"].rows.associate { it["key"].value to it["value"]["data"]["mediaItems"].rows.firstOrNull()["mediaId"].words }
        val parts = mutableListOf<String>()
        var number = 0
        for (block in article["content"]["blocks"].rows) {
            val type = block["type"].words
            number = if (type == "ordered-list-item") number + 1 else 0
            if (type == "atomic") {
                SitePages.picture(pictures[places[block["entityRanges"].rows.firstOrNull()["key"].value]])?.let { parts += it }
                continue
            }
            val text = SitePages.lines(SitePages.words(block["text"].words)).joinToString(" ")
            if (text.isNotEmpty()) parts += when (type) {
                "header-one", "header-two" -> "## "
                "header-three" -> "### "
                "blockquote" -> "> "
                "unordered-list-item" -> "- "
                "ordered-list-item" -> "$number. "
                else -> ""
            } + text
        }
        return parts.joinToString("\n\n")
    }
}

/**
 * A note on Xiaohongshu. The page shows only its frame, and the note lies in a script beside it. After Spark 1.0 (`XHS.swift`).
 * Without an account and without cookies. A page that asks for one is reported as closed.
 */
internal object RedNote : SitePages.Site.Browser(listOf("xhslink.com", "xiaohongshu.com", "rednote.com"), """
    const meta = name => [...document.querySelectorAll(`meta[property="${'$'}{name}"],meta[name="${'$'}{name}"]`)].map(e => e.content || '')
    const state = ([...document.scripts].find(s => s.textContent.includes('window.__INITIAL_STATE__')) || {}).textContent || ''
    return [state.slice(0,3000000), meta('og:title')[0] || '', meta('og:description')[0] || meta('description')[0] || '', meta('og:type')[0] || '', ...meta('og:image').slice(0,30)]
""") {
    private const val CLOSED = "这条小红书笔记打不开：可能已删除、链接过期，或者需要登录、验证。"
    private val NAME = Regex("/([0-9a-f]{24})(?:/|$)")
    private val PLACE = Regex("/(?:explore|discovery/item|item|notes?)/[0-9a-f]{24}(?:/|$)")
    private val FRAME = Regex("你的生活指南|生活兴趣社区|登录|验证|global lifestyle", RegexOption.IGNORE_CASE)
    private val SITE = Regex("\\s*[-|]\\s*(?:rednote|小红书)\\s*$", RegexOption.IGNORE_CASE)

    override fun page(found: List<String>, address: HttpUrl): PageReader.Page {
        val path = address.encodedPath.lowercase()
        if (path.startsWith("/404") || "login" in path || "captcha" in path || found.size < 4) throw PageReader.Refused(CLOSED)
        note(state(found[0]), NAME.find(path)?.groupValues?.get(1))?.let { note ->
            val isFilm = note["type"].words == "video"
            val pictures = note["imageList"].rows.mapNotNull(::best).ifEmpty { listOfNotNull(if (isFilm) best(note["cover"]) else null) }
            val user = note["user"]
            return page(note["title"].words, note["desc"].words, pictures, isFilm,
                        ArticleFacts(ArticleFacts.name(user["nickName"].words.ifEmpty { user["nickname"].words }), SitePages.moment(note["time"].value) ?: SitePages.moment(note["lastUpdateTime"].value)))
        }
        // The front page and the page of a person have a title as well.
        if (!PLACE.containsMatchIn(path) || found[1].isEmpty() || FRAME.containsMatchIn(found[1])) throw PageReader.Refused(CLOSED)
        return page(found[1].replace(SITE, ""), found[2], found.drop(4), found[3] == "video", ArticleFacts())
    }

    private fun page(title: String, words: String, pictures: List<String>, isFilm: Boolean, facts: ArticleFacts): PageReader.Page {
        val text = SitePages.words(plain(words))
        val parts = listOfNotNull(text.ifEmpty { null }, if (isFilm) "（视频笔记，视频没有存）" else null) + pictures.distinct().mapNotNull(SitePages::picture)
        if (parts.isEmpty()) throw PageReader.Refused(CLOSED)
        return PageReader.Page(title.trim().ifEmpty { SitePages.title(text.replace(TAG, "")) }.ifEmpty { "小红书笔记" }, parts.joinToString("\n\n"), facts)
    }

    private val TAG = Regex("#\\S+")
    private val TOPIC = Regex("#([^#\\[\\]\\n]+?)\\[话题]#")
    private val TOPIC_REST = Regex("#?\\[话题]#?")
    private val SPACES = Regex("[ \\t]{2,}")

    /** 「#话题[话题]#」 becomes 「#话题」, and every line a paragraph. */
    private fun plain(text: String) = SitePages.lines(text.replace(TOPIC, "#$1 ").replace(TOPIC_REST, "").replace(SPACES, " ")).joinToString("\n\n")

    private fun note(state: JsonElement?, name: String?): JsonObject? {
        // The page for phones, and then the one for computers.
        (state["noteData"]["data"]["noteData"] as? JsonObject)?.takeIf { it.isNotEmpty() }?.let { return it }
        val all = state["note"]["noteDetailMap"] as? JsonObject ?: return null
        // Others may lie beside the one that was asked for.
        return ((name?.let(all::get) ?: all.values.singleOrNull())["note"] as? JsonObject)?.takeIf { it.isNotEmpty() }
    }

    private fun best(picture: JsonElement?): String? {
        val sizes = picture["infoList"].rows
        val usual = sizes.firstOrNull { size -> size["imageScene"].words.let { "DFT" in it || it.contains("default", ignoreCase = true) } }
        return listOf(picture["url"], usual["url"], picture["urlDefault"], sizes.firstOrNull()["url"]).firstNotNullOfOrNull { address -> address.words.ifEmpty { null } }
    }

    private fun state(script: String): JsonElement? {
        val start = script.indexOf("window.__INITIAL_STATE__")
        val brace = if (start < 0) -1 else script.indexOf('{', start)
        val end = script.lastIndexOf('}')
        return if (brace < 0 || end < brace) null else elementOrNull(json(script.substring(brace, end + 1)))
    }

    /** The script says `undefined` where JSON says `null`. Inside of quotation marks it stays a word. */
    fun json(script: String): String {
        val word = "undefined"
        val out = StringBuilder(script.length)
        var place = 0
        var isText = false
        fun isName(char: Char?) = char != null && (char in 'a'..'z' || char in 'A'..'Z' || char in '0'..'9' || char == '_' || char == '$')
        while (place < script.length) {
            val char = script[place]
            if (isText && char == '\\' && place + 1 < script.length) {
                out.append(char).append(script[place + 1])
                place += 2
                continue
            }
            if (char == '"') isText = !isText
            if (!isText && char == 'u' && script.startsWith(word, place) && !isName(script.getOrNull(place - 1)) && !isName(script.getOrNull(place + word.length))) {
                out.append("null")
                place += word.length
                continue
            }
            out.append(char)
            place += 1
        }
        return out.toString()
    }
}

/** An article of an official account. A page that asks for a proof is reported and not answered. */
internal object WeChatPage : SitePages.Site.Browser(listOf("mp.weixin.qq.com"), """
    const text = e => ((e && e.textContent) || '').trim()
    const meta = name => (document.querySelector(`meta[property="${'$'}{name}"],meta[name="${'$'}{name}"]`) || {}).content || ''
    const scripts = [...document.scripts].map(s => s.textContent)
    const first = pattern => { for (const s of scripts) { const m = s.match(pattern); if (m) return m[1] } return '' }
    const found = document.querySelector('#js_content')
    const root = found && found.cloneNode(true)
    let html = ''
    if (root) {
      root.querySelectorAll('script,style,svg,iframe,mp-common-profile,[style*="display: none"],[style*="display:none"]').forEach(e => e.remove())
      for (const e of root.querySelectorAll('*')) {
        const source = e.tagName === 'IMG' ? e.dataset.src || e.getAttribute('src') || '' : ''
        const link = e.tagName === 'A' ? e.getAttribute('href') || '' : ''
        for (const name of e.getAttributeNames()) if (name !== 'alt') e.removeAttribute(name)
        if (/^(https?:)?\/\//.test(source)) e.setAttribute('src', source)
        if (/^https?:/.test(link)) e.setAttribute('href', link)
      }
      html = root.innerHTML
    }
    const pictures = [...new Set(scripts.flatMap(s => [...s.matchAll(/cdn_url["']?\s*[:=]\s*["'](https?:[^"']+)["']/g)].map(m => m[1])))].slice(0,30)
    return [html.length > 990000 ? 'long' : '', html.length > 990000 ? '' : html, meta('og:title') || document.title, text(document.querySelector('#js_name')) || first(/var nickname\s*=\s*htmlDecode\("([^"]+)"\)/),
      first(/var ct\s*=\s*"(\d{10,13})"/) || first(/"?create_time"?\s*[:=]\s*["']?(\d{10,13})/), meta('og:description'), text(document.body).slice(0,2000), ...pictures]
""") {
    private val PICTURE = Regex("!\\[[^\\[\\]]*]\\(<[^<>]*>\\)")
    private val MARK = Regex("\\\\x26lt;[\\s\\S]{0,500}?\\\\x26gt;")

    override fun page(found: List<String>, address: HttpUrl): PageReader.Page {
        if (found.size < 7) throw PageReader.Refused("微信没有给出这篇文章的正文。")
        if ("captcha" in address.encodedPath || found[1].isEmpty() && "环境异常" in found[6]) throw PageReader.Refused("微信要求先验证，没有给出正文。可以打开网页自己验证，再读取。")
        if (found[0].isNotEmpty()) throw PageReader.Refused("这篇文章太长，没有收下。")
        var text = FeedText.markdown(found[1], address)
        // A post of pictures holds its words and its pictures elsewhere on the page.
        if (text.replace(PICTURE, "").count { !it.isWhitespace() } < 50) {
            val words = SitePages.words(found[5].take(20_000).replace("\\x0a", "\n").replace(MARK, "").split('\n').filter { it.isNotEmpty() }.joinToString("\n\n"))
            val more = found.drop(7).mapNotNull { SitePages.picture(it.replace("\\x26amp;", "&").replace("&amp;", "&")) }
            if (more.isNotEmpty()) text = (listOf(words, text).filter { it.isNotEmpty() } + more.filter { it !in text }).joinToString("\n\n")
        }
        if (text.isEmpty()) throw PageReader.Refused(if ("删除" in found[6] || "违规" in found[6]) "这篇文章已经被删除，或者不能查看。" else "微信没有给出这篇文章的正文。")
        return PageReader.Page(found[2], text, ArticleFacts(ArticleFacts.name(found[3]), SitePages.moment(found[4])))
    }
}
