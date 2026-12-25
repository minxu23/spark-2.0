package dev.sparkcloud.spark2.core

import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** The sources that a Cloud offers to all its members. It holds what the feeds say about their entries and no texts. */
@Serializable
class PublicDirectory(val sources: List<Source>, /** What this person suggested. */ val suggestions: List<Suggestion> = emptyList()) {
    @Serializable
    data class Source(val id: String, val name: String, val kind: String, val url: String = "", val about: String = "", val active: Boolean = true, val followed: Boolean = false,
                      /** Unix seconds, or 0 before the first time. */ val checked: Long = 0, val error: String = "", /** Its site often refuses to give the texts. */ val limited: Boolean = false) {
        val kindTitle get() = kindTitle(kind)
    }
    @Serializable
    data class Suggestion(val id: String, val name: String, val kind: String, val url: String, val created: Long = 0, val state: String = "pending") {
        val stateTitle get() = when (state) { "accepted" -> "已采纳"; "declined" -> "未采纳"; else -> "等待管理员处理" }
    }
    @Serializable
    data class Item(val id: String, val source: String, val sourceName: String, val kind: String, val title: String, val url: String, val at: Long)
    @Serializable
    internal class Page(val items: List<Item>, val next: String? = null)

    companion object {
        val KINDS = listOf("info", "podcast")
        fun kindTitle(kind: String) = if (kind == "podcast") "播客" else "信息"
    }
}

/** Something that a member made public: a recommended article, or a highlight with a remark. */
@Serializable
data class Publication(val id: String, val kind: String, val title: String, val text: String, val nickname: String, val created: Long, /** Unix seconds, or 0. */ val withdrawn: Long = 0,
                       /** Smaller for older ones, and negative for those from Spark 1.0. */ val seq: Long, val legacyKind: String? = null, val url: String? = null, private val hidden: JsonPrimitive? = null, val pictures: Int = 0) {
    val isLegacy get() = seq < 0
    /** The administrator took it from the square. */
    val isHidden get() = hidden != null && hidden.content != "0" && hidden.content != "false"
    val kindTitle get() = (if (isLegacy) "1.0 " else "") + when (legacyKind) { "reflection" -> "读后感"; else -> if (kind == "clip") "推荐" else "批注" }

    @Serializable
    internal class Page(val items: List<Publication>, val next: Long? = null) {
        fun isValid(before: Long?, own: Boolean): Boolean {
            var limit = before ?: Long.MAX_VALUE
            for (item in items) {
                if (item.id.isEmpty() || item.seq == 0L || item.seq >= limit || !own && (item.isLegacy || item.withdrawn != 0L || item.isHidden)) return false
                limit = item.seq
            }
            return next == null || next == items.lastOrNull()?.seq
        }
    }
}

/** An own article as others would read it. */
@Serializable
internal class PublicCopy(val title: String, val text: String, val url: String = "", val rev: Int, /** Private notes and marks that were taken out. */ val notes: Int = 0, val images: Int = 0,
                          /** Something in the text looks like a place on a computer. */ val localPaths: Boolean = false, val pictures: List<Attachment> = emptyList(), val heic: Int = 0) {
    @Serializable
    class Attachment(val name: String, val type: String = "")
}

@Serializable
internal class PublicQuote(val title: String, val quote: String, val url: String = "", /** A public source lists the article. */ val listed: Boolean = false)

/** One paragraph of an own article, as the service counts them. */
internal data class PublicPlace(val item: ShelfItem.Key, val rev: Int, val paragraph: Int) {
    val field get() = JsonObject(mapOf("kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id), "rev" to JsonPrimitive(rev), "paragraph" to JsonPrimitive(paragraph)))
}

/** What the members made public about one article, by the paragraphs of the own copy. */
@Serializable
data class PublicMarks(/** A public source lists the article. */ val listed: Boolean, /** The highlights of this person count. */ val counting: Boolean, val counts: List<Count> = emptyList(), val notes: List<Note> = emptyList()) {
    @Serializable
    data class Count(val paragraph: Int, val count: Int)
    @Serializable
    data class Note(val id: String, val text: String, val nickname: String, val created: Long, /** Null when the text has it no more, or more than once. */ val paragraph: Int? = null, val mine: Boolean = false) {
        /** Without the paragraph, which stands above it already. */
        val remark: String get() = if (paragraph == null) text else text.lines().dropWhile { it.startsWith(">") }.joinToString("\n").trim().ifEmpty { "划线" }
    }
    /** What is public about one paragraph. */
    class Passage(val paragraph: Int, val words: String, val count: Int, val notes: List<Note>)

    internal fun passages(paragraphs: List<String>): List<Passage>? {
        val places = (counts.map { it.paragraph } + notes.mapNotNull { it.paragraph }).toSortedSet()
        if (places.any { it !in paragraphs.indices } || counts.any { it.count < 1 }) return null
        return places.map { place -> Passage(place, ArticleText.plain(paragraphs[place]), counts.firstOrNull { it.paragraph == place }?.count ?: 0, notes.filter { it.paragraph == place }) }
    }
}

/** Marks in public texts for the places of pictures. Number 1 stands for the first published one. */
object PublicPictures {
    private val MARK = Regex("［图片 ([0-9]{1,3})］")

    internal fun numbers(text: String): Set<Int> = MARK.findAll(text).map { it.groupValues[1].toInt() }.toSet()

    /** Counts the chosen pictures again and takes out the places of the others. */
    internal fun renumbered(text: String, /** From 0. */ chosen: List<Int>): String =
        MARK.replace(text) { found -> chosen.indexOf(found.groupValues[1].toInt() - 1).let { if (it < 0) "" else "［图片 ${it + 1}］" } }.replace(Regex("\n{3,}"), "\n\n").trim()

    sealed interface Part {
        class Words(val text: String) : Part
        /** From 0. */
        class Picture(val number: Int) : Part
    }

    /** The text with its [count] pictures where the author had them. Those without a place come last. */
    fun parts(text: String, count: Int): List<Part> {
        val parts = mutableListOf<Part>()
        val placed = mutableSetOf<Int>()
        fun words(piece: String) = piece.trim('\n').takeIf(SparkText::hasVisibleText)?.let { parts += Part.Words(it) }
        var start = 0
        for (found in MARK.findAll(text)) {
            val number = found.groupValues[1].toInt()
            if (number !in 1..count) continue
            words(text.substring(start, found.range.first))
            if (placed.add(number)) parts += Part.Picture(number - 1)
            start = found.range.last + 1
        }
        words(text.substring(start))
        return parts + (1..count).filter { it !in placed }.map { Part.Picture(it - 1) }
    }
}

/** A list that the service gives page by page. */
class PublicList<T> internal constructor(private val connection: Connection, private val id: (T) -> String, /** Gives a page and where the next one begins. */ private val fetch: suspend (after: String?) -> Pair<List<T>, String?>) {
    data class State<T>(val items: List<T> = emptyList(), val loading: Boolean = false, val loaded: Boolean = false, val problem: String? = null, internal val next: String? = null) {
        val hasMore get() = next != null
    }

    private val _state = MutableStateFlow(State<T>())
    val state: StateFlow<State<T>> = _state.asStateFlow()
    private var round = 0

    suspend fun reload() = load(null)
    suspend fun more() { val now = state.value; if (!now.loading) now.next?.let { load(it) } }

    private suspend fun load(after: String?) {
        if (connection.ended) return
        round += 1
        val mine = round
        _state.update { it.copy(loading = true, problem = null) }
        try {
            val (items, next) = fetch(after)
            if (mine != round || connection.ended) return
            _state.update { old -> State((if (after == null) items else old.items + items).distinctBy(id), loaded = true, next = next) }
        } catch (stopped: CancellationException) {
            if (mine == round) _state.update { it.copy(loading = false) }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (mine != round) return
            _state.update { it.copy(items = if (problem.hidesContent) emptyList() else it.items, loading = false, problem = Square.message(problem)) }
            connection.session.check(problem, connection)
        }
    }

    internal fun change(change: (T) -> T) = _state.update { it.copy(items = it.items.map(change)) }
}

/**
 * The public directory and the square of one Cloud, as one member sees them on the phone.
 *
 * The rules are in `contracts/api/公共订阅与广场.md`. What the person follows, collects and reads here stays with the person.
 * An article comes to the phone like any other one: Spark reads its page itself.
 */
class Square internal constructor(private val connection: Connection) {
    private val session get() = connection.session
    /** This Cloud counts highlights and shows public remarks beside articles. */
    val hasMarks get() = connection.info.publicMarks
    val directory = Remote(connection) { it.publicSources() }
    private val latest = mutableMapOf<String, PublicList<PublicDirectory.Item>>()
    /** What all members made public. */
    val posts = published(own = false)
    /** What this person made public. */
    val own = published(own = true)
    /** What the person is about to publish. It stays when the page closes. */
    val draft = PublicDraft(connection, this)

    /** The latest entries of one source, or of all that the person follows. */
    fun latest(source: String = ""): PublicList<PublicDirectory.Item> =
        latest.getOrPut(source) { PublicList(connection, { it.id }) { after -> connection.client.publicLatest(source, after).let { it.items to it.next } } }

    private fun published(own: Boolean) = PublicList(connection, Publication::id) { after -> connection.client.publications(own, after?.toLong()).let { it.items to it.next?.toString() } }

    /** Returns what went wrong. */
    private suspend fun attempt(message: (ReadingProblem) -> String = ::message, run: suspend () -> Unit): String? {
        if (connection.ended) return GONE
        return try { connection.whole { run() }; null } catch (problem: ReadingProblem) {
            session.check(problem, connection)
            message(problem)
        }
    }

    suspend fun follow(source: PublicDirectory.Source, on: Boolean): String? = attempt {
        connection.writer.follow(source.id, on)
        directory.load()
        latest().reload()
    }

    class Suggested(val words: String, val isDone: Boolean)

    suspend fun suggest(name: String, kind: String, address: String, note: String): Suggested {
        val title = name.trim()
        val link = address.trim()
        when {
            !isLine(title, 128, false) -> return Suggested("请填写名称，最多 128 字。", false)
            !isLink(link) -> return Suggested("订阅地址要以 https:// 开头，不能有空格和 # 号。", false)
            !isLine(note.trim(), 500, true) -> return Suggested("说明最多 500 字，不能换行。", false)
        }
        var listed = false
        val problem = attempt({ if (it.reason == "suggestion_limit") "你还有 20 条建议没有处理，请等管理员处理后再提交。" else if (it.reason == "source_unreadable") "这个网站的内容抓不到，不能加入目录。" else message(it) }) {
            listed = connection.writer.suggest(title, kind, link, note.trim())
            directory.load()
        }
        return Suggested(problem ?: if (listed) "目录里已有这个来源，可以直接关注。" else "已提交给管理员。", problem == null)
    }

    suspend fun withdraw(post: Publication): String? {
        val problem = attempt({ if (it.isPassing) "没有确认撤回结果，请刷新后核对。" else message(it) }) { connection.writer.withdraw(post.id) }
        if (problem == null) {
            own.change { if (it.id == post.id) it.copy(withdrawn = session.now()) else it }
            posts.reload()
        }
        return problem
    }

    private val pictures = object : LinkedHashMap<String, List<ByteArray>>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<String, List<ByteArray>>) = size > 4
    }

    /** Null when they could not be read. */
    suspend fun pictures(post: Publication): List<ByteArray>? {
        pictures[post.id]?.let { return it }
        val found = mutableListOf<ByteArray>()
        for (position in 0 until post.pictures.coerceAtMost(MOST)) {
            found += try { connection.client.publicPicture(post.id, position) } catch (problem: ReadingProblem) { session.check(problem, connection); return null }
        }
        if (connection.ended) return null
        return found.also { pictures[post.id] = it }
    }

    // One article

    /** The own copy that the service has of an article on the screen. Null when there is none, or it belongs to somebody else. */
    fun own(page: ReaderPage): ShelfItem.Key? {
        if (connection.ended) return null
        val host = page.connection
        if (host === connection) return page.item.key.there.takeIf { page.state.value.document?.owner == connection.info.member }
        if (!host.isLocal) return null
        val guests = host.guests?.takeIf { it.service === connection } ?: return null
        return guests.others(page.key).firstOrNull { key -> guests.row(key)?.away in listOf(ShelfItem.Away.OWN, ShelfItem.Away.VERSION) }?.there
    }

    /** What is public about one article, with the words of the own copy on the service. */
    class About(val marks: PublicMarks, val passages: List<PublicMarks.Passage>)

    /** The service names paragraphs by their number but not the version that they belong to. So the text is read before and after. */
    private suspend fun about(item: ShelfItem.Key, ask: suspend () -> PublicMarks): About {
        repeat(2) {
            val before = connection.client.reader(item)
            val marks = ask()
            val after = connection.client.reader(item)
            if (before.rev == after.rev && before.body == after.body) marks.passages(SparkText.paragraphs(after.body))?.let { return About(marks, it) }
        }
        throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
    }

    class Answer(val about: About?, val problem: String?)

    private suspend fun answer(run: suspend () -> About): Answer = try { Answer(run(), null) } catch (problem: ReadingProblem) {
        session.check(problem, connection)
        Answer(null, if (problem.reason == "not_public") "这篇文章已不在公共目录里，不能参与。" else message(problem))
    }

    suspend fun about(item: ShelfItem.Key): Answer = answer { about(item) { connection.client.publicMarks(item) } }

    suspend fun count(item: ShelfItem.Key, on: Boolean): Answer = answer {
        connection.whole { connection.writer.count(item, on) }
        about(item) { connection.client.publicMarks(item) }
    }

    internal companion object {
        const val GONE = "与 Cloud 的连接已经结束。"
        const val MOST = 32

        fun message(problem: ReadingProblem): String =
            if (problem.isRefusal(403)) "这个身份不能使用公共内容。" else if (problem.isRefusal(400)) "服务没有接受这些内容。" else MobileSession.message(problem)

        fun isLink(text: String) = text.length <= 2048 && text.startsWith("https://") && text.none { it.isWhitespace() || it in "#\\<>\"^`{|}" } && WebAddress.encrypted(text) != null
        fun isLine(text: String, limit: Int, optional: Boolean) = (optional || SparkText.hasVisibleText(text)) && text.codePointCount(0, text.length) <= limit && text.none { it.isISOControl() || it == '\u2028' || it == '\u2029' }
    }
}

/**
 * One thing that the person is about to make public. It is written, looked at as a whole and then confirmed.
 * What was sent once can only be sent again as it was, because the service may have stored it.
 */
class PublicDraft internal constructor(private val connection: Connection, private val square: Square) {
    class Picture(val name: String, /** The text shows it. */ val isPlaced: Boolean, val data: ByteArray? = null, /** Why it cannot be published. */ val problem: String? = null, val isOn: Boolean = false) {
        internal fun with(data: ByteArray? = this.data, problem: String? = this.problem, isOn: Boolean = this.isOn) = Picture(name, isPlaced, data, problem, isOn)
    }

    data class State(
        /** Null while there is no draft. */ val kind: Kind? = null, val title: String = "", val text: String = "", val url: String = "", val nickname: String = "",
        val pictures: List<Picture> = emptyList(), /** Notes and marks that were taken out. */ val removed: Int = 0, val hasPaths: Boolean = false, val heic: Int = 0,
        /** It also shows beside this paragraph of the article for others. */ val isAnchored: Boolean = false,
        val loading: Boolean = false, val sending: Boolean = false, /** The service may have it already. */ val isSent: Boolean = false, val previews: Boolean = false, val isPublished: Boolean = false, val problem: String? = null,
    ) {
        /** The pictures that go along, in the order of their numbers. */
        val chosen: List<Picture> get() = pictures.filter { it.isOn }
        /** The text as it will be published. */
        val published: String get() = PublicPictures.renumbered(text, pictures.indices.filter { pictures[it].isOn })
    }
    enum class Kind(internal val key: String) { CLIP("clip"), ANNOTATION("annotation") }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var source: Pair<String, Int>? = null
    private var place: PublicPlace? = null
    private var request = ""
    private var work: Job? = null
    private var limit = 9

    /** There is something that the person would lose. */
    val isOpen get() = state.value.kind != null && !state.value.isPublished

    private fun begin(new: State) {
        work?.cancel()
        source = null
        place = null
        request = UUID.randomUUID().toString()
        _state.value = new
    }

    fun close() = begin(State())

    /** The name that the person published under last. It is only offered, so a problem says nothing. */
    private suspend fun nickname(): String {
        if (!square.own.state.value.loaded) square.own.reload()
        return square.own.state.value.items.firstOrNull { !it.isLegacy }?.nickname.orEmpty()
    }

    /** Recommends an own article. */
    fun recommend(id: String) {
        begin(State(Kind.CLIP, loading = true))
        work = connection.session.scope.launch {
            val placed = connection.info.publicationLayout
            limit = if (placed) Square.MOST else 9
            try {
                val copy = connection.client.publicCopy(id, placed)
                val names = if (connection.info.publicationPictures) copy.pictures else emptyList()
                val shown = PublicPictures.numbers(copy.text)
                val name = nickname()
                source = id to copy.rev
                _state.update { State(Kind.CLIP, copy.title, copy.text, copy.url, name, names.mapIndexed { index, one -> Picture(one.name, !placed || index + 1 in shown) }, copy.notes, copy.localPaths, copy.heic) }
                load(id, copy.rev)
            } catch (problem: ReadingProblem) {
                connection.session.check(problem, connection)
                _state.update { it.copy(loading = false, problem = when (problem.reason) {
                    "private_notes_unresolved" -> "文章里有分不开的私人批注，没有生成公开的内容。"
                    "nothing_to_publish" -> "去掉图片和私人批注以后，没有可以公开的正文。"
                    "text_too_long" -> "正文太长，不能整篇公开。"
                    "not_found" -> "只能推荐自己的、不在废纸篓里的文章。"
                    else -> Square.message(problem)
                }) }
            }
        }
    }

    /** Each picture as others would get it. One without that cannot be chosen. */
    private suspend fun load(id: String, rev: Int) {
        for (index in state.value.pictures.indices) {
            val one = state.value.pictures[index]
            if (one.data != null) continue
            var data: ByteArray? = null
            var words: String? = null
            try { data = connection.client.draftPicture(id, rev, one.name) } catch (problem: ReadingProblem) {
                words = if (problem.isRefusal(404, 409, 415)) "这张图片不能公开。" else "没有读到，暂时不能选。"
            }
            _state.update { now ->
                // What belongs to the text is published unless the person takes it out.
                now.copy(pictures = now.pictures.mapIndexed { i, old -> if (i == index) old.with(data, words, data != null && old.isPlaced && now.chosen.size < limit) else old })
            }
        }
    }

    /** Publishes a highlight with its remark, or only the highlight. */
    internal fun annotate(place: PublicPlace, note: String) {
        begin(State(Kind.ANNOTATION, loading = true))
        work = connection.session.scope.launch {
            try {
                val quote = connection.client.publicQuote(place)
                val name = nickname()
                if (quote.listed) this@PublicDraft.place = place
                _state.update { State(Kind.ANNOTATION, quote.title, listOf(quote.quote.lines().joinToString("\n") { "> $it" }, note.trim()).filter { it.isNotEmpty() }.joinToString("\n\n"), quote.url, name, isAnchored = quote.listed) }
            } catch (problem: ReadingProblem) {
                connection.session.check(problem, connection)
                _state.update { it.copy(loading = false, problem = when (problem.reason) {
                    "private_notes_unresolved" -> "这一段里有分不开的私人批注，没有生成公开的内容。"
                    "revision_conflict" -> "文章刚刚改过，请重新打开后再试。"
                    else -> Square.message(problem)
                }) }
            }
        }
    }

    /** The paragraph is found again on the service by its words, because the copy there may be another version. */
    suspend fun annotate(item: ShelfItem.Key, /** The paragraph on the screen. */ words: String, note: String): String? {
        val there = try { connection.client.reader(item) } catch (problem: ReadingProblem) {
            connection.session.check(problem, connection)
            return Square.message(problem)
        }
        fun clean(text: String) = SparkText.nfc(ArticleText.plain(text)).split(Regex("\\s+")).joinToString(" ").trim()
        val wanted = clean(words)
        val places = SparkText.paragraphs(there.body).withIndex().filter { clean(it.value) == wanted }
        if (places.size != 1) return "Cloud 上的这一篇和手机上的不一样，找不到这一段。请等同步完成后再试。"
        annotate(PublicPlace(item, there.rev, places[0].index), note)
        return null
    }

    /** Asks again for the pictures that did not come. */
    fun retryPictures() {
        val (id, rev) = source ?: return
        if (work?.isActive == true || state.value.previews || state.value.isSent) return
        _state.update { now -> now.copy(pictures = now.pictures.map { if (it.data == null) Picture(it.name, it.isPlaced) else it }) }
        work = connection.session.scope.launch { load(id, rev) }
    }

    // Writing

    private fun edit(change: (State) -> State) = _state.update { if (it.previews || it.isSent || it.sending) it else change(it).copy(problem = null) }
    fun setTitle(text: String) = edit { it.copy(title = text) }
    fun setText(text: String) = edit { it.copy(text = text) }
    fun setUrl(text: String) = edit { it.copy(url = text) }
    fun setNickname(text: String) = edit { it.copy(nickname = text) }
    fun setPicture(index: Int, on: Boolean) = edit { now ->
        val one = now.pictures.getOrNull(index)
        if (one?.data == null || on && now.chosen.size >= limit) now else now.copy(pictures = now.pictures.mapIndexed { i, old -> if (i == index) old.with(isOn = on) else old })
    }

    /** Shows the whole as others will see it, or says what is missing. */
    fun preview() {
        val now = state.value
        if (now.kind == null || now.loading) return
        val most = if (now.kind == Kind.CLIP) 300_000 else 50_000
        val problem = when {
            now.pictures.any { it.data == null && it.problem == null } -> "图片还在读取，请稍等。"
            !Square.isLine(now.title, 256, false) -> "请填写标题，最多 256 字，不能换行。"
            !Square.isLine(now.nickname, 64, false) -> "请填写公开昵称，最多 64 字。"
            !SparkText.hasVisibleText(now.published) -> "正文是空的。"
            now.published.codePointCount(0, now.published.length) > most -> "正文太长，最多 ${most / 10_000} 万字。"
            now.url.isNotBlank() && !Square.isLink(now.url.trim()) -> "原文链接要以 https:// 开头，不能有空格和 # 号，也可以留空。"
            else -> null
        }
        _state.update { it.copy(previews = problem == null, problem = problem) }
    }

    fun edit() = _state.update { if (it.isSent || it.sending) it else it.copy(previews = false, problem = null) }

    private val fields: Map<String, JsonElement>
        get() {
            val now = state.value
            val pictures = now.chosen.map { JsonPrimitive(it.name) }
            return listOfNotNull(
                "request" to JsonPrimitive(request), "kind" to JsonPrimitive(now.kind!!.key), "title" to JsonPrimitive(now.title), "text" to JsonPrimitive(now.published), "nickname" to JsonPrimitive(now.nickname), "confirm" to JsonPrimitive(true),
                now.url.trim().takeIf { it.isNotEmpty() }?.let { "url" to JsonPrimitive(it) }, source?.let { (id, rev) -> "source" to JsonObject(mapOf("id" to JsonPrimitive(id), "rev" to JsonPrimitive(rev))) },
                if (source == null || pictures.isEmpty()) null else "pictures" to JsonArray(pictures), place?.let { "anchor" to it.field }).toMap()
        }

    /** Makes it public. Only what the person has just seen as a whole goes out. */
    suspend fun publish() {
        val now = state.value
        if (!now.previews || now.sending || now.isPublished) return
        if (connection.ended) return _state.update { it.copy(problem = Square.GONE) }
        val wasSent = now.isSent
        val mine = request
        _state.update { it.copy(sending = true, isSent = true, problem = null) }
        val problem = try { connection.whole { connection.writer.publish(fields) }; null } catch (problem: ReadingProblem) { problem }
        if (mine != request) return
        if (problem == null) {
            _state.update { it.copy(sending = false, isPublished = true) }
            square.own.reload()
            square.posts.reload()
            return
        }
        connection.session.check(problem, connection)
        if (mine != request) return
        /** Nothing was stored, so everything may be changed again. */
        fun reopen(words: String, change: (State) -> State = { it }) {
            request = UUID.randomUUID().toString()
            _state.update { change(it).copy(sending = false, isSent = false, previews = false, problem = words) }
        }
        val reason = problem.reason
        when {
            problem.kind == ReadingProblem.Kind.UNREACHABLE || problem.kind == ReadingProblem.Kind.CERTIFICATE -> _state.update { it.copy(sending = false, isSent = wasSent, problem = MobileSession.message(problem)) }
            // Without a reason from the service itself it may be there.
            problem.kind != ReadingProblem.Kind.REFUSED || reason == null || problem.isPassing -> _state.update { it.copy(sending = false, problem = "没有确认发布结果。可以再次确认，内容不会重复发布。") }
            reason == "revision_conflict" || reason == "not_found" -> {
                source = null
                place = null
                reopen("文章在预览后改过，或已经移走，没有发布。图片已经去掉，请核对正文后再发布，或关闭后重新开始。") { it.copy(pictures = emptyList(), isAnchored = false, text = PublicPictures.renumbered(it.text, emptyList())) }
            }
            reason == "private_notes_unresolved" -> { place = null; reopen("这一段里有分不开的私人批注，没有发布。请核对正文，再次发布时只显示在广场。") { it.copy(isAnchored = false) } }
            reason == "picture_not_found" || problem.isRefusal(415) -> reopen("有图片不能公开，没有发布。图片都已取消勾选，请重新选择。") { it.copy(pictures = it.pictures.map { one -> one.with(isOn = false) }) }
            reason == "nickname_taken" -> reopen("这个昵称或很像的昵称已经有人用了，没有发布。请换一个。")
            reason == "nickname_reserved" -> reopen("这个昵称像是管理员或官方，没有发布。请换一个。")
            reason == "nickname_limit" -> reopen("你用过的昵称已经达到上限，没有发布。请用以前的昵称。")
            reason == "nickname_invalid" -> reopen("昵称里没有能看见的文字，没有发布。")
            reason == "storage_limit" -> reopen("你的存储空间已满，没有发布。")
            reason == "request_conflict" -> _state.update { it.copy(sending = false, problem = "这一条已经发布过。请在「我发布的」里核对。") }
            problem.isRefusal(400, 413) -> reopen("服务没有接受这些内容，没有发布。请检查链接和文字。")
            else -> _state.update { it.copy(sending = false, isSent = wasSent, problem = Square.message(problem)) }
        }
    }
}
