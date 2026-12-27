package dev.sparkcloud.spark2.core

import java.io.File
import java.time.ZoneId
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.serialization.Serializable

/** One of the topics that the person follows most these days. */
@Serializable
data class FocusTopic(val name: String, val words: List<String> = emptyList(), val read: Int = 0, val clipped: Int = 0, val lines: List<Line> = emptyList(), val judgement: String = "",
                      val projects: List<Project> = emptyList()) {
    /** An article of the person's own that a sentence rests on. */
    @Serializable
    data class Article(val kind: String, val id: String, val isAway: Boolean = false) {
        constructor(key: ShelfItem.Key) : this(key.kind.key, key.id, key.isAway)
        val key get() = ResourceKind.entries.firstOrNull { it.key == kind }?.let { ShelfItem.Key(it, id, isAway) }
    }

    /**
     * One sentence about what changed, and where it comes from. [date] is as the source gave it, empty where it gave none.
     * [link] is a page on the web, and null for an article of the person's own.
     */
    @Serializable
    data class Line(val text: String, val source: String, val date: String = "", val link: String? = null, val article: Article? = null)

    @Serializable
    data class Project(val name: String, val about: String, val link: String)
}

/** An article that was read or clipped. */
internal data class Seen(val key: ShelfItem.Key, val title: String, val source: String, val words: String, val moment: Long, val isClipped: Boolean, val isMarked: Boolean)

/** What is left out of both: what the person wrote and what Spark put together. */
internal val UNSEEN = listOf("报告", "简报", "随手记")

/**
 * 「最近关注」: the three topics that the person read and clipped most in the last two weeks. The rules are those of `RecentFocus.swift`.
 *
 * Off until the person turns it on, and the web until 「联网与花费」 is on too. At most once a day.
 * What goes where: the chosen model reads titles and beginnings of the person's own articles, as for the brief of the day.
 * Whatever searches the web, the model's own search and GitHub, is given the names and key words of the topics and nothing else.
 */
class RecentFocus internal constructor(private val scope: CoroutineScope) {
    @Serializable
    data class Saved(
        val version: Int = 1,
        val isOn: Boolean = false,
        val usesWeb: Boolean = false,
        /** Names of topics that the person does not want to see. */
        val dropped: List<String> = emptyList(),
        val topics: List<FocusTopic> = emptyList(),
        val made: Long? = null,
        val tried: Long? = null,
        val triedWithWeb: Long? = null,
        /** Whether [topics] were written with what the web says. */
        val fromWeb: Boolean = false,
        /** The accounts of services whose articles went into [topics]. */
        val accounts: Set<String> = emptySet(),
        val problem: String? = null,
    )

    private val kept = Kept("recent-focus.json", Saved.serializer(), Saved()) { it.version }
    val state: StateFlow<Saved> get() = kept.state
    private val _step = MutableStateFlow<String?>(null)
    /** What is being done, or null. */
    val step: StateFlow<String?> = _step.asStateFlow()
    private var work: Job? = null
    /** A run that was stopped must not write over what came after it. */
    private var round = 0

    internal fun open(folder: File) = kept.open(folder)

    private fun stop() {
        work?.cancel()
        work = null
        _step.value = null
        round += 1
    }

    /** Turning it off takes away what was written. */
    internal fun turn(on: Boolean) {
        if (!on) stop()
        kept.change { if (on) it.copy(isOn = true) else it.copy(isOn = false, topics = emptyList(), made = null, accounts = emptySet(), fromWeb = false, problem = null) }
    }

    internal fun turnWeb(on: Boolean) {
        if (!on) stop()
        kept.change { it.copy(usesWeb = on) }
    }

    /** Another account is connected than the one whose articles were read. Nothing of it stays, not even a name. The day that was paid for still counts. */
    internal fun leave(here: Set<String>) {
        if (here.isEmpty() || here.containsAll(state.value.accounts)) return
        stop()
        kept.change { it.copy(topics = emptyList(), dropped = emptyList(), made = null, accounts = emptySet(), fromWeb = false, problem = null) }
    }

    /** 「不关注这个」. */
    fun drop(name: String) { kept.change { saved -> saved.copy(dropped = if (name in saved.dropped) saved.dropped else saved.dropped + name, topics = saved.topics.filter { it.name != name }) } }

    fun restore(name: String) { kept.change { it.copy(dropped = it.dropped - name) } }

    internal fun isDue(canSearch: Boolean, now: Long, zone: ZoneId = ZoneId.systemDefault()): Boolean {
        val saved = state.value
        if (!saved.isOn || work != null) return false
        val day = PhoneBrief.day(now, zone)
        // A clock that was wrong must not keep it away for ever.
        fun isOld(date: Long?) = date == null || date < day || date > now + 86_400
        if (isOld(saved.tried)) return true
        // The web was turned on after today's topics were written without it.
        return saved.usesWeb && canSearch && !saved.fromWeb && isOld(saved.triedWithWeb)
    }

    internal data class Input(val articles: List<Seen>, val quotes: List<String>, val accounts: Set<String>)

    /** Runs one round. [stillAllowed] is asked before every paid request. */
    internal fun start(asked: ModelClient, github: suspend (String) -> String, now: Long, stillAllowed: () -> Boolean, input: suspend () -> Input) {
        // Whether the service answered once, which it may have been paid for.
        val answered = AtomicBoolean()
        val client = asked.wrapped { load -> ModelClient.Load { question -> load.load(question).also { if (it.status == 200) answered.set(true) } } }
        val search = if (state.value.usesWeb && FocusSearch.works(client.choice.provider)) FocusSearch(client, github) else null
        round += 1
        val mine = round
        _step.value = "正在挑选最近读过的内容"
        work = scope.launch {
            // The notes of an earlier round of today, which was paid for.
            var before: Pair<Long?, Long?>? = null
            try {
                val found = input()
                if (round != mine) return@launch
                if (found.articles.size < FocusWriting.FEWEST) {
                    // Nothing was asked, so another look later today costs nothing.
                    kept.change { it.copy(topics = emptyList(), made = now, accounts = emptySet(), problem = null) }
                    return@launch
                }
                before = state.value.tried to state.value.triedWithWeb
                // Also when this service cannot search: changing the service later is no new round.
                // Without this note on the disk, the same day could be paid for again and again.
                if (!kept.change { it.copy(tried = now, triedWithWeb = if (it.usesWeb) now else it.triedWithWeb) }) return@launch
                val writing = FocusWriting(client, search, now) { words ->
                    if (round != mine || !stillAllowed()) throw FocusWriting.Unwanted()
                    _step.value = words
                }
                val topics = writing.topics(found.articles, found.quotes, state.value.dropped)
                if (round != mine) return@launch
                kept.change { saved -> saved.copy(topics = topics.filter { it.name !in saved.dropped }, made = now, accounts = found.accounts, fromWeb = search != null, problem = null) }
            } catch (problem: CancellationException) {
                throw problem
            } catch (_: FocusWriting.Unwanted) {
            } catch (problem: Exception) {
                if (round != mine) return@launch
                val broken = problem as? ModelClient.Interrupted
                // Without a network, or stopped by the limit, before the first answer nothing was paid, and it goes on by itself.
                val isFree = (broken?.let { !it.isBroken } ?: (problem is Spending.Stopped)) && !answered.get()
                val earlier = before
                kept.change { saved ->
                    val noted = saved.copy(problem = problem.message ?: "没有写成，请重试。")
                    if (isFree && earlier != null) noted.copy(tried = earlier.first, triedWithWeb = earlier.second) else noted
                }
            } finally {
                if (round == mine) { work = null; _step.value = null }
            }
        }
    }

    /** Waits for the round that goes on. */
    internal suspend fun settled() { work?.join() }

    /** The person asks for another try after one that did not work. */
    internal fun forgetTry() { kept.change { it.copy(tried = null, triedWithWeb = null, problem = null) } }
}
