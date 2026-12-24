package dev.sparkcloud.spark2.core

import java.io.IOException
import kotlinx.coroutines.CancellationException
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Reads the text of one web page. The app does it in a web view, because many pages write themselves with scripts. */
fun interface PageReader {
    class Page(val title: String, val text: String, val facts: ArticleFacts = ArticleFacts())
    /** The page is there but its text is not for us. The words are shown to the person. */
    class Refused(message: String) : Exception(message)
    /** There is no network, so the other pages would only wait as well. */
    class Offline : IOException("offline")

    suspend fun read(address: String): Page
}

/**
 * Reads the text of collected web pages into the library of this phone, one after the other.
 * Without a network they wait. A page that refuses says why, and the person may ask again.
 */
class Clipper internal constructor(
    private val library: LocalLibrary, private val reader: PageReader, loader: WebLoader, fitter: PictureFitter, private val scope: CoroutineScope,
    private val background: CoroutineContext,
    private val changed: suspend (LocalLibrary.Entry) -> Unit,
) {
    /** What is known of one article whose text or pictures are not all here. */
    data class State(val step: Step = Step.READY, val reason: String? = null, val pictures: String? = null, val fetching: Boolean = false) {
        enum class Step { READY, WAITING, READING, FAILED }
    }

    private val _states = MutableStateFlow(emptyMap<String, State>())
    val states: StateFlow<Map<String, State>> = _states.asStateFlow()
    private val pictures = PagePictures(loader, fitter)
    private var work: Job? = null
    private var again = false
    /** How often a page did not answer since Spark was opened. */
    private val tries = mutableMapOf<String, Int>()
    /** Was asked for in this round. */
    private val tried = mutableSetOf<String>()
    /** The article that is open, which goes before the others. */
    private var wanted: String? = null

    private fun set(id: String, change: (State) -> State) = _states.update { it + (id to change(it[id] ?: State())) }

    /** Tells the screen why the text of this article is missing. */
    suspend fun look(id: String) {
        if (_states.value[id]?.step == State.Step.READING) return
        val page = try { library.page(id) } catch (_: LocalLibrary.Problem) { return }
        if (_states.value[id]?.step == State.Step.READING) return
        set(id) { it.copy(step = if (page == null) State.Step.READY else if (page.reason == null) State.Step.WAITING else State.Step.FAILED, reason = page?.reason) }
        if (page != null && page.reason == null) {
            wanted = id
            run()
        }
    }

    suspend fun retry(id: String) {
        try { library.tryAgain(id) } catch (_: LocalLibrary.Problem) { return }
        wanted = id
        tries.remove(id)
        tried.remove(id)
        set(id) { it.copy(step = State.Step.WAITING, reason = null) }
        run()
    }

    /** Goes on for as long as pages wait, whatever screen is open. */
    fun run() {
        again = true
        if (work?.isActive == true) return
        work = scope.launch {
            tried.clear()
            while (again) {
                again = false
                while (true) {
                    val rest = try { library.waiting() } catch (_: LocalLibrary.Problem) { return@launch }.filter { it.id !in tried }
                    val next = rest.firstOrNull { it.id == wanted } ?: rest.firstOrNull() ?: break
                    tried += next.id
                    if (!clip(next.id, next.address)) return@launch
                }
            }
        }
    }

    /** False when the others would only wait as well. */
    private suspend fun clip(id: String, address: String): Boolean {
        set(id) { it.copy(step = State.Step.READING, reason = null) }
        var step = State.Step.WAITING
        var reason: String? = null
        try {
            val url = WebAddress.encrypted(address) ?: throw PageReader.Refused("这个地址不能读取。请检查地址，或手动粘贴正文。")
            // Told before, because a page that ends the whole app must not do so at every start.
            if (!library.begin(id)) throw PageReader.Refused("读取这个网页时 Spark 几次意外中断。可以重试，或手动粘贴正文。")
            val page = reader.read(url)
            val entry = library.entry(id) ?: return true
            // A subscription brings many articles that nobody may open, so their pictures wait until the person asks.
            val taken = if (entry.feed != null) PagePictures.Taken(page.text) else withContext(background) { pictures.take(page.text, entry.files, isNew = true, site = url) }
            val told = if (page.facts.author == null || page.facts.published == null) ArticleFacts.ofPage(page.text) else page.facts
            val facts = ArticleFacts(page.facts.author ?: told.author, page.facts.published ?: told.published)
            val new = library.arrived(id, page.title, taken.text, facts, taken.files)
            step = State.Step.READY
            set(id) { it.copy(pictures = taken.note) }
            if (new != null) changed(new)
        } catch (_: PageReader.Offline) {
            again = false
            return false
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (_: LocalLibrary.Problem) {
            return true
        } catch (problem: Exception) {
            if (problem !is IOException && problem !is PageReader.Refused) throw problem
            // A weak network looks like this. The others go on, and this one is asked again when Spark is opened.
            if (problem is IOException && (tries[id] ?: 0) < 2) {
                tries[id] = (tries[id] ?: 0) + 1
                return true
            }
            step = State.Step.FAILED
            reason = (problem as? PageReader.Refused)?.message ?: "网页没有打开，请检查网络和地址后重试。"
            try { library.missed(id, reason) } catch (_: LocalLibrary.Problem) {}
            library.entryOrNull(id)?.let { changed(it) }
        } finally {
            withContext(NonCancellable) { try { library.ended(id) } catch (_: LocalLibrary.Problem) {} }
            set(id) { it.copy(step = step, reason = reason) }
        }
        return true
    }

    private suspend fun LocalLibrary.entryOrNull(id: String) = try { entry(id) } catch (_: LocalLibrary.Problem) { null }

    /** Stores the pictures that an article still names on the web. Only the person asks for this. */
    suspend fun fetchPictures(id: String) {
        val now = _states.value[id] ?: State()
        if (now.fetching || now.step != State.Step.READY) return
        set(id) { it.copy(fetching = true, pictures = null) }
        var note: String? = null
        try {
            val entry = library.entry(id) ?: return
            val body = library.content(id).body
            val taken = withContext(background) { pictures.take(body, entry.files, isNew = false, site = entry.link) }
            note = taken.note
            if (taken.text != body) {
                val new = library.illustrate(id, entry.rev, taken.text, taken.files)
                if (new == null) note = "这篇刚刚有改动，图片没有存下。请再试一次。" else changed(new)
            }
        } catch (_: LocalLibrary.Problem) {
            note = "图片没有存下，请检查剩余空间后重试。"
        } finally {
            set(id) { it.copy(fetching = false, pictures = note) }
        }
    }
}
