package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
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
 * 「交代一件事」: gets things done in the library of this phone at a word of the person, after `Organizer.swift` and the agent of Spark 1.0.
 * A model turns the word into plans and this phone finds the articles. Small changes are made at once, all others wait for a tap on their card.
 * Everything that was done is written down before it happens and can be taken back. Nothing here deletes anything or sends it to others.
 * The actions are those of `contracts/schemas/agent/actions.json`. Use it from the main thread only.
 */
class Organizer internal constructor(private val library: LocalLibrary, private val episodes: Episodes, private val session: MobileSession) {
    /** One change of a text or a field, as the person sees it. */
    data class Sample(val before: String, val old: String, val new: String, val after: String)

    data class Row(val id: String, val title: String, val about: String, val samples: List<Sample> = emptyList(), /** Whether there is an article to open. */ val isArticle: Boolean = true)

    /** What a plan would do now. */
    data class Preview(val title: String, val words: String, val rows: List<Row> = emptyList(), /** Why it cannot be done. */ val blocked: String? = null, /** False for what only looks something up. */ val canRun: Boolean = true, /** The text that a note gets, and the one it has. */ val note: String? = null, val earlier: String? = null,
                       /** So many articles would change, counted here and never taken from the model. */ val count: Int = rows.size, /** What the button says that does it. */ val button: String = "执行")

    @ConsistentCopyVisibility
    data class Card internal constructor(
        val id: String, /** Null when Spark did not take the plan over. */ val preview: Preview?, val problem: String? = null,
        /** What was made of it, by its identifier. */ val operation: String? = null, val isRunning: Boolean = false, val isDismissed: Boolean = false,
        /** It needed no tap. */ val isDirect: Boolean = false,
        internal val plan: Plan? = null, internal val source: String = "",
        /** The articles that the person saw, and the state of their texts. */ internal val seen: Map<String, Int> = emptyMap(),
        internal val offer: Subscriptions.Offer? = null,
        internal val articles: List<Episodes.Plan.Article> = emptyList(),
    ) {
        val canRun get() = plan != null && !isRunning && !isDismissed && operation == null && preview?.let { it.canRun && it.blocked == null } == true
    }

    data class Message(val id: String, val isMine: Boolean, val text: String, val cards: List<Card> = emptyList(), /** The answer to a question about the articles. */ val turn: Discussion.Turn? = null,
                       /** The model that was asked, and how often. */ internal val model: String = "", internal val questions: Int = 0)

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
        /** The model that understood it, and how often it was asked for that. No service says what one question cost. */ val model: String = "", val questions: Int = 0,
        internal val marked: List<String> = emptyList(), internal val mark: String = "", internal val isOn: Boolean = false,
        /** The article that was collected, or the report that is being written. */ internal val made: String? = null, internal val isReport: Boolean = false,
        /** The address of the subscription. */ internal val subscribed: String? = null,
        /** The summaries that were asked for, by their articles. */ internal val jobs: Map<String, String> = emptyMap(),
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
    /** The conversation about the library answers a question of this page. */
    private var isAnswering = false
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
        if (asked.codePointCount(0, asked.length) > Discussion.QUESTION_LIMIT) { _state.update { it.copy(problem = "一次不要超过${Discussion.QUESTION_LIMIT}字。") }; return }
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
                answer.cards.filter { it.isDirect }.forEach { run(it.id) }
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

    fun stop() {
        work?.cancel()
        // A question that the person asked on the page of the conversation goes on.
        if (isAnswering) episodes.discussion(null).stop()
    }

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
        val (client, ask) = episodes.client(DESK)
        val catalog = catalog()
        val rules = session.openLibrary()?.folded?.rules?.value.orEmpty()
        // What was cut off once must not come back.
        library.forgetAnswers(DESK)
        var prompt = withContext(session.background) { prompt(catalog, rules) }
        var room = MOST_DATA
        var reads = 0
        var questions = 0
        var isReminded = false
        var reply: Plan.Companion.Reply? = null
        for (round in 0..ROUNDS) {
            val answer = ask.ask(prompt, 4000, 180)
            questions += 1
            // An answer that cannot be read must not come back when the person asks again.
            library.forgetAnswers(DESK)
            val read = Plan.read(answer)
            reply = read
            if (read.isPromise && !isReminded && round < ROUNDS) {
                isReminded = true
                prompt += "\n\n===== 你刚才的回答 =====\n${answer.firstPoints(2000)}\n\n你说了要做，可是没有给指令，所以什么都不会发生。请重新回一个 JSON：要做就把指令写进 plans，要先看数据就用 tools，缺信息就在 reply 里问我。"
                continue
            }
            if (read.tools.isEmpty()) break
            if (round == ROUNDS) throw Plan.Wrong("查了${ROUNDS}轮还没有结果。请说得具体一些。")
            _state.update { it.copy(status = "正在查资料库…") }
            val found = read.tools.take(MOST_CALLS).mapIndexed { place, call ->
                val name = (call as? JsonObject)?.get("name")?.let { (it as? JsonPrimitive)?.contentOrNull }.orEmpty()
                val isRead = name == "read_article"
                if (isRead) reads += 1
                val whole = if (isRead && reads > MOST_READS) "一句话最多读${MOST_READS}次。" else try { look(name, call.jsonArgs(), catalog) } catch (wrong: Plan.Wrong) { "没有成功：" + wrong.words }
                val text = whole.firstPoints(room)
                room -= text.length
                "[${place + 1}] ${name.firstPoints(40)}\n$text" + if (text.length < whole.length) "\n（太多，后面没有给）" else ""
            }.joinToString("\n\n")
            prompt += "\n\n===== 查到的数据 =====\n$found\n\n" + if (round == ROUNDS - 1) "请回最终的 JSON，带 reply 和 plans，不能再查了。" else "请回最终的 JSON，或者再查一轮。"
            _state.update { it.copy(status = "正在想…") }
        }
        val said = reply!!
        if (said.isQuestion) return answered(asked, client.choice.model, questions)
        val cards = mutableListOf<Card>()
        var direct = 0
        for (raw in said.plans) {
            val id = UUID.randomUUID().toString()
            currentCoroutineContext().ensureActive()
            cards += try {
                val plan = Plan.of(raw, ::article)
                var card = preview(plan, catalog, asked).copy(id = id, source = raw.toString().firstPoints(600))
                // All of them together count, or a model could split many into small ones. A group only changes how the lists look.
                val count = if (plan is Plan.Fold || plan is Plan.Unfold) 0 else card.preview?.count ?: 0
                if (card.canRun && plan.isDirect(direct + count)) { card = card.copy(isDirect = true); direct += count }
                card
            } catch (wrong: Plan.Wrong) { Card(id, null, wrong.words) }
        }
        currentCoroutineContext().ensureActive()
        if (said.dropped > 0) cards += Card(UUID.randomUUID().toString(), null, "还有${said.dropped}条超过了一次${Plan.MOST}条，没有采用。")
        if (cards.isEmpty() && refuses(said.words)) note(said.words.removePrefix(CANNOT).trimStart('。', '，', ' ', '\n').ifEmpty { said.words }, asked)
        return Message(UUID.randomUUID().toString(), false, plain(said.words), cards, model = client.choice.model, questions = questions)
    }

    /** The conversation about the library answers what the articles say, with its sources. The answer stays there too. */
    private suspend fun answered(asked: String, model: String, questions: Int): Message {
        val discussion = episodes.discussion(null)
        _state.update { it.copy(status = "正在资料库里找答案…") }
        discussion.load()
        if (discussion.state.value.isBusy) throw Plan.Wrong("正在回答上一个问题，请稍后再问。")
        val before = discussion.state.value.turns.size
        isAnswering = true
        try {
            discussion.ask(asked)
            discussion.settled()
        } finally { isAnswering = false }
        currentCoroutineContext().ensureActive()
        val turn = discussion.state.value.turns.getOrNull(before) ?: throw Plan.Wrong(discussion.state.value.problem ?: "没有回答出来，请再问一次。")
        return Message(UUID.randomUUID().toString(), false, turn.answer, turn = turn, model = model, questions = questions + 2)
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
        val talk = now.messages.filter { it.isMine || !refuses(it.text) }.takeLast(20).map { (if (it.isMine) "我：" else "你：") + it.text.firstPoints(if (it.turn == null) 2000 else 500) }.toMutableList()
        while (talk.size > 1 && talk.sumOf { it.length } > 8000) talk.removeAt(0)
        return Prompts.fill(Prompts.organize, "most" to Plan.MOST, "edits" to Plan.MOST_EDITS, "hits" to Plan.MOST_HITS, "rounds" to ROUNDS, "listed" to MOST_LISTED, "reads" to MOST_READS, "today" to day(session.now()),
                            "summaries" to Plan.MOST_SUMMARIES, "picked" to Review.MOST_PICKED, "categories" to Plan.CATEGORIES.joinToString("、"), "cannot" to CANNOT,
                            "tags" to tags.take(300).joinToString("、") { "${it.name}（${it.count}）" }.ifEmpty { "（没有）" }, "alike" to alike,
                            "sources" to counted(catalog.subjects.map { it.source }) { if (it in catalog.feeds) "订阅，" else "" }, "domains" to counted(catalog.subjects.map { it.host }, 60),
                            "rules" to rules.joinToString("\n") { "${it.id}「${it.name}」：${it.where.words(catalog.subjects.count(it.where::matches))}" }.ifEmpty { "（没有）" }, "plans" to plans, "history" to talk.joinToString("\n"))
    }

    /** What the model may see before it answers. Nothing here changes anything. */
    private suspend fun look(name: String, args: JsonObject, catalog: Catalog): String {
        fun meant() = Plan.where(args["where"], true, ::article).let { where -> catalog.subjects.filter(where::matches) }
        fun one() = article(args["article"] ?: throw Plan.Wrong("没有写是哪一篇。")).let { catalog.byId[it] ?: throw Plan.Wrong("这一篇已经不在了。") }
        return when (name) {
            "count" -> "${meant().size}篇"
            "list_articles" -> meant().let { all ->
                (listOf("共${all.size}篇" + if (all.size > MOST_LISTED) "，只列最近的${MOST_LISTED}篇" else "") + all.take(MOST_LISTED).map { "${number(it.id)} | ${it.title.replace('\n', ' ').firstPoints(80)} | ${it.source.ifEmpty { it.category }.firstPoints(30)} | ${it.day} | ${it.tags.joinToString("、").ifEmpty { "没有标签" }.firstPoints(80)}" }).joinToString("\n")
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

    private suspend fun preview(plan: Plan, catalog: Catalog, asked: String): Card = when (plan) {
        // These ask others, which is done from the main thread.
        is Plan.Collect, is Plan.Subscribe, is Plan.Summarize, is Plan.Report -> outside(plan, catalog, asked)
        else -> inside(plan, catalog).let { (preview, seen) -> Card("", preview, plan = plan, seen = seen) }
    }

    /** What the person wrote, the oldest first. */
    private fun said() = now.messages.filter { it.isMine }.map { it.text }

    private fun own(wanted: String): String = Plan.address(wanted, said())?.let(FeedSource::address) ?: throw Plan.Wrong("网址要由你写在对话里，所以没有采用「${wanted.firstPoints(80)}」。")

    private suspend fun outside(plan: Plan, catalog: Catalog, asked: String): Card {
        val model = episodes.assistant.state.value.choice?.model ?: "模型"
        fun hits(where: Where) = catalog.subjects.filter(where::matches)
        return when (plan) {
            is Plan.Collect -> {
                val address = own(plan.address)
                val known = library.known(address)
                Card("", Preview("收录网址", "$address\n收进「剪藏」，再读取网页正文。", blocked = known?.let { "资料库里已经有《${it.title}》。" }, count = 1, button = "收录"), plan = Plan.Collect(address))
            }
            is Plan.Subscribe -> {
                val address = own(plan.address)
                val subscriptions = session.subscriptions ?: throw Plan.Wrong("本机资料库没有打开。")
                _state.update { it.copy(status = "正在看这个来源…") }
                val offer = try { subscriptions.look(address) } catch (refused: Subscriptions.Refused) { throw Plan.Wrong("没有订阅$address：" + refused.words) }
                val name = plan.title.ifEmpty { offer.title }
                val kind = plan.kind.ifEmpty { offer.kind }
                val words = "$address\n归在「$kind」" + (if (plan.group.isEmpty()) "" else "，分组「${plan.group}」") + "，先收最近${FIRST}篇，以后按订阅设置检查更新。"
                Card("", Preview("订阅「$name」", words, offer.recent.mapIndexed { place, title -> Row(place.toString(), title, "", isArticle = false) }, count = 1, button = "订阅"),
                     plan = Plan.Subscribe(address, name, kind, plan.group), offer = offer)
            }
            is Plan.Summarize -> {
                val all = hits(plan.where)
                val found = episodes.plan(all.take(MOST_SEARCHED).map { it.id })
                val articles = found.articles.take(Plan.MOST_SUMMARIES)
                val rest = found.articles.size - articles.size
                var words = plan.where.words(all.size) + "。"
                if (articles.isNotEmpty()) words += "给其中${articles.size}篇写小结" + (if (rest > 0) "（一次最多${Plan.MOST_SUMMARIES}篇，还剩${rest}篇）" else "") + "，播客和会议还有整理稿。文字会一篇一篇发给$model，可能产生费用。"
                if (found.skipped.isNotEmpty()) words += "跳过：${found.skipped}。"
                if (all.size > MOST_SEARCHED) words += "只看了最近的${MOST_SEARCHED}篇。"
                val known = articles.mapTo(HashSet()) { it.id }
                val device = session.batchDevice
                val blocked = when {
                    articles.isEmpty() -> "没有可以整理的文章。"
                    BatchLimit.isLarge(articles.size, device) -> BatchLimit.message(device)
                    else -> null
                }
                Card("", Preview("整理${articles.size}篇", words, all.filter { it.id in known }.map(::row), blocked, count = articles.size, button = "开始"), plan = plan, articles = articles)
            }
            is Plan.Report -> {
                val picked = plan.where?.let(::hits).orEmpty()
                val review = Review(plan.kind, plan.days, plan.topic, plan.months, picked.take(Review.MOST_PICKED + 1).map { it.id })
                val outlook = episodes.outlook(review)
                val words = "会用到" + (if (plan.kind == Review.Kind.TOPIC) "其中相关的几十篇，先查" else "") + "${outlook.articles}篇，发给$model，最多问${outlook.questions}次，可能产生费用。用到的划线、笔记和读后感也会发过去。写好后放进「报告」。"
                Card("", Preview(review.title, words, if (plan.kind == Review.Kind.PICKED) picked.map(::row) else emptyList(), outlook.problem, count = outlook.articles, button = "开始写"), plan = plan)
            }
            else -> throw Plan.Wrong("这件事在这里做不了。")
        }
    }

    private suspend fun inside(plan: Plan, catalog: Catalog): Pair<Preview, Map<String, Int>> = withContext(session.background) {
        val rules = session.openLibrary()?.folded?.rules?.value.orEmpty()
        fun hits(where: Where) = catalog.subjects.filter(where::matches)
        fun seen(all: List<Where.Subject>) = all.associate { it.id to 0 }
        when (plan) {
            is Plan.Marked -> {
                val all = hits(plan.where)
                val wanted = all.filter { has(plan.mark, catalog.states[it.id]) != plan.isOn }
                Preview(plan.mark.words(plan.isOn), plan.where.words(all.size) + "。" + if (wanted.size < all.size) "${all.size - wanted.size}篇已经是这样。" else "", wanted.map(::row), if (wanted.isEmpty()) "没有要改的文章。" else null) to seen(wanted)
            }
            is Plan.Collect, is Plan.Subscribe, is Plan.Summarize, is Plan.Report -> throw Plan.Wrong("这件事在这里做不了。")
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
                Preview((if (plan.isAdded) "加标签「" else "去掉标签「") + plan.name + "」", plan.where.words(all.size) + "。" + (if (rest.size < all.size) "${all.size - rest.size}篇已经是这样。" else "") + if (full.isEmpty()) "" else "${full.size}篇的标签已满。",
                        wanted.map(::row), if (wanted.isEmpty()) "没有要改的文章。" else null) to seen(wanted)
            }
            is Plan.Merge -> {
                val known = plan.gone.filter { name -> catalog.subjects.any { name in it.tags } }
                val all = catalog.subjects.filter { one -> known.any { it in one.tags } }
                Preview("合并标签", (known.ifEmpty { plan.gone }).joinToString("、") { "「$it」" } + "换成「${plan.into}」，共${all.size}篇。", all.map(::row), if (all.isEmpty()) "没有文章带这些标签。" else null) to seen(all)
            }
            is Plan.Rename -> {
                val all = catalog.subjects.filter { it.source == plan.source }
                Preview("来源改名", "「${plan.source}」改成「${plan.name}」，共${all.size}篇。", emptyList(),
                        if (plan.source !in catalog.feeds) "只能改订阅来源的名字，没有找到「${plan.source}」这个订阅。" else if (plan.name == plan.source) "名字没有变化。" else if (plan.name in catalog.feeds) "已经有叫「${plan.name}」的订阅。" else null) to emptyMap()
            }
            is Plan.Edit -> {
                val entries = library.all().associateBy { it.id }
                val all = hits(plan.where).mapNotNull { one -> entries[one.id]?.let { one to it } }
                // A subscription names the source of its articles, and the next sync brings those of another device again.
                val fixed = if (plan.field == Plan.Field.SOURCE) all.filter { it.second.feed != null || it.second.origin != null } else emptyList()
                val wanted = (all - fixed.toSet()).filter { field(it.second, plan.field) != plan.value }
                Preview("改${plan.field.title}", plan.where.words(all.size) + "，${plan.field.title}改成「${plan.value}」。" + if (fixed.isEmpty()) "" else "${fixed.size}篇来自订阅或同步，不改来源。",
                        wanted.take(Plan.MOST_EDITS + 1).map { (one, entry) -> row(one, listOf(Sample("", field(entry, plan.field).ifEmpty { "（空）" }, plan.value, ""))) },
                        if (wanted.isEmpty()) "没有要改的文章。" else if (plan.field == Plan.Field.TITLE && wanted.size > 1) "标题一次只能改一篇，这里有${wanted.size}篇。" else tooMany(wanted.size), count = wanted.size) to wanted.associate { it.first.id to it.second.rev }
            }
            is Plan.Replace -> {
                val all = hits(plan.where).filter { it.category !in SPOKEN }
                val rows = mutableListOf<Row>()
                val revs = mutableMapOf<String, Int>()
                var count = 0
                var marked = 0
                var isEmptied = false
                for (one in all) {
                    val rest = library.rest(one.id) ?: continue
                    val places = PlainWords.find(rest.text, plan.old, plan.isExact, Plan.MOST_HITS + 1)
                    if (places.isEmpty()) continue
                    count += places.size
                    if (plan.new.isBlank() && PlainWords.replace(rest.text, places, plan.new).isBlank()) isEmptied = true
                    if (catalog.states[one.id]?.marks?.isNotEmpty() == true) marked += 1
                    revs[one.id] = rest.rev
                    rows += row(one, places.take(3).map { place -> PlainWords.around(rest.text, place).let { (before, old, after) -> Sample(before, old, plan.new, after) } }).let { it.copy(about = it.about + "，${places.size}处") }
                    if (count > Plan.MOST_HITS || rows.size > Plan.MOST_EDITS) break
                }
                Preview("替换文字", "「${plan.old}」" + (if (plan.new.isEmpty()) "删去" else "换成「${plan.new}」") + "，${rows.size}篇里有${count}处。链接、图片、代码和小结不改。" + (if (marked > 0) "其中${marked}篇有划线，划过的文字改了以后，那处划线可能对不上。" else ""), rows,
                        if (rows.isEmpty()) "没有找到这段文字。" else if (isEmptied) "这样会有文章没有正文，所以没有采用。" else if (count > Plan.MOST_HITS) "超过了一次${Plan.MOST_HITS}处，请缩小范围。" else tooMany(rows.size)) to revs
            }
            is Plan.Note -> {
                val one = catalog.byId[plan.article] ?: throw Plan.Wrong("这一篇已经不在了。")
                val earlier = catalog.states[one.id]?.reflection.orEmpty()
                Preview(if (plan.text.isEmpty()) "清除读后感" else "写读后感", if (earlier.isEmpty() || plan.text.isEmpty()) "写在这一篇后面：" else "会换掉原来的读后感。", listOf(row(one)), if (earlier == plan.text) "没有变化。" else null, note = plan.text, earlier = earlier) to emptyMap()
            }
        }
    }

    private fun tooMany(count: Int) = if (count > Plan.MOST_EDITS) "超过了一次${Plan.MOST_EDITS}篇，请缩小范围。" else null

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
        val shown = card(id) ?: return
        val plan = shown.plan ?: return
        if (!shown.canRun) return
        val message = now.messages.first { message -> message.cards.any { it.id == id } }
        change(id) { it.copy(isRunning = true, problem = null) }
        session.work {
            var made: String? = null
            val problem = try { made = turn.withLock {
                // A card before this one may have changed the same articles, which this one still means.
                val card = card(id) ?: shown
                val preview = card.preview!!
                val base = Operation(UUID.randomUUID().toString(), session.now(), preview.title, preview.words.firstPoints(300), "", model = message.model, questions = message.questions)
                try { perform(plan, card, base) } catch (failed: Exception) {
                    // It may have been written down before it failed.
                    if (now.operations.any { it.id == base.id }) keep(now.operations.filter { it.id != base.id })
                    throw failed
                }
                base.id
            }; null } catch (failed: Exception) { words(failed) }
            change(id) { it.copy(isRunning = false, operation = made, isDirect = it.isDirect && problem == null, problem = problem) }
        }
    }

    /** Also what nobody foresaw is said on the card and does not end Spark. */
    private fun words(failed: Exception) = when (failed) {
        is CancellationException -> throw failed
        is Plan.Wrong -> failed.words
        else -> Episodes.message(failed)
    }

    private suspend fun perform(plan: Plan, card: Card, base: Operation) {
        load()
        val connection = session.openLibrary() ?: throw Plan.Wrong("本机资料库没有打开。")
        suspend fun begin(operation: Operation) { if (!keep(listOf(operation) + now.operations)) throw Plan.Wrong("没有存下撤销记录，所以没有改动。请检查剩余空间。") }
        // What was done is on the list also when there is no more room for its last words.
        suspend fun end(change: (Operation) -> Operation) {
            val all = now.operations.map { if (it.id == base.id) change(it) else it }
            if (!keep(all)) _state.update { it.copy(operations = all) }
        }
        when (plan) {
            is Plan.Marked -> {
                val states = episodes.states()
                val wanted = here(card.seen.keys).filter { has(plan.mark, states[it]) != plan.isOn }
                if (wanted.isEmpty()) throw Plan.Wrong("没有要改的文章。")
                begin(base.copy(marked = wanted, mark = plan.mark.key, isOn = plan.isOn, result = "改了${wanted.size}篇"))
                set(connection, plan.mark, plan.isOn, wanted)
            }
            is Plan.Collect -> {
                library.known(plan.address)?.let { throw Plan.Wrong("资料库里已经有《${it.title}》。") }
                val clip = Clip(WebAddress.linkTitle(plan.address) ?: plan.address, plan.address)
                begin(base.copy(made = clip.id, result = "已收录"))
                connection.collect(clip)
            }
            is Plan.Subscribe -> {
                val subscriptions = session.subscriptions
                val offer = card.offer
                if (subscriptions == null || offer == null) throw Plan.Wrong("请再说一次。")
                begin(base.copy(subscribed = offer.address, name = plan.title, result = "已订阅"))
                if (!subscriptions.add(offer, plan.title, plan.kind, plan.group, FIRST)) throw Plan.Wrong(subscriptions.state.value.problem ?: "没有订阅成，可能已经订阅过。")
            }
            is Plan.Summarize -> {
                begin(base.copy(result = "没有开始"))
                episodes.start(card.articles)
                val jobs = card.articles.mapNotNull { one -> episodes.state.value.job(one.id)?.takeIf { it.isOpen }?.let { one.id to it.wish } }.toMap()
                if (jobs.isEmpty()) throw Plan.Wrong("没有要整理的文章，可能已经整理过。")
                end { it.copy(jobs = jobs, result = "已开始整理${jobs.size}篇") }
            }
            is Plan.Report -> {
                val id = Review.newId()
                val articles = if (plan.where == null) emptyList() else card.preview!!.rows.map { it.id }
                begin(base.copy(made = id, isReport = true, result = "已开始写"))
                if (!episodes.start(Review(plan.kind, plan.days, plan.topic, plan.months, articles), id)) throw Plan.Wrong("同样的复盘已经在写了。")
            }
            is Plan.Query -> throw Plan.Wrong("这一条只是查找。")
            is Plan.Fold -> {
                val folds = connection.folded ?: throw Plan.Wrong("本机资料库没有打开。")
                folds.rules.value.firstOrNull { it.where == plan.where }?.let { throw Plan.Wrong("已经有条件相同的一组「${it.name}」。") }
                if (folds.rules.value.size >= FoldedSources.MOST_RULES) throw Plan.Wrong("最多${FoldedSources.MOST_RULES}条折叠规则。")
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
                edit(wanted.map { Change(it, plan.field, field(it, plan.field), plan.value) }, card.seen.size, base, ::begin) { result -> end { it.copy(result = result) } }
            }
            is Plan.Replace -> {
                val entries = library.all().associateBy { it.id }
                val wanted = card.seen.mapNotNull { (id, rev) ->
                    val entry = entries[id]?.takeIf { it.rev == rev && !it.archived } ?: return@mapNotNull null
                    val rest = library.rest(id)?.takeIf { it.rev == rev } ?: return@mapNotNull null
                    Change(entry, null, rest.text, withContext(session.background) { PlainWords.replace(rest.text, PlainWords.find(rest.text, plan.old, plan.isExact, Plan.MOST_HITS), plan.new) })
                }
                edit(wanted, card.seen.size, base, ::begin) { result -> end { it.copy(result = result) } }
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

    /** Those that still are in the library. */
    private suspend fun here(ids: Collection<String>): List<String> {
        val there = library.all().filter { !it.archived }.mapTo(HashSet()) { it.id }
        return ids.filter { it in there }.sorted()
    }

    private fun set(connection: Connection, mark: Plan.Mark, isOn: Boolean, ids: List<String>) =
        ids.forEach { connection.set(mark.flag, isOn, ShelfItem.Key(ResourceKind.DOC, it)) }

    private fun has(mark: Plan.Mark, state: LocalLibrary.State?) = when (mark) {
        Plan.Mark.STARRED -> state?.starred == true
        Plan.Mark.LATER -> state?.later == true
        Plan.Mark.READ -> state?.read == true
    }

    private fun feeds() = session.subscriptions?.let { if (it.state.value.feeds.isNotEmpty()) it.state.value.feeds else null }

    private suspend fun tag(connection: Connection, articles: Collection<String>, base: Operation, begin: suspend (Operation) -> Unit, change: (List<String>) -> List<String>) {
        val there = library.all().filter { !it.archived }.mapTo(HashSet()) { it.id }
        fun key(id: String) = ShelfItem.Key(ResourceKind.DOC, id)
        val changes = articles.filter { it in there }.mapNotNull { id ->
            val old = connection.store.record(key(id)).tags
            val new = ArticleTags.cleaned(change(old))
            if (new == old) null else id to Tags(new - old.toSet(), old - new.toSet())
        }.toMap()
        if (changes.isEmpty()) throw Plan.Wrong("没有要改的文章。")
        begin(base.copy(tags = changes, result = "改了${changes.size}篇"))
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
        end("改了${count}篇" + if (problem != null) "，其余没有改：$problem" else if (count < seen) "，${seen - count}篇刚刚改过，没有动" else "")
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
                } catch (failed: Exception) { words(failed) }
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
        val mark = Plan.Mark.entries.firstOrNull { it.key == operation.mark }
        if (mark != null) {
            val states = episodes.states()
            val same = here(operation.marked).filter { has(mark, states[it]) == operation.isOn }
            if (same.isEmpty()) throw Plan.Wrong("这些文章后来又改过，没有动。")
            set(connection, mark, !operation.isOn, same)
            if (same.size < operation.marked.size) return "${operation.marked.size - same.size}篇后来又改过，没有动。"
        }
        operation.subscribed?.let { address ->
            val subscriptions = session.subscriptions?.takeIf { it.open() } ?: throw Plan.Wrong("订阅暂时读不出来，请稍后再试。")
            val feed = subscriptions.state.value.feeds.firstOrNull { it.address == address } ?: throw Plan.Wrong("这个订阅已经不在了。")
            subscriptions.remove(feed.id)
            if (subscriptions.state.value.feeds.any { it.id == feed.id }) throw Plan.Wrong(subscriptions.state.value.problem ?: "没有退订成功，请再试一次。")
            return "已经收下的文章留在资料库里。"
        }
        if (operation.jobs.isNotEmpty()) {
            episodes.open()
            val open = operation.jobs.filter { (id, wish) -> episodes.state.value.job(id)?.let { it.wish == wish && it.isOpen } == true }.keys
            if (open.isEmpty()) throw Plan.Wrong("已经整理完了，没有可以停下的。小结留在文章里。")
            open.forEach(episodes::remove)
            return if (open.size < operation.jobs.size) "停下了${open.size}篇，已经整理好的留着。" else ""
        }
        operation.made?.let { id ->
            episodes.open()
            val job = episodes.state.value.job(id)
            if (operation.isReport && job != null && job.step != Episodes.Job.Step.DONE) { episodes.remove(id); return "" }
            if (library.entry(id)?.archived != false) throw Plan.Wrong("这篇已经不在资料库里。")
            connection.setArchived(id, true)?.let { throw Plan.Wrong(it) }
            return "已移到废纸篓。"
        }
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
        if (left == earlier.size) throw Plan.Wrong(if (left == 1) "这篇后来又改过，没有动。" else "这${left}篇后来又改过，没有动。")
        return if (left > 0) "${left}篇后来又改过，没有动。" else ""
    }

    // What came of it

    /** How far the work is that an operation began, in words. Null when there is none. */
    fun progress(operation: Operation, work: Episodes.State): String? {
        if (operation.isUndone) return null
        if (operation.isReport) return operation.made?.let { work.job(it)?.words }
        if (operation.jobs.isEmpty()) return null
        val mine = operation.jobs.mapNotNull { (id, wish) -> work.job(id)?.takeIf { it.wish == wish } }
        val open = mine.count { it.isOpen }
        val failed = mine.count { it.step == Episodes.Job.Step.FAILED }
        return if (open > 0) "还有${open}篇在排队或整理" else if (failed > 0) "${failed}篇没有做成，可以在「我的」的「整理任务」里重试" else "都整理完了"
    }

    /** The article that an operation made, once there is one to open. */
    fun page(operation: Operation, work: Episodes.State): String? = operation.made?.takeIf { !operation.isUndone && (!operation.isReport || work.job(it)?.hasPage != false) }

    companion object {
        /** More articles at once wait for a tap. */
        const val MOST_DIRECT = Plan.MOST_DIRECT
        /** Whether a word of the model begins by saying that it cannot do this. Small models do not keep to the exact words. */
        internal fun refuses(words: String) = REFUSES.containsMatchIn(words.substringBefore('。'))
        /** The short numbers are only between Spark and the model. */
        internal fun plain(words: String) = words.replace(NUMBER_IN_BRACKETS, "").replace(NUMBER, "")
        private val REFUSES = Regex("做不了|做不到|没法替你|没有这个功能")
        private val NUMBER_IN_BRACKETS = Regex("[（(]编号\\s*#?\\d+[）)]")
        private val NUMBER = Regex("编号\\s*#?\\d+(?:的)?(?:那篇|这篇|的文章)?")
        /** The most recent articles that a new subscription brings, as its page offers. */
        private const val FIRST = 5
        /** So many articles are looked through for summaries that are missing. */
        private const val MOST_SEARCHED = 300

        internal val DESK = LocalLibrary.Desk.Organizer
        internal const val CANNOT = "这个我做不了"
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

        internal fun subject(entry: LocalLibrary.Entry, state: LocalLibrary.State?) = Where.Subject(entry.id, entry.title, entry.category, entry.source, entry.link, state?.tags.orEmpty(), day(entry.published ?: entry.updated).toString())
        internal fun moment(day: String) = java.time.LocalDate.parse(day).atStartOfDay(java.time.ZoneId.systemDefault()).toEpochSecond()
    }
}

/** Writes the thoughts about an article from outside its page. */
internal fun Connection.reflect(key: ShelfItem.Key, text: String, origin: String?) {
    store.change(key) { it.copy(reflection = text, reflectionOrigin = origin.takeIf { SparkText.hasVisibleText(text) }) }
    pages[key]?.refresh()
}
