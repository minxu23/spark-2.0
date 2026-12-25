package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.Transient
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull

/**
 * Tidies the library of this phone at a word of the person. A model turns the word into plans, this phone finds the articles,
 * and nothing changes before the person has seen them and says so. Everything that was done can be taken back.
 * It does what the agent of Spark 1.0 did. Use it from the main thread only.
 */
class Organizer internal constructor(private val library: LocalLibrary, private val episodes: Episodes, private val session: MobileSession) {
    /** One change of a text or a field, as the person sees it. */
    data class Sample(val before: String, val old: String, val new: String, val after: String)

    data class Row(val id: String, val title: String, val about: String, val samples: List<Sample> = emptyList())

    /** What a plan would do now. */
    data class Preview(val title: String, val words: String, val rows: List<Row> = emptyList(), /** Why it cannot be done. */ val blocked: String? = null, val canRun: Boolean = true, /** The text that a note gets, and the one it has. */ val note: String? = null, val earlier: String? = null)

    @ConsistentCopyVisibility
    data class Card internal constructor(
        val id: String, /** Null when Spark did not take the plan over. */ val preview: Preview?, val problem: String? = null,
        /** What was made of it, by its identifier. */ val operation: String? = null, val isRunning: Boolean = false, val isDismissed: Boolean = false,
        internal val plan: Plan? = null, internal val source: String = "",
        /** The articles that the person saw, and the state of their texts. */ internal val seen: Map<String, Int> = emptyMap(),
    )

    data class Message(val id: String, val isMine: Boolean, val text: String, val cards: List<Card> = emptyList())

    /** What was done, for taking it back. */
    @Serializable
    @ConsistentCopyVisibility
    data class Operation internal constructor(
        val id: String, /** Unix seconds. */ val at: Long, val title: String, /** Which articles, in words. */ val about: String, val result: String, val isUndone: Boolean = false, @Transient val isUndoing: Boolean = false,
        /** What did not work when it was taken back. */ val remark: String = "",
        internal val fold: FoldRule? = null, /** Where the rule that was taken away stood. */ internal val place: Int? = null,
        internal val tags: Map<String, Tags> = emptyMap(),
        internal val feeds: Map<String, String> = emptyMap(), internal val name: String = "",
        internal val article: String? = null, internal val note: String = "", internal val earlier: String = "", /** The account that the earlier thoughts came from. They must not reach another one. */ internal val origin: String? = null,
        /** Its earlier texts lie in a file of their own. */ internal val hasTexts: Boolean = false,
    )

    @Serializable
    internal class Tags(val added: List<String>, val gone: List<String>)

    /** What a change replaced in an article: the text below the summary, or one field. It is only taken back while what the change made of it still stands there. */
    @Serializable
    internal class Earlier(val id: String, /** Null for the text. */ val field: String?, val old: String, /** The fingerprint of what stands there since. */ val made: String, /** The exact time of [old], when that is a day. */ val at: Long? = null)

    /** Something that was asked for and is not possible. */
    @Serializable
    data class Refusal(val id: String, val at: Long, val asked: String, val reason: String, val count: Int = 1)

    data class State(
        val messages: List<Message> = emptyList(),
        val isAsking: Boolean = false, val status: String = "",
        val problem: String? = null,
        /** The newest first. */ val operations: List<Operation> = emptyList(),
        val refusals: List<Refusal> = emptyList(),
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val now get() = state.value
    /** What the person is writing. A word without an answer stays here. */
    var draft = ""
    private var work: Job? = null
    private val folder = File(library.root, "Organizer")
    private var isLoaded = false
    /** One change after the other, or the record of one would be lost under that of the next. */
    private val turn = Mutex()
    /** The model knows articles by short numbers, which last as long as the conversation. */
    private val numbers = mutableListOf<String>()

    private suspend fun <T> disk(run: () -> T): T = withContext(Dispatchers.IO + NonCancellable) { run() }

    // Files

    suspend fun load() {
        if (isLoaded) return
        val (operations, refusals) = try {
            disk { File(folder, "operations.json").contents().let { it?.let { data -> decodeOrNull<List<Operation>>(String(data)) }.orEmpty() } to File(folder, "refusals.json").contents()?.let { decodeOrNull<List<Refusal>>(String(it)) }.orEmpty() }
        } catch (_: IOException) { return }
        if (isLoaded) return
        isLoaded = true
        _state.update { it.copy(operations = operations, refusals = refusals) }
    }

    /** False when there is no room, and then nothing is done that could not be taken back. */
    private suspend fun keep(operations: List<Operation>): Boolean {
        if (!isLoaded) return false
        val kept = operations.take(MOST_OPERATIONS)
        try {
            disk {
                folder.makeFolder()
                File(folder, "operations.json").replace(json.encodeToString(kept).toByteArray())
                val names = kept.filter { it.hasTexts }.map { "${it.id}.texts" }
                folder.listFiles().orEmpty().filter { it.name.endsWith(".texts") && it.name !in names }.forEach { it.delete() }
            }
        } catch (_: IOException) { return false }
        // The person may have tapped another one meanwhile.
        _state.update { new -> new.copy(operations = kept.map { one -> one.copy(isUndoing = new.operations.any { it.id == one.id && it.isUndoing }) }) }
        return true
    }

    private suspend fun note(refusal: String, asked: String) {
        val old = now.refusals.firstOrNull { it.asked.filterNot(Char::isWhitespace).take(60) == asked.filterNot(Char::isWhitespace).take(60) }
        val new = Refusal(old?.id ?: UUID.randomUUID().toString(), session.now(), asked.firstPoints(300), refusal.firstPoints(300), (old?.count ?: 0) + 1)
        setRefusals((listOf(new) + now.refusals.filter { it.id != old?.id }).take(100))
    }

    suspend fun forgetRefusal(id: String) = setRefusals(now.refusals.filter { it.id != id })

    private suspend fun setRefusals(all: List<Refusal>) {
        if (!isLoaded) return
        _state.update { it.copy(refusals = all) }
        try { disk { folder.makeFolder(); File(folder, "refusals.json").replace(json.encodeToString(all).toByteArray()) } } catch (_: IOException) {}
    }

    // Asking

    /** Goes on when the person leaves the page. */
    fun ask(text: String) {
        val asked = text.trim()
        if (asked.isEmpty() || now.isAsking) return
        if (asked.codePointCount(0, asked.length) > Discussion.QUESTION_LIMIT) { _state.update { it.copy(problem = "一次不要超过 ${Discussion.QUESTION_LIMIT} 字。") }; return }
        val mine = Message(UUID.randomUUID().toString(), true, asked)
        _state.update { it.copy(messages = it.messages + mine, isAsking = true, problem = null, status = "正在想…") }
        episodes.asks(1)
        work = session.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            var failure: String? = null
            try {
                load()
                val answer = answer(asked)
                _state.update { it.copy(messages = it.messages + answer) }
                if (draft.trim() == asked) draft = ""
            } catch (error: Exception) {
                failure = when (error) {
                    is CancellationException -> null
                    is Plan.Wrong -> error.words
                    is ModelClient.Interrupted -> "网络断了，没有收到回答。连上后请再发一次。"
                    else -> Episodes.interruption(error) ?: Episodes.message(error)
                }
                // It was not answered, so it goes back into the field.
                _state.update { it.copy(messages = it.messages - mine) }
                if (draft.isBlank()) draft = asked
            } finally {
                episodes.asks(-1)
                _state.update { it.copy(isAsking = false, status = "", problem = failure) }
            }
        }
    }

    fun stop() { work?.cancel() }

    /** A new conversation. What was done stays among the operations. */
    fun clear() {
        if (now.isAsking) return
        numbers.clear()
        _state.update { it.copy(messages = emptyList(), problem = null) }
        session.work { library.forgetAnswers(DESK) }
    }

    private class Catalog(val subjects: List<Where.Subject>, val states: Map<String, LocalLibrary.State>, val feeds: Set<String>) {
        val byId = subjects.associateBy { it.id }
    }

    private suspend fun catalog(): Catalog {
        val states = episodes.states()
        val entries = library.all().filter { !it.archived }
        val feeds = session.subscriptions?.let { if (it.open()) it.state.value.feeds.mapTo(HashSet()) { feed -> feed.title } else null }.orEmpty()
        return withContext(session.background) { Catalog(entries.map { subject(it, states[it.id]) }.sortedWith(compareByDescending<Where.Subject> { it.day }.thenBy { it.id }), states, feeds) }
    }

    private fun number(id: String): Int = (numbers.indexOf(id).takeIf { it >= 0 } ?: numbers.size.also { numbers += id }) + 1

    private fun article(number: JsonElement): String =
        (number as? JsonPrimitive)?.let { it.intOrNull ?: it.contentOrNull?.trim()?.removePrefix("#")?.toIntOrNull() }?.let { numbers.getOrNull(it - 1) } ?: throw Plan.Wrong("指令里的文章编号不对，没有采用。")

    private suspend fun answer(asked: String): Message {
        val (_, ask) = episodes.client(DESK)
        val catalog = catalog()
        val rules = session.openLibrary()?.folded?.rules?.value.orEmpty()
        var prompt = withContext(session.background) { prompt(catalog, rules) }
        var room = MOST_DATA
        var reads = 0
        var reply: Plan.Companion.Reply? = null
        for (round in 0..ROUNDS) {
            val answer = ask.ask(prompt, 4000, 180)
            // An answer that cannot be read must not come back when the person asks again.
            library.forgetAnswers(DESK)
            reply = Plan.read(answer)
            if (reply.tools.isEmpty()) break
            if (round == ROUNDS) throw Plan.Wrong("查了 $ROUNDS 轮还没有结果。请说得具体一些。")
            _state.update { it.copy(status = "正在查资料库…") }
            val found = reply.tools.take(MOST_CALLS).mapIndexed { place, call ->
                val name = (call as? JsonObject)?.get("name")?.let { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
                val isRead = name == "read_article"
                if (isRead) reads += 1
                val whole = if (isRead && reads > MOST_READS) "一句话最多读 $MOST_READS 次。" else try { look(name, call.jsonArgs(), catalog) } catch (wrong: Plan.Wrong) { "没有成功：" + wrong.words }
                val text = whole.firstPoints(room)
                room -= text.length
                "[${place + 1}] ${name.firstPoints(40)}\n$text" + if (text.length < whole.length) "\n（太多，后面没有给）" else ""
            }.joinToString("\n\n")
            prompt += "\n\n===== 查到的数据 =====\n$found\n\n" + if (round == ROUNDS - 1) "请回最终的 JSON，带 reply 和 plans，不能再查了。" else "请回最终的 JSON，或者再查一轮。"
            _state.update { it.copy(status = "正在想…") }
        }
        val plans = reply!!.plans.map { raw ->
            val id = UUID.randomUUID().toString()
            try {
                val plan = Plan.of(raw, ::article)
                val (preview, seen) = preview(plan, catalog)
                Card(id, preview, plan = plan, source = raw.toString().firstPoints(600), seen = seen)
            } catch (wrong: Plan.Wrong) { Card(id, null, wrong.words) }
        }
        val more = if (reply.dropped > 0) listOf(Card(UUID.randomUUID().toString(), null, "还有 ${reply.dropped} 条超过了一次 ${Plan.MOST} 条，没有采用。")) else emptyList()
        if (plans.isEmpty() && reply.words.startsWith(CANNOT)) note(reply.words.removePrefix(CANNOT).trimStart('。', '，', ' ').ifEmpty { reply.words }, asked)
        return Message(UUID.randomUUID().toString(), false, reply.words, plans + more)
    }

    private fun JsonElement.jsonArgs(): JsonObject = when (val args = (this as? JsonObject)?.get("args")) { null, JsonNull -> JsonObject(emptyMap()); is JsonObject -> args; else -> throw Plan.Wrong("args 要是一个对象。") }

    private fun prompt(catalog: Catalog, rules: List<FoldRule>): String {
        fun counted(all: List<String>, most: Int = 120, more: (String) -> String = { "" }) = all.filter { it.isNotEmpty() }.groupingBy { it }.eachCount().entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
            .take(most).joinToString("、") { "${it.key.replace('\n', ' ').firstPoints(60)}（${more(it.key)}${it.value}）" }.ifEmpty { "（没有）" }
        val tags = Topics.ranked(catalog.subjects.map { it.tags })
        val alike = Topics.alike(tags.take(400), emptySet()).take(20).joinToString("、") { "${it.one.name} / ${it.other.name}" }.ifEmpty { "（没有）" }
        val done = now.operations.associateBy { it.id }
        val plans = now.messages.flatMap { it.cards }.filter { it.plan != null }.takeLast(16).joinToString("\n") { card ->
            (if (card.operation != null) if (done[card.operation]?.isUndone == true) "[已撤销] " else "[已执行] " else if (card.isDismissed) "[我不要这条] " else "[还没执行] ") + card.source
        }.ifEmpty { "（没有）" }
        // A small model that reads its own refusal refuses again.
        val talk = now.messages.filter { it.isMine || !it.text.startsWith(CANNOT) }.takeLast(20).map { (if (it.isMine) "我：" else "你：") + it.text.firstPoints(2000) }.toMutableList()
        while (talk.size > 1 && talk.sumOf { it.length } > 8000) talk.removeAt(0)
        return Prompts.fill(Prompts.organize, "most" to Plan.MOST, "edits" to Plan.MOST_EDITS, "hits" to Plan.MOST_HITS, "rounds" to ROUNDS, "listed" to MOST_LISTED, "reads" to MOST_READS, "today" to day(session.now()),
                            "tags" to tags.take(300).joinToString("、") { "${it.name}（${it.count}）" }.ifEmpty { "（没有）" }, "alike" to alike,
                            "sources" to counted(catalog.subjects.map { it.source }) { if (it in catalog.feeds) "订阅，" else "" }, "domains" to counted(catalog.subjects.map { it.host }, 60),
                            "rules" to rules.joinToString("\n") { "${it.id}「${it.name}」：${it.where.words(catalog.subjects.count(it.where::matches))}" }.ifEmpty { "（没有）" }, "plans" to plans, "history" to talk.joinToString("\n"))
    }

    /** What the model may see before it answers. Nothing here changes anything. */
    private suspend fun look(name: String, args: JsonObject, catalog: Catalog): String {
        fun meant() = Plan.where(args["where"], true, ::article).let { where -> catalog.subjects.filter(where::matches) }
        fun one() = article(args["article"] ?: throw Plan.Wrong("没有写是哪一篇。")).let { catalog.byId[it] ?: throw Plan.Wrong("这一篇已经不在了。") }
        return when (name) {
            "count" -> "${meant().size} 篇"
            "list_articles" -> meant().let { all ->
                (listOf("共 ${all.size} 篇" + if (all.size > MOST_LISTED) "，只列最近的 $MOST_LISTED 篇" else "") + all.take(MOST_LISTED).map { "${number(it.id)} | ${it.title.replace('\n', ' ').firstPoints(80)} | ${it.source.ifEmpty { it.category }.firstPoints(30)} | ${it.day}" }).joinToString("\n")
            }
            "read_article" -> {
                val subject = one()
                val text = library.rest(subject.id)?.text ?: throw Plan.Wrong("这一篇还没有正文。")
                withContext(session.background) { part(text, with(Plan) { args.word("heading") }.orEmpty()) }
            }
            "read_note" -> one().let { catalog.states[it.id]?.lines.orEmpty().ifEmpty { "没有读后感和划线。" }.firstPoints(3000) }
            else -> throw Plan.Wrong("没有这个工具。")
        }
    }

    private fun part(text: String, heading: String): String {
        val lines = text.lines()
        val heads = lines.indices.filter { HEADING.containsMatchIn(lines[it]) }
        val wanted = heading.trim().trimStart('#').trim()
        if (wanted.isEmpty()) return text.replace(LibraryText.PICTURE, "").trim().firstPoints(1500) + "\n\n小标题：" + heads.take(40).joinToString("；") { lines[it].trimStart('#').trim().firstPoints(80) }.ifEmpty { "没有" }
        val start = heads.firstOrNull { lines[it].trimStart('#').trim() == wanted } ?: throw Plan.Wrong("没有叫这个名字的小标题。")
        val end = heads.firstOrNull { it > start } ?: lines.size
        return lines.subList(start + 1, end).joinToString("\n").trim().firstPoints(1500).ifEmpty { "这一节是空的。" }
    }

    // Previews

    private fun row(one: Where.Subject, samples: List<Sample> = emptyList()) = Row(one.id, one.title, listOf(one.source.ifEmpty { one.category }, one.day).filter { it.isNotEmpty() }.joinToString("，"), samples)

    private suspend fun preview(plan: Plan, catalog: Catalog): Pair<Preview, Map<String, Int>> = withContext(session.background) {
        val rules = session.openLibrary()?.folded?.rules?.value.orEmpty()
        fun hits(where: Where) = catalog.subjects.filter(where::matches)
        fun seen(all: List<Where.Subject>) = all.associate { it.id to 0 }
        when (plan) {
            is Plan.Query -> hits(plan.where).let { all -> Preview("查找结果", plan.where.words(all.size), all.map(::row), canRun = false) to emptyMap() }
            is Plan.Fold -> hits(plan.where).let { all ->
                val same = rules.firstOrNull { it.where == plan.where }
                Preview("折叠成一组「${plan.name}」", plan.where.words(all.size) + "。以后新来的也归进这一组。只改列表，不改文章。", all.map(::row), same?.let { "已经有条件相同的一组「${it.name}」。" }) to emptyMap()
            }
            is Plan.Unfold -> {
                val rule = rules.firstOrNull { it.id == plan.rule } ?: throw Plan.Wrong("没有这条折叠规则，可能已经删掉了。")
                hits(rule.where).let { Preview("不再折叠「${rule.name}」", rule.where.words(it.size) + "会一篇一篇显示。", it.map(::row)) to emptyMap() }
            }
            is Plan.Tag -> {
                val all = hits(plan.where)
                val rest = all.filter { (plan.name in it.tags) != plan.isAdded }
                val full = if (plan.isAdded) rest.filter { it.tags.size >= ArticleTags.MOST } else emptyList()
                val wanted = rest - full.toSet()
                Preview((if (plan.isAdded) "加标签「" else "去掉标签「") + plan.name + "」", plan.where.words(all.size) + "。" + (if (rest.size < all.size) "${all.size - rest.size} 篇已经是这样。" else "") + if (full.isEmpty()) "" else "${full.size} 篇的标签已满。",
                        wanted.map(::row), if (wanted.isEmpty()) "没有要改的文章。" else null) to seen(wanted)
            }
            is Plan.Merge -> {
                val known = plan.gone.filter { name -> catalog.subjects.any { name in it.tags } }
                val all = catalog.subjects.filter { one -> known.any { it in one.tags } }
                Preview("合并标签", (known.ifEmpty { plan.gone }).joinToString("、") { "「$it」" } + "换成「${plan.into}」，共 ${all.size} 篇。", all.map(::row), if (all.isEmpty()) "没有文章带这些标签。" else null) to seen(all)
            }
            is Plan.Rename -> {
                val all = catalog.subjects.filter { it.source == plan.source }
                Preview("来源改名", "「${plan.source}」改成「${plan.name}」，共 ${all.size} 篇。", emptyList(),
                        if (plan.source !in catalog.feeds) "只能改订阅来源的名字，没有找到「${plan.source}」这个订阅。" else if (plan.name == plan.source) "名字没有变化。" else if (plan.name in catalog.feeds) "已经有叫「${plan.name}」的订阅。" else null) to emptyMap()
            }
            is Plan.Edit -> {
                val entries = library.all().associateBy { it.id }
                val all = hits(plan.where).mapNotNull { one -> entries[one.id]?.let { one to it } }
                val fixed = if (plan.field == Plan.Field.SOURCE) all.filter { it.second.feed != null } else emptyList()
                val wanted = (all - fixed.toSet()).filter { field(it.second, plan.field) != plan.value }
                Preview("改${plan.field.title}", plan.where.words(all.size) + "，${plan.field.title}改成「${plan.value}」。" + if (fixed.isEmpty()) "" else "${fixed.size} 篇来自订阅，不改来源。",
                        wanted.take(Plan.MOST_EDITS + 1).map { (one, entry) -> row(one, listOf(Sample("", field(entry, plan.field).ifEmpty { "（空）" }, plan.value, ""))) },
                        if (wanted.isEmpty()) "没有要改的文章。" else if (plan.field == Plan.Field.TITLE && wanted.size > 1) "标题一次只能改一篇，这里有 ${wanted.size} 篇。" else tooMany(wanted.size)) to wanted.associate { it.first.id to it.second.rev }
            }
            is Plan.Replace -> {
                val all = hits(plan.where).filter { it.category !in SPOKEN }
                val rows = mutableListOf<Row>()
                val revs = mutableMapOf<String, Int>()
                var count = 0
                for (one in all) {
                    val rest = library.rest(one.id) ?: continue
                    val places = PlainWords.find(rest.text, plan.old, plan.isExact, Plan.MOST_HITS + 1)
                    if (places.isEmpty()) continue
                    count += places.size
                    revs[one.id] = rest.rev
                    rows += row(one, places.take(3).map { place -> PlainWords.around(rest.text, place).let { (before, old, after) -> Sample(before, old, plan.new, after) } }).let { it.copy(about = it.about + "，${places.size} 处") }
                    if (count > Plan.MOST_HITS || rows.size > Plan.MOST_EDITS) break
                }
                Preview("替换文字", "「${plan.old}」" + (if (plan.new.isEmpty()) "删去" else "换成「${plan.new}」") + "，${rows.size} 篇里有 $count 处。链接、图片、代码和小结不改。", rows,
                        if (rows.isEmpty()) "没有找到这段文字。" else if (count > Plan.MOST_HITS) "超过了一次 ${Plan.MOST_HITS} 处，请缩小范围。" else tooMany(rows.size)) to revs
            }
            is Plan.Note -> {
                val one = catalog.byId[plan.article] ?: throw Plan.Wrong("这一篇已经不在了。")
                val earlier = catalog.states[one.id]?.reflection.orEmpty()
                Preview(if (plan.text.isEmpty()) "清除读后感" else "写读后感", if (earlier.isEmpty() || plan.text.isEmpty()) "写在这一篇后面：" else "会换掉原来的读后感。", listOf(row(one)), if (earlier == plan.text) "没有变化。" else null, note = plan.text, earlier = earlier) to emptyMap()
            }
        }
    }

    private fun tooMany(count: Int) = if (count > Plan.MOST_EDITS) "超过了一次 ${Plan.MOST_EDITS} 篇，请缩小范围。" else null

    private fun field(entry: LocalLibrary.Entry, field: Plan.Field): String = when (field) {
        Plan.Field.TITLE -> entry.title
        Plan.Field.AUTHOR -> entry.author.orEmpty()
        Plan.Field.SOURCE -> entry.source
        Plan.Field.PUBLISHED -> entry.published?.let { day(it).toString() }.orEmpty()
    }

    // Doing it

    private fun change(card: String, edit: (Card) -> Card) = _state.update { now -> now.copy(messages = now.messages.map { message -> if (message.cards.none { it.id == card }) message else message.copy(cards = message.cards.map { if (it.id == card) edit(it) else it }) }) }

    private fun card(id: String) = now.messages.flatMap { it.cards }.firstOrNull { it.id == id }

    fun dismiss(id: String, on: Boolean = true) = change(id) { if (it.isRunning || it.operation != null) it else it.copy(isDismissed = on) }

    /** Does what the card says, with the articles that the person saw on it. */
    fun run(id: String) {
        val card = card(id) ?: return
        val plan = card.plan ?: return
        if (card.isRunning || card.operation != null || card.preview?.canRun != true || card.preview.blocked != null) return
        change(id) { it.copy(isRunning = true, problem = null) }
        session.work {
            var made: String? = null
            val problem = try { made = turn.withLock {
                val base = Operation(UUID.randomUUID().toString(), session.now(), card.preview.title, card.preview.words.firstPoints(200), "")
                try { perform(plan, card, base) } catch (wrong: Plan.Wrong) {
                    // It may have been written down before it failed.
                    if (now.operations.any { it.id == base.id }) keep(now.operations.filter { it.id != base.id })
                    throw wrong
                }
                base.id
            }; null } catch (wrong: Plan.Wrong) { wrong.words } catch (closed: LocalLibrary.Problem) { closed.words }
            change(id) { it.copy(isRunning = false, operation = made, problem = problem) }
        }
    }

    private suspend fun perform(plan: Plan, card: Card, base: Operation) {
        load()
        val connection = session.openLibrary() ?: throw Plan.Wrong("本机资料库没有打开。")
        suspend fun begin(operation: Operation) { if (!keep(listOf(operation) + now.operations)) throw Plan.Wrong("没有存下撤销记录，所以没有改动。请检查剩余空间。") }
        suspend fun end(result: String) { keep(now.operations.map { if (it.id == base.id) it.copy(result = result) else it }) }
        when (plan) {
            is Plan.Query -> throw Plan.Wrong("这一条只是查找。")
            is Plan.Fold -> {
                val folds = connection.folded ?: throw Plan.Wrong("本机资料库没有打开。")
                folds.rules.value.firstOrNull { it.where == plan.where }?.let { throw Plan.Wrong("已经有条件相同的一组「${it.name}」。") }
                if (folds.rules.value.size >= FoldedSources.MOST_RULES) throw Plan.Wrong("最多 ${FoldedSources.MOST_RULES} 条折叠规则。")
                val rule = FoldRule(UUID.randomUUID().toString().take(8), plan.name, plan.where)
                begin(base.copy(fold = rule, result = "已折叠成一组"))
                if (!folds.add(rule)) throw Plan.Wrong("没有存下，请检查剩余空间。")
                connection.facets.load()
            }
            is Plan.Unfold -> {
                val folds = connection.folded ?: throw Plan.Wrong("本机资料库没有打开。")
                val place = folds.rules.value.indexOfFirst { it.id == plan.rule }
                if (place < 0) throw Plan.Wrong("这条折叠规则已经删掉了。")
                begin(base.copy(fold = folds.rules.value[place], place = place, result = "已不再折叠"))
                if (!folds.remove(plan.rule)) throw Plan.Wrong("没有存下，请检查剩余空间。")
            }
            is Plan.Tag -> tag(connection, card.seen.keys, base, ::begin) { tags -> if (plan.isAdded) tags + plan.name else tags - plan.name }
            is Plan.Merge -> tag(connection, card.seen.keys, base, ::begin) { tags -> tags.map { if (it in plan.gone) plan.into else it }.distinct() }
            is Plan.Rename -> {
                val feeds = session.subscriptions?.let { if (it.open()) it.state.value.feeds else null }.orEmpty().filter { it.title == plan.source }
                if (feeds.isEmpty()) throw Plan.Wrong("没有找到「${plan.source}」这个订阅。")
                begin(base.copy(feeds = feeds.associate { it.id to it.title }, name = plan.name, result = "已改名"))
                if (rename(feeds.associate { it.id to plan.name }) == 0) throw Plan.Wrong("没有改成，请再试一次。")
            }
            is Plan.Edit -> {
                val entries = library.all().associateBy { it.id }
                val wanted = card.seen.filter { (id, rev) -> entries[id]?.let { it.rev == rev && !it.archived } == true }.keys.mapNotNull(entries::get)
                edit(wanted.map { Change(it, plan.field, field(it, plan.field), plan.value) }, card.seen.size, base, ::begin, ::end)
            }
            is Plan.Replace -> {
                val entries = library.all().associateBy { it.id }
                val wanted = card.seen.mapNotNull { (id, rev) ->
                    val entry = entries[id]?.takeIf { it.rev == rev && !it.archived } ?: return@mapNotNull null
                    val rest = library.rest(id)?.takeIf { it.rev == rev } ?: return@mapNotNull null
                    Change(entry, null, rest.text, withContext(session.background) { PlainWords.replace(rest.text, PlainWords.find(rest.text, plan.old, plan.isExact, Plan.MOST_HITS), plan.new) })
                }
                edit(wanted, card.seen.size, base, ::begin, ::end)
            }
            is Plan.Note -> {
                val key = ShelfItem.Key(ResourceKind.DOC, plan.article)
                if (library.item(plan.article) == null) throw Plan.Wrong("这一篇已经不在了。")
                val (earlier, origin) = connection.store.record(key).let { it.reflection to it.reflectionOrigin }
                // Something may have been written since the card was shown.
                if (earlier != card.preview!!.earlier) throw Plan.Wrong("这篇的读后感刚刚改过，没有动它。请再说一次。")
                begin(base.copy(article = plan.article, note = plan.text, earlier = earlier, origin = origin, result = if (plan.text.isEmpty()) "已清除" else "已写下"))
                connection.reflect(key, plan.text, origin)
            }
        }
    }

    private suspend fun tag(connection: Connection, articles: Collection<String>, base: Operation, begin: suspend (Operation) -> Unit, change: (List<String>) -> List<String>) {
        val there = library.all().filter { !it.archived }.mapTo(HashSet()) { it.id }
        fun key(id: String) = ShelfItem.Key(ResourceKind.DOC, id)
        val changes = articles.filter { it in there }.mapNotNull { id ->
            val old = connection.store.record(key(id)).tags
            val new = ArticleTags.cleaned(change(old))
            if (new == old) null else id to Tags(new - old.toSet(), old - new.toSet())
        }.toMap()
        if (changes.isEmpty()) throw Plan.Wrong("没有要改的文章。")
        begin(base.copy(tags = changes, result = "改了 ${changes.size} 篇"))
        connection.retag(changes.keys.map(::key), change)
    }

    /** How many have the new name now. */
    private suspend fun rename(names: Map<String, String>): Int {
        val subscriptions = session.subscriptions ?: return 0
        for ((id, name) in names) subscriptions.state.value.feeds.firstOrNull { it.id == id }?.let { subscriptions.change(id, name, it.kind, it.group, it.skipsShorts) }
        return subscriptions.state.value.feeds.count { it.title == names[it.id] }
    }

    private class Change(val entry: LocalLibrary.Entry, /** Null for the text below the summary. */ val field: Plan.Field?, val old: String, val new: String)

    private suspend fun edit(wanted: List<Change>, seen: Int, base: Operation, begin: suspend (Operation) -> Unit, end: suspend (String) -> Unit) {
        if (wanted.isEmpty()) throw Plan.Wrong("这些文章刚刚改过，没有动它们。请再说一次。")
        val earlier = wanted.map { Earlier(it.entry.id, it.field?.key, it.old, mark(it.new), it.entry.published.takeIf { _ -> it.field == Plan.Field.PUBLISHED }) }
        try { disk { folder.makeFolder(); File(folder, "${base.id}.texts").replace(json.encodeToString(earlier).toByteArray()) } } catch (_: IOException) { throw Plan.Wrong("没有存下撤销记录，所以没有改动。请检查剩余空间。") }
        begin(base.copy(hasTexts = true, result = "改到一半时中断"))
        var count = 0
        var problem: String? = null
        for (change in wanted) try { if (put(change.entry.id, change.entry.rev, change.field, change.new)) count += 1 } catch (closed: LocalLibrary.Problem) { problem = closed.words; break }
        end("改了 $count 篇" + if (problem != null) "，其余没有改：$problem" else if (count < seen) "，${seen - count} 篇刚刚改过，没有动" else "")
    }

    /** False for an article that is another one than [rev] by now. */
    private suspend fun put(id: String, rev: Int, field: Plan.Field?, value: String, at: Long? = null): Boolean {
        val new = library.amend(id, rev, value.takeIf { field == null }) { entry -> when (field) {
            null -> entry
            Plan.Field.TITLE -> entry.copy(title = value)
            Plan.Field.AUTHOR -> entry.copy(author = value.ifEmpty { null })
            Plan.Field.SOURCE -> entry.copy(source = value)
            Plan.Field.PUBLISHED -> entry.copy(published = at ?: value.takeIf { it.isNotEmpty() }?.let(::moment))
        } } ?: return false
        // The person agreed to this change too, so another card about the same article still holds.
        _state.update { now -> now.copy(messages = now.messages.map { message -> message.copy(cards = message.cards.map { if (it.seen[id] == rev) it.copy(seen = it.seen + (id to new)) else it }) }) }
        session.openLibrary()?.changed(id)
        return true
    }

    private fun mark(text: String) = fingerprint(text.toByteArray())

    // Taking it back

    fun undo(id: String) {
        val operation = now.operations.firstOrNull { it.id == id } ?: return
        if (operation.isUndone || operation.isUndoing) return
        fun set(edit: (Operation) -> Operation) = _state.update { all -> all.copy(operations = all.operations.map { if (it.id == id) edit(it) else it }) }
        set { it.copy(isUndoing = true, remark = "") }
        session.work {
            turn.withLock {
                val problem = try {
                    val remark = revert(operation)
                    set { it.copy(isUndone = true, remark = remark) }
                    keep(now.operations)
                    null
                } catch (wrong: Plan.Wrong) { wrong.words } catch (closed: LocalLibrary.Problem) { closed.words }
                set { it.copy(isUndoing = false, remark = problem ?: it.remark) }
            }
        }
    }

    /** Only what the operation did goes back. What the person changed since stays. Returns what is worth knowing. */
    private suspend fun revert(operation: Operation): String {
        val connection = session.openLibrary() ?: throw Plan.Wrong("本机资料库没有打开。")
        operation.fold?.let { rule ->
            val folds = connection.folded ?: throw Plan.Wrong("本机资料库没有打开。")
            if (!(if (operation.place == null) folds.remove(rule.id) else folds.add(rule, operation.place))) throw Plan.Wrong("没有存下，请检查剩余空间。")
            connection.facets.load()
        }
        // What was deleted for good must not leave its tags behind again.
        for ((article, tags) in operation.tags) if (library.entry(article) != null) connection.retag(listOf(ShelfItem.Key(ResourceKind.DOC, article))) { now -> now - tags.added.toSet() + tags.gone.filter { it !in now } }
        if (operation.feeds.isNotEmpty()) {
            val feeds = session.subscriptions?.let { if (it.open()) it.state.value.feeds else null } ?: throw Plan.Wrong("订阅暂时读不出来，请稍后再试。")
            val same = operation.feeds.filter { (id) -> feeds.any { it.id == id && it.title == operation.name } }
            if (same.isEmpty()) throw Plan.Wrong("来源已经不叫「${operation.name}」，没有动。")
            if (rename(same) == 0) throw Plan.Wrong("没有改成，请再试一次。")
        }
        operation.article?.let { id ->
            val key = ShelfItem.Key(ResourceKind.DOC, id)
            if (connection.store.record(key).reflection != operation.note) throw Plan.Wrong("读后感后来又改过，没有动。")
            connection.reflect(key, operation.earlier, operation.origin)
        }
        if (!operation.hasTexts) return ""
        val earlier = try { disk { File(folder, "${operation.id}.texts").contents() } } catch (_: IOException) { null }?.let { decodeOrNull<List<Earlier>>(String(it)) } ?: throw Plan.Wrong("撤销记录读不出来。")
        var left = 0
        for (old in earlier) {
            val entry = library.entry(old.id)?.takeIf { !it.archived }
            val field = Plan.Field.entries.firstOrNull { it.key == old.field }
            val (rev, there) = when { entry == null -> null; field == null -> library.rest(old.id)?.let { it.rev to it.text }; else -> entry.rev to field(entry, field) } ?: (0 to null)
            // The change never reached it, or an earlier attempt took it back already.
            if (there == old.old) continue
            if (there == null || mark(there) != old.made || !put(old.id, rev, field, old.old, old.at)) left += 1
        }
        if (left == earlier.size) throw Plan.Wrong(if (left == 1) "这篇后来又改过，没有动。" else "这 $left 篇后来又改过，没有动。")
        return if (left > 0) "$left 篇后来又改过，没有动。" else ""
    }

    internal companion object {
        val DESK = LocalLibrary.Desk.Organizer
        private const val CANNOT = "这个我做不了"
        private const val ROUNDS = 3
        private const val MOST_CALLS = 8
        private const val MOST_LISTED = 120
        private const val MOST_READS = 5
        /** So much of the library goes to the model for one word of the person. */
        private const val MOST_DATA = 24_000
        private const val MOST_OPERATIONS = 30
        /** Another summary writes their texts anew. */
        private val SPOKEN = listOf("播客", "会议")
        private val HEADING = Regex("^#{1,6} ")

        fun subject(entry: LocalLibrary.Entry, state: LocalLibrary.State?) = Where.Subject(entry.id, entry.title, entry.category, entry.source, entry.link, state?.tags.orEmpty(), day(entry.published ?: entry.updated).toString())
        fun moment(day: String) = java.time.LocalDate.parse(day).atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()
    }
}

/** Writes the thoughts about an article from outside its page. */
internal fun Connection.reflect(key: ShelfItem.Key, text: String, origin: String?) {
    store.change(key) { it.copy(reflection = text, reflectionOrigin = origin.takeIf { SparkText.hasVisibleText(text) }) }
    pages[key]?.refresh()
}
