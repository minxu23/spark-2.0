package dev.sparkcloud.spark2.core

import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/**
 * Questions and answers about one article or about the whole library. Nothing is sent before the person presses 「发送」.
 * Every answer was paid for, so all of them stay on this phone until the person clears them.
 * The rules are those of `Discussion.swift`. Use it from the main thread only.
 */
class Discussion internal constructor(/** Null for the library. */ val article: String?, /** The questions keep to the articles with this tag. */ val tag: String?, private val library: LocalLibrary, private val episodes: Episodes, private val session: MobileSession) {
    /** An article that an answer names. */
    data class Source(val id: String, val number: Int, val title: String, val about: String)

    @Serializable
    data class Turn internal constructor(
        val question: String, val answer: String,
        internal val cited: List<DiscussPrompt.Source> = emptyList(),
        /** What the person should know about it, such as that a long text was not sent whole. */
        val remark: String = "",
        /** Whose words the model saw, also in articles that the answer does not name. */
        internal val accounts: Set<String> = emptySet(),
        /** The model that answered, and its name with that of its provider. */
        internal val model: String = "", internal val writer: String = "",
        val id: String = UUID.randomUUID().toString(),
    ) {
        val sources get() = cited.map { Source(it.id, it.number, it.title, it.about) }
    }

    data class State(
        val turns: List<Turn> = emptyList(),
        /** So many of them are in the article, or in a report. */
        val kept: Int = 0,
        /** The question that is being answered. */
        val asking: String? = null,
        val isKeeping: Boolean = false,
        val status: String = "",
        val problem: String? = null,
        /** The report that was made last. */
        val report: String? = null,
    ) {
        val isBusy get() = asking != null || isKeeping
        val canKeep get() = !isBusy && kept < turns.size
    }

    @Serializable
    private class Saved(val turns: List<Turn>, val kept: Int, /** The report that all kept ones are in. */ val report: String? = null)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val now get() = state.value
    /** What the person is writing. A question without an answer stays here, also when its page was left. */
    var draft = ""
    private val desk = LocalLibrary.Desk.Questions(article, tag)
    private var work: Job? = null
    private var isLoaded = false
    private var keptIn: String? = null

    /** The conversation of an earlier day. What was kept in a report that is gone is not kept any more. */
    suspend fun load() {
        read()
        val id = keptIn ?: return
        val isThere = try { library.isKept(id) } catch (_: LocalLibrary.Problem) { return }
        if (isThere || now.isBusy || keptIn != id) return
        keptIn = null
        _state.update { it.copy(kept = 0, report = null, status = "") }
    }

    private suspend fun read() {
        if (isLoaded) return
        val saved = library.answer(TURNS, desk)?.let { decodeOrNull<Saved>(it) }
        if (isLoaded) return
        isLoaded = true
        if (saved == null) return
        keptIn = saved.report
        _state.update { it.copy(turns = saved.turns + it.turns, kept = saved.kept) }
    }

    /** False when it could not be written down. The answer is on the screen all the same. */
    private suspend fun write(): Boolean = try {
        library.keepAnswer(json.encodeToString(Saved(now.turns, now.kept, keptIn)), TURNS, desk)
        true
    } catch (_: ModelClient.Interrupted) { false }

    fun clear() {
        if (now.isBusy) return
        keptIn = null
        _state.value = State()
        session.work { library.forgetAnswers(desk) }
    }

    /** Goes on when the person leaves the page. */
    fun ask(text: String) {
        val question = text.trim()
        if (question.isEmpty() || now.isBusy) return
        val problem = when {
            question.codePointCount(0, question.length) > QUESTION_LIMIT -> "问题不要超过${QUESTION_LIMIT}字。"
            now.turns.size >= DiscussPrompt.MOST_TURNS -> "一次对话最多 ${DiscussPrompt.MOST_TURNS} 轮。先存下来，再重新开始。"
            else -> null
        }
        if (problem != null) { _state.update { it.copy(problem = problem) }; return }
        _state.update { it.copy(asking = question, problem = null, report = null, status = "正在回答…") }
        episodes.asks(1)
        work = session.scope.launch(start = CoroutineStart.UNDISPATCHED) {
            var failure: String? = null
            try {
                read()
                val turn = answer(question)
                // Earlier answers were a part of the question.
                _state.update { it.copy(turns = it.turns + turn.copy(accounts = turn.accounts + it.turns.flatMap(Turn::accounts))) }
                if (draft.trim() == question) draft = ""
                if (!write()) failure = "回答没有存下来，离开前先复制。请检查剩余空间。"
            } catch (error: Exception) {
                failure = when (error) {
                    is CancellationException -> null
                    is ModelClient.Interrupted -> "网络断了，没有收到回答。问题还在输入框里，连上后请再发一次。"
                    else -> words(error)
                }
            } finally {
                episodes.asks(-1)
                _state.update { it.copy(asking = null, status = "", problem = failure) }
            }
        }
    }

    fun stop() { work?.cancel() }

    /** Waits for the answer that is on its way. */
    internal suspend fun settled() { work?.join() }

    private suspend fun answer(question: String): Turn {
        val (client, ask) = episodes.client(desk)
        val history = now.turns.map { DiscussPrompt.Turn(it.question, it.answer) }
        fun turn(answer: String, cited: List<DiscussPrompt.Source>, remark: String, accounts: Set<String>) =
            Turn(question, answer, cited, remark, accounts, client.choice.model, client.choice.title)
        if (article != null) {
            val whole = library.readable(article) ?: throw ModelClient.Failure("这篇已经不在资料库里。")
            if (whole.text.isEmpty()) throw ModelClient.Failure("这篇还没有正文，没法追问。")
            val text = if (whole.isPaper) Paper.beforeReferences(whole.text) else whole.text
            val part = text.firstPoints(if (whole.isPaper) Paper.MOST else EpisodePrompt.MOST)
            val answer = ask.ask(FollowUp.prompt(whole.title, part, question, history, whole.isPaper), 3000, 600).trim()
            return turn(answer, emptyList(), if (part.length < text.length) "这篇太长，只把前${maxOf(1, part.length * 100L / text.length)}%交给了模型。"
                        else if (whole.isShortened) "用到的原文里，太长的只把前面一部分交给了模型。" else "", whole.accounts)
        }
        // Before anything is paid for.
        val states = episodes.states()
        val texts = library.texts().let { if (tag == null) it else Topics.on(tag, it, states) }
        if (tag != null && texts.isEmpty()) throw ModelClient.Failure("「$tag」这个主题下已经没有文章。")
        tell("正在想检索词…")
        val reply = DiscussPrompt.reply(ask.ask(DiscussPrompt.words(question, history, day(session.now()).toString()), 300, 180), question)
        var (found, total) = if (reply.isFull) withContext(session.background) { LibraryQuestions.list(texts, states, reply) } else emptyList<LibraryQuestions.Found>() to 0
        val isList = found.isNotEmpty()
        if (!isList) {
            tell("正在资料库里找相关内容${reply.span}…")
            found = withContext(session.background) { LibraryQuestions.search(texts, states, reply) }
        }
        // Few of them hold the words, but all are about the topic. The newest ones help out with their summaries.
        if (tag != null && !isList && found.size < DiscussPrompt.LEAST_ON_TAG) found = LibraryQuestions.filled(found, texts, reply)
        if (found.isEmpty()) return Turn(question, DiscussPrompt.NOT_FOUND, remark = "找的是：" + reply.words.joinToString("、"))
        tell("正在用${found.size}篇材料写回答…")
        val accounts = library.accounts(found.map { it.source.id }, states)
        val materials = found.map { it.material }
        val prompt = if (isList) DiscussPrompt.list(question, history, materials, total, tag) else DiscussPrompt.answer(question, history, materials, tag)
        val answer = ask.ask(prompt, if (isList) DiscussPrompt.LIST_LIMIT else 4000, 600).trim()
        return turn(answer, LibraryQuestions.cited(answer, found), "", accounts)
    }

    private fun tell(status: String) = _state.update { it.copy(status = status) }

    /** Puts the answers at the end of the article, or makes a report of the conversation. */
    fun keep() {
        if (!now.canKeep) return
        _state.update { it.copy(isKeeping = true, problem = null) }
        session.work {
            val turns = now.turns
            try {
                if (article != null) {
                    val new = turns.drop(now.kept)
                    library.append(new.map { DiscussPrompt.Turn(it.question, it.answer) }, article, new.flatMap(Turn::accounts).toSet()) ?: throw ModelClient.Failure("这篇已经不在资料库里。")
                    session.openLibrary()?.changed(article)
                    _state.update { it.copy(kept = turns.size, status = "已存进本文末尾的「追问」。") }
                } else {
                    val models = turns.map { it.model }.filter { it.isNotEmpty() }.distinct().joinToString("、")
                    val body = DiscussPrompt.document(turns.map { DiscussPrompt.Answered(it.question, it.answer, it.cited) }, Review.stamp(session.now(), models.ifEmpty { "模型" }), tag)
                    // The same conversation again is the same report, also when the app ended before it knew that it was kept. Unless the person threw that one away.
                    val id = ("report-" + turns.last().id).let { if (library.entry(it)?.archived == true) Review.newId() else it }
                    library.report(id, DiscussPrompt.title(turns[0].question), body, DiscussPrompt.flat(ArticleText.plain(turns[0].answer)), turns.lastOrNull { it.writer.isNotEmpty() }?.writer.orEmpty(),
                                   turns.flatMap { it.cited }.map { it.id }.distinct(), turns.flatMap(Turn::accounts).toSet())
                    session.openLibrary()?.changed(id)
                    keptIn = id
                    _state.update { it.copy(kept = turns.size, status = "已存成一篇复盘。", report = id) }
                }
                write()
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                _state.update { it.copy(problem = "没有存上：" + words(error)) }
            } finally { _state.update { it.copy(isKeeping = false) } }
        }
    }

    private fun words(error: Exception) = Episodes.interruption(error) ?: Episodes.message(error)

    companion object {
        private const val TURNS = "turns"
        const val QUESTION_LIMIT = DiscussPrompt.QUESTION_LIMIT
        /** So many articles give their text to an answer, and so many their titles. */
        const val MOST_TEXTS = DiscussPrompt.MOST_TEXTS
        const val MOST_TITLES = DiscussPrompt.MOST_TITLES
    }
}
