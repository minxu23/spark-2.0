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
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Reads the text of one web page. The app does it in a web view, because many pages write themselves with scripts. */
fun interface PageReader {
    class Page(val title: String, val text: String, val facts: ArticleFacts = ArticleFacts(), /** For a paper, which is no ordinary collected page. */ val category: String? = null,
               /** What belongs to it, such as the PDF of a paper. */ val files: List<NamedFile> = emptyList())
    /** The page is there but its text is not for us. The words are shown to the person. */
    class Refused(message: String) : Exception(message)
    /** There is no network, so the other pages would only wait as well. */
    class Offline : IOException("offline")

    /** The site has too much to do, and may have the page later. The words are shown when it stays that way. */
    class Busy(message: String) : IOException(message)

    suspend fun read(address: String): Page
}

/**
 * Reads the text of collected web pages into the library of this phone, one after the other.
 * Without a network they wait. A page that refuses says why, and the person may ask again.
 */
class Clipper internal constructor(
    private val library: LocalLibrary, private val reader: PageReader, loader: WebLoader, fitter: PictureFitter, private val tools: SiteTools, private val scope: CoroutineScope,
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
    /** The articles that the person opened or asked for. The last one goes before the others. */
    private val wanted = mutableListOf<String>()

    private fun set(id: String, change: (State) -> State) = _states.update { it + (id to change(it[id] ?: State())) }

    /** Tells the screen why the text of this article is missing. */
    suspend fun look(id: String) {
        if (_states.value[id]?.step == State.Step.READING) return
        val page = try { library.page(id) } catch (_: LocalLibrary.Problem) { return }
        if (_states.value[id]?.step == State.Step.READING) return
        set(id) { it.copy(step = if (page == null) State.Step.READY else if (page.reason == null) State.Step.WAITING else State.Step.FAILED, reason = page?.reason) }
        if (page != null && page.reason == null) {
            // Whoever collects a post is told first who learns of it. One from a subscription waits until the person has read that.
            if (SitePages.notice(page.address) != null && library.entryOrNull(id)?.feed != null) return
            want(id)
            run()
        }
    }

    private fun want(id: String) {
        wanted -= id
        wanted += id
    }

    /** The system may end Spark once it is out of sight. That says nothing against the page that is being read. */
    internal suspend fun leave() {
        for ((id, state) in _states.value) if (state.step == State.Step.READING) try { library.ended(id) } catch (_: LocalLibrary.Problem) {}
    }

    suspend fun retry(id: String) {
        try { library.tryAgain(id) } catch (_: LocalLibrary.Problem) { return }
        want(id)
        tries.remove(id)
        tried.remove(id)
        set(id) { it.copy(step = State.Step.WAITING, reason = null) }
        run()
    }

    /** Reads what waits and comes back when that is done. */
    internal suspend fun settled() {
        run()
        work?.join()
    }

    /** Prioritize the chosen pages, allowing a minute without progress. */
    internal suspend fun readFirst(ids: List<String>) {
        val asked = ids.toSet()
        val waiting = try { library.waiting() } catch (_: LocalLibrary.Problem) { return }
        val due = waiting.filter { it.id in asked && (!it.isFed || SitePages.notice(it.address) == null) }.map { it.id }
        if (due.isEmpty()) return
        due.forEach(::want)
        run()
        var left = due.size
        var idle = 0
        while (idle < 120) {
            delay(500)
            if (work?.isActive != true) return
            val now = due.count { it in wanted }
            if (now == 0) return
            if (now < left) {
                left = now
                idle = 0
            } else idle++
        }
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
                    val rest = try { library.waiting() } catch (_: LocalLibrary.Problem) { return@launch }.filter { it.id !in tried && (!it.isFed || it.id in wanted || !SitePages.isAskedFor(it.address)) }
                    val next = rest.maxByOrNull { wanted.indexOf(it.id) } ?: break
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
            val file = LocalLibrary.file(address)
            val url = if (file != null) null else WebAddress.encrypted(address) ?: throw PageReader.Refused("这个地址不能读取。请检查地址，或手动粘贴正文。")
            // Told before, because a page that ends the whole app must not do so at every start.
            if (!library.begin(id)) throw PageReader.Refused("读取这一篇时 Spark 几次意外中断。可以重试，或手动粘贴正文。")
            val page = if (url == null) Paper.page(library.file(id, file!!) ?: throw PageReader.Refused(Paper.LOCKED), file, tools) else read(url, id)
            store(page, id, url)
            step = State.Step.READY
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
            reason = (problem as? PageReader.Refused ?: problem as? PageReader.Busy)?.message ?: "网页没有打开，请检查网络和地址后重试。"
            try { library.missed(id, reason) } catch (_: LocalLibrary.Problem) {}
            library.entryOrNull(id)?.let { changed(it) }
        } finally {
            withContext(NonCancellable) { try { library.ended(id) } catch (_: LocalLibrary.Problem) {} }
            set(id) { it.copy(step = step, reason = reason) }
            if (step != State.Step.WAITING) wanted -= id
        }
        return true
    }

    private suspend fun read(address: String, id: String): PageReader.Page {
        withContext(background) { SitePages.read(address, tools) ?: Paper.read(address, tools, reader) }?.let { return it }
        return try { reader.read(address) } catch (refused: PageReader.Refused) {
            // It may be a PDF that does not say so. A subscription alone is no reason to load a large file.
            val isAsked = id in wanted || library.entry(id)?.feed == null
            (if (isAsked) withContext(background) { Paper.hidden(address, tools) } else null) ?: throw refused
        }
    }

    private suspend fun store(page: PageReader.Page, id: String, site: String?, current: () -> Boolean = { true }) {
        val entry = library.entry(id) ?: return
        // A service takes no more than this for one article. The paper itself goes before the pictures of its web page.
        val file = page.files.firstOrNull()?.takeIf { file -> entry.files.none { it.name == file.name } && entry.files.size < LocalLibrary.MOST_FILES && entry.files.sumOf { it.size } + file.data.size <= LocalLibrary.MOST_BYTES }
        val beside = entry.files + listOfNotNull(file?.let { LocalLibrary.Entry.Attached(it.name, "", it.data.size) })
        // A subscription brings many articles that nobody may open, so their pictures wait until the person asks.
        val taken = if (entry.feed != null) PagePictures.Taken(page.text) else withContext(background) {
            pictures.take(page.text, beside, isNew = true, site = site, article = entry.link, unwanted = library.removedPictures.known())
        }
        val told = if (page.category == null && (page.facts.author == null || page.facts.published == null)) ArticleFacts.ofPage(page.text) else page.facts
        val facts = ArticleFacts(page.facts.author ?: told.author, page.facts.published ?: told.published)
        val text = if (file == null) taken.text else "![[${file.name}]]\n\n${taken.text}"
        if (!current()) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CHANGED)
        val new = library.arrived(id, page.title, text, facts, taken.files + listOfNotNull(file), page.category)
        set(id) { it.copy(pictures = taken.note) }
        if (new != null) changed(new)
    }

    internal suspend fun version(original: LocalLibrary.Original, page: PageReader.Page, current: () -> Boolean): String {
        if (!WebAddress.shareable(original.address) || page.text.isBlank() || !current())
            throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CHANGED)
        val taken = withContext(background) {
            pictures.take(page.text, emptyList(), isNew = true, site = original.address, article = original.address, unwanted = library.removedPictures.known())
        }
        if (!current()) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CHANGED)
        val body = listOfNotNull("来自当前页面 · 仅保存已显示部分", page.facts.line.takeIf { it.isNotBlank() },
            "原网页：" + original.address, taken.text, taken.note).joinToString("\n\n")
        val clip = Clip(page.title + "（网页版本）", original.address, body, files = taken.files, placedPictures = taken.files.map { it.name }.toSet())
        val id = library.collect(clip, keepBody = true, original = original)
        library.entry(id)?.let { changed(it) }
        return taken.note ?: "已保存网页版本，原文和标记已保留。"
    }

    // Pages that ask for a proof

    /** The page to open for the person when its site wants a proof before it shows the text. */
    fun proof(address: String?): String? = address?.let(WebAddress::encrypted)?.takeIf { SitePages.script(it) != null }

    /**
     * Reads the text of a page that the person opened. [look] runs the script for its site there and says where the page lies.
     * Returns why it could not be read.
     */
    suspend fun read(id: String, look: suspend (script: String) -> SiteTools.Look): String? = read(id, { true }, look)

    suspend fun read(id: String, current: () -> Boolean, look: suspend (script: String) -> SiteTools.Look): String? {
        if (_states.value[id]?.step == State.Step.READING) return "正在读取这一篇，请稍等。"
        val before = _states.value[id] ?: State()
        return try {
            val address = library.page(id)?.address?.let(WebAddress::encrypted) ?: return "这一篇不再等待正文，没有改动。"
            val script = SitePages.script(address) ?: return "这个网页不能这样读取。"
            set(id) { it.copy(step = State.Step.READING, reason = null) }
            val found = look(script)
            store(withContext(background) { SitePages.read(found.values, found.address, address) }, id, address, current)
            set(id) { it.copy(step = State.Step.READY, reason = null) }
            wanted -= id
            null
        } catch (refused: PageReader.Refused) { refused.message } catch (problem: LocalLibrary.Problem) { problem.words } catch (_: IOException) { "没有读到正文，等网页显示完再试。" }
        finally { if (_states.value[id]?.step == State.Step.READING) set(id) { before } }
    }

    private suspend fun LocalLibrary.entryOrNull(id: String) = try { entry(id) } catch (_: LocalLibrary.Problem) { null }

    private val completed = mutableSetOf<String>()

    /** Retry on first open during this run. Subscriptions and imported articles wait for the button. */
    suspend fun completePictures(id: String) {
        val entry = library.entryOrNull(id) ?: return
        if (entry.category != "剪藏" || entry.feed != null || entry.origin != null) return
        if (library.draft(id).exists() || !completed.add(id)) return
        fetchPictures(id)
        set(id) { it.copy(pictures = null) }
    }

    suspend fun fetchPictures(id: String) {
        val now = _states.value[id] ?: State()
        if (now.fetching || now.step != State.Step.READY) return
        set(id) { it.copy(fetching = true, pictures = null) }
        var note: String? = null
        try {
            val entry = library.entry(id) ?: return
            val body = library.content(id).body
            val taken = withContext(background) { pictures.take(body, entry.files, isNew = false, site = entry.link, article = entry.link) }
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
