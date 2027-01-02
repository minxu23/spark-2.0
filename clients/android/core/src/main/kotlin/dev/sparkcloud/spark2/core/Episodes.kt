package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.UUID
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as Work
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/**
 * Writes summaries on this phone, one after the other: the words of an episode first, then what the chosen model makes of them.
 * The list lies in a file, and every answer of the model is kept until its article is done, so an interruption costs nothing.
 * The rules are those of `Episodes.swift`. Use it from the main thread only.
 */
class Episodes internal constructor(
    private val library: LocalLibrary, val assistant: Assistant, private val load: FeedSource.Load, private val listener: Listener?, private val session: MobileSession,
) {
    @Serializable
    data class Job internal constructor(
        /** The article. */
        val id: String,
        val title: String,
        /** The same article may be started again before the earlier work has ended. */
        internal val wish: String = UUID.randomUUID().toString(),
        val step: Step = Step.WAITING,
        /** What it is doing, why it failed, or what came of it. */
        val words: String = QUEUED,
        /** The person allowed to load the audio of this one, and said what language to listen for. */
        internal val listens: String? = null,
        val isAutomatic: Boolean = false,
        /** It failed because there was nothing to read. */
        val isWordless: Boolean = false,
        /** How often the connection broke off since the model last answered. Each of these questions may have been paid for. */
        internal val broken: Int = 0,
        /** The text is there, but not its translation. */
        internal val lacksTranslation: Boolean = false,
        /** When something that may pass kept Spark from the words of a new episode for the first time. */
        internal val delayed: Long? = null,
        /** How often work on it began since it last got any further. It stays when Spark is ended in the middle. */
        internal val begun: Int = 0,
        /** So many questions were sent since the person last wished for it. */
        internal val paid: Int = 0,
        /** A report about several articles, whose own name is [id]. */
        val review: Review? = null,
        /** Today's brief, of what came after this moment. Its own name is [id]. */
        val briefSince: Long? = null,
        /** Its text gets a translation, and nothing else. */
        val isTranslation: Boolean = false,
        /** It has its place among the automatic work of a day. */
        internal val isCounted: Boolean = false,
        val changed: Long = 0,
        /** Its captions have to come from YouTube, which refuses for now. */
        internal val youtube: Boolean = false,
    ) {
        @Serializable
        enum class Step {
            @SerialName("waiting") WAITING,
            @SerialName("running") RUNNING,
            @SerialName("failed") FAILED,
            @SerialName("done") DONE,
        }

        /** Its audio is what counts, and the person may want another language. */
        val isHeard get() = listens != null
        val isOpen get() = step == Step.WAITING || step == Step.RUNNING
        val awaitsYouTube get() = youtube && step == Step.WAITING
        val isBrief get() = briefSince != null
        /** It writes an article of its own, which is not there before. */
        internal val makes get() = review != null || isBrief
        /** A report has none before it is written. */
        val hasPage get() = !makes || step == Step.DONE
        internal val desk get() = if (makes) LocalLibrary.Desk.Report(id) else LocalLibrary.Desk.Article(id)
    }

    data class State(
        val jobs: List<Job> = emptyList(),
        /** Why the rest waits: three in a row failed, which is hardly the fault of the episodes. */
        val halt: String? = null,
        /** What can be done with the articles that a screen asked about. */
        val offers: Map<String, Offer> = emptyMap(),
        /** The list could not be read or stored. */
        val problem: String? = null,
        /** So many questions of the person wait for an answer. */
        val asking: Int = 0,
        /** YouTube refused, and what needs it waits together. */
        val youtube: YouTubePause? = null,
    ) {
        val isHeldByYouTube get() = youtube != null && jobs.any { it.awaitsYouTube }
        val running get() = jobs.firstOrNull { it.step == Job.Step.RUNNING }
        val open get() = jobs.filter { it.isOpen }
        /** Something was sent, or will be, and its answer is waited for. */
        val isAwaited get() = running != null || asking > 0
        fun job(id: String) = jobs.firstOrNull { it.id == id }
    }

    /** What can be done with an open article. */
    data class Offer(
        val kind: Kind,
        /** Null until there is a summary. */
        val writer: String?,
        val hasWords: Boolean,
        /** Whether there is audio to listen to when there are no captions. */
        val hasAudio: Boolean,
        val seconds: Int,
        /** What the episode is probably spoken in. */
        val language: String,
        /** Whether a summary makes sense. A short text and a report need none. */
        val canSum: Boolean,
        /** Gets a guide to its sections and no short summary. */
        val isPaper: Boolean = false,
        /** So many paragraphs are in another language and have no translation yet. */
        val untranslated: Int = 0,
    ) {
        val canTranslate get() = untranslated > 0

        enum class Kind {
            /** There are captions, a text of the publisher, or words that were heard before. */
            EPISODE,
            /** Only the audio is there. It is loaded when the person wants that. */
            AUDIO,
            ARTICLE,
        }
    }

    /** The article was deleted, or lies in the trash. */
    internal class Gone : Exception()

    /** There is nothing to read, but perhaps something to listen to. */
    private class Wordless(hasAudio: Boolean, canListen: Boolean) : Exception(if (hasAudio && canListen) "这一期没有字幕或文字稿。可以下载音频，在这台设备上转写。" else if (hasAudio) "这一期没有字幕或文字稿，这台设备也不能在本机转写音频。" else "这一期没有字幕或文字稿，也没有可以下载的音频。")

    /** The words may be there later. */
    private class Delayed(val reason: String, override val cause: Exception) : Exception()

    @Serializable
    private class Saved(val jobs: List<Job> = emptyList(), val halt: String? = null, /** Articles that left the list while a part of their translation was missing. */ val lacking: Set<String> = emptySet(),
                        /** When the automatic work of the last day began. */ val spent: List<Long> = emptyList(),
                        /** When the last brief was begun. */ val briefed: Long? = null,
                        /** Where the days begin that no brief was written of yet. */ val owed: Long? = null,
                        /** Where the days of the last brief began, also after it left the list. */ val covered: Long? = null,
                        val youtube: YouTubePause? = null)

    /** What came of the work, and whether everything that was paid for is in the article now. */
    private class Outcome(val words: String, val isWhole: Boolean)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    /** Whether this phone can write down what is said in an audio file. */
    val canListen get() = listener != null
    private val file = File(library.root, "jobs.json")
    private val files = Mutex()
    private var loaded = false
    private var lacking = emptySet<String>()
    private var spent = emptyList<Long>()
    private var briefed: Long? = null
    private var owed: Long? = null
    private var covered: Long? = null
    private var work: Work? = null
    private var current: Work? = null
    /** The work ends as soon as it can. */
    private var pausing = false
    /** Somebody wanted to go on while the work was still ending. */
    private var again = false
    /** The person wants something done although the automatic work has stopped. */
    private var wished = false

    init {
        assistant.automaticEnded = { session.work { if (open()) dropAutomatic { true } } }
        assistant.briefsEnded = { session.work { dropBrief() } }
    }

    private val now get() = state.value
    private fun job(id: String) = now.job(id)

    // The list

    /** False when it cannot be read. Then nothing is written over it. */
    suspend fun open(): Boolean = loaded || files.withLock {
        if (loaded) return true
        val data = try { withContext(Dispatchers.IO) { file.contents() } } catch (_: IOException) {
            _state.update { it.copy(problem = "整理任务读不出来，请重新打开 Spark 再试。") }
            return false
        }
        val saved = data?.let { decodeOrNull<Saved>(String(it)) } ?: Saved()
        lacking = saved.lacking
        spent = saved.spent
        briefed = saved.briefed
        owed = saved.owed
        covered = saved.covered
        _state.update { it.copy(problem = null, halt = saved.halt, youtube = saved.youtube, jobs = saved.jobs.map { job ->
            if (job.step != Job.Step.RUNNING) job
            // Otherwise a file that ends the app would end it again at every start.
            else if (job.begun >= 3) job.copy(step = Job.Step.FAILED, words = "做这一篇时 Spark 连续3次意外关闭，先不再试。", begun = 0)
            else job.copy(step = Job.Step.WAITING, words = "上次被打断，接着做")
        }) }
        loaded = true
        setAlarm()
        if (now.jobs.none { it.isHeard }) listener?.forget()
        if (!assistant.state.value.isAutomatic) dropAutomatic { true }
        // The app may have ended before a report that was stopped was thrown away.
        library.forgetReports(now.jobs.filter { it.makes }.map { it.id }.toSet())
        true
    }

    /** The files follow in the order of the changes, and the last one says all. A loss would only empty the list of work. */
    private fun write() { session.work { files.withLock { store() } } }

    private suspend fun store(): Boolean {
        if (!loaded) return false
        val text = json.encodeToString(Saved(now.jobs, now.halt, lacking, spent, briefed, owed, covered, now.youtube))
        val isKept = withContext(NonCancellable + Dispatchers.IO) {
            try {
                library.root.makeFolder()
                file.replace(text.toByteArray())
                true
            } catch (_: IOException) { false }
        }
        _state.update { it.copy(problem = if (isKept) null else "整理任务的进度没有存下，请检查剩余空间。") }
        return isKept
    }

    private fun set(jobs: List<Job>, keeps: Boolean = true) {
        _state.update { it.copy(jobs = jobs) }
        if (keeps) write()
    }

    private fun change(id: String, keeps: Boolean = true, change: (Job) -> Job) = set(now.jobs.map { if (it.id == id) change(it).copy(changed = session.now()) else it }, keeps)
    private fun halt(reason: String?) = _state.update { it.copy(halt = reason) }

    // Wishes

    /** Tells the open article what can be done with it. */
    suspend fun look(id: String) {
        open()
        val material = try { library.material(id) } catch (_: LocalLibrary.Problem) { null }
        val kind = material?.takeIf { !it.isWaiting }?.let { withContext(session.background) { kind(it) } }
        val offer = if (kind == null) null else Offer(kind, material.writer, material.hasWords, material.audio != null, material.seconds,
                                                      withContext(session.background) { Transcript.language(material.title + "\n" + material.text) }, material.isWorkable, material.isPaper,
                                                      withContext(session.background) { untranslated(material) })
        _state.update { it.copy(offers = if (offer == null) it.offers - id else it.offers + (id to offer)) }
    }

    /** Null when there is nothing to read or to hear. */
    private fun kind(material: LocalLibrary.Material): Offer.Kind? = when {
        !material.isEpisode -> Offer.Kind.ARTICLE
        material.hasWords || material.video != null || material.transcript != null || material.isSpoken -> Offer.Kind.EPISODE
        else -> Offer.Kind.AUDIO.takeIf { material.audio != null }
    }

    /** Puts an article on the list. [listens] names the language when the person wants its audio written down. */
    suspend fun start(id: String, title: String, listens: String? = null) {
        if (!open()) return
        val old = job(id)?.takeIf { it.isOpen }
        if (old == null) add(id, title, listens) else {
            // What Spark put on the list by itself becomes the person's own wish.
            if (!old.isAutomatic && (listens == null || old.step != Job.Step.WAITING)) return
            change(id) { it.copy(isAutomatic = false, listens = listens ?: it.listens) }
        }
        wish()
        resume()
    }

    /** Every paragraph gets its translation. */
    suspend fun translate(id: String, title: String) {
        if (open() && job(id)?.isOpen != true) begin(Job(id, title, isTranslation = true))
    }

    suspend fun outlook(review: Review): Review.Outlook {
        val texts = try { library.texts() } catch (problem: LocalLibrary.Problem) { return Review.Outlook(questions = 0, problem = problem.words) }
        val states = states()
        return withContext(session.background) { ReviewDesk(review, session.now(), texts, states).outlook() }
    }

    /** Puts a report on the list. Two taps are one wish. */
    suspend fun start(review: Review) {
        if (open() && now.open.none { it.review == review }) begin(Job(Review.newId(), review.title, review = review))
    }

    /** As above, with a name that the caller knows. False when the same report is on the list already or the list cannot be read. */
    internal suspend fun start(review: Review, id: String): Boolean {
        if (!open() || now.open.any { it.review == review }) return false
        begin(Job(id, review.title, review = review))
        return true
    }

    private suspend fun begin(job: Job) {
        add(job)
        wish()
        resume()
    }

    /** What the person did with every article, also what no list shows. */
    internal fun states() = session.openLibrary()?.store?.freshStates().orEmpty()

    private val discussions = mutableMapOf<Pair<String?, String?>, Discussion>()

    /** One conversation for each article, and one for each topic, and one for the library, also after its page was left. */
    fun discussion(article: String?, tag: String? = null): Discussion = discussions.getOrPut(article to tag) { Discussion(article, tag, library, this, session) }

    /** What the person says about tidying the library. */
    val organizer by lazy { Organizer(library, this, session) }

    internal fun asks(more: Int) = _state.update { it.copy(asking = it.asking + more) }

    /** What would happen with several articles at once. The person sees the numbers before anything is sent. */
    data class Plan(
        val articles: List<Article> = emptyList(),
        /** Those that have a summary or are on the list already. */
        val done: Int = 0,
        /** Only audio is there, which is never loaded without a question of its own. */
        val silent: Int = 0,
        /** Too short, not read yet, or a summary itself. */
        val unfit: Int = 0,
    ) {
        data class Article(val id: String, val title: String)

        val skipped get() = listOf(done to "已有小结或正在排队", silent to "只有音频，要逐篇点「转写」", unfit to "正文太短或还没取到")
            .filter { it.first > 0 }.joinToString("，") { (count, words) -> "${count}篇$words" }
    }

    suspend fun plan(ids: List<String>): Plan {
        open()
        var plan = Plan()
        for (id in ids) {
            val material = try { library.material(id) } catch (_: LocalLibrary.Problem) { null }
            val kind = material?.takeIf { it.isWorkable }?.let { withContext(session.background) { kind(it) } }
            plan = when {
                job(id)?.isOpen == true || kind != null && material.writer != null -> plan.copy(done = plan.done + 1)
                kind == null -> plan.copy(unfit = plan.unfit + 1)
                kind == Offer.Kind.AUDIO -> plan.copy(silent = plan.silent + 1)
                else -> plan.copy(articles = plan.articles + Plan.Article(id, material.title))
            }
        }
        return plan
    }

    /** Puts all of them on the list at once, except those that got their summary since the person was asked. */
    suspend fun start(articles: List<Plan.Article>) {
        if (BatchLimit.isLarge(articles.size, session.batchDevice)) {
            _state.update { it.copy(problem = BatchLimit.message(session.batchDevice)) }
            return
        }
        val rest = plan(articles.map { it.id }).articles
        if (rest.isEmpty() || !open()) return
        for (article in rest) if (job(article.id)?.isOpen != true) add(article.id, article.title, null)
        wish()
        resume()
    }

    private fun add(id: String, title: String, listens: String?) = add(Job(id, title, listens = listens))

    private fun add(job: Job) {
        val lacks = job(job.id)?.lacksTranslation == true || job.id in lacking
        lacking -= job.id
        set(now.jobs.filter { it.id != job.id } + job.copy(lacksTranslation = lacks, changed = session.now()))
    }

    /** A wish of the person goes on by itself. What Spark put on the list and then stopped waits for 「继续」, because it costs money too. */
    private fun wish() {
        if (now.jobs.any { it.isAutomatic && it.step == Job.Step.WAITING }) wished = true else halt(null)
        write()
    }

    /** New episodes of the subscriptions, when the person wants them done without being asked. */
    internal suspend fun arrived(id: String, title: String) {
        assistant.reload()
        fun isWanted() = assistant.state.value.run { isAutomatic && choice != null }
        if (isWanted() && open() && isWanted() && job(id) == null) set(now.jobs + Job(id, title, isAutomatic = true, changed = session.now()))
    }

    /** The person left a subscription, so nobody wants its new episodes any more. */
    internal suspend fun dropAutomatic(feed: String) {
        if (!open()) return
        val its = now.jobs.filter { it.isAutomatic && it.isOpen && try { library.entry(it.id)?.feed == feed } catch (_: LocalLibrary.Problem) { false } }.map { it.id }
        dropAutomatic { it in its }
    }

    /** Whatever was asked for by hand stays. */
    private fun dropAutomatic(matches: (String) -> Boolean) = now.jobs.filter { it.isAutomatic && it.isOpen && matches(it.id) }.forEach { remove(it.id) }

    // YouTube

    /** Tries again when the pause is over, while Spark is running. */
    private var alarm: Work? = null
    /** One try before the pause is over, because the network is another one. */
    private var early = false

    /** What the page of the tasks says about the pause, by the clock of this session. */
    fun youtubeWords(pause: YouTubePause) = pause.words(session.now())

    /** The person does not want to wait. Should YouTube refuse again, the next pause is still longer. */
    fun retryYouTube() {
        val pause = now.youtube ?: return
        early = false
        alarm?.cancel()
        _state.update { it.copy(youtube = pause.copy(isStopped = false, until = session.now())) }
        tellHeld()
        wish()
        session.work { resume() }
    }

    /** No further try until the person asks. What waits stays on the list. */
    fun stopYouTube() {
        val pause = now.youtube ?: return
        early = false
        alarm?.cancel()
        _state.update { it.copy(youtube = pause.copy(isStopped = true)) }
        tellHeld()
    }

    private fun holds(job: Job) = job.youtube && job.listens == null && now.youtube?.holds(session.now()) == true && !early

    /** Another network may be let in. One try for each pause, however often the network changes. */
    suspend fun networkChanged() {
        if (!open()) return
        val pause = now.youtube ?: return
        if (pause.isStopped || !pause.holds(session.now()) || pause.usedEarly || now.jobs.none { it.awaitsYouTube && it.listens == null }) return
        _state.update { it.copy(youtube = pause.copy(usedEarly = true)) }
        early = true
        write()
        resume()
    }

    private fun refused(blocked: Captions.Blocked, wasEarly: Boolean) {
        // A try ahead of time that fails leaves the pause as it was.
        if (!wasEarly) _state.update { it.copy(youtube = YouTubePause.after(it.youtube, blocked.isLimited, session.now())) }
        tellHeld()
        setAlarm()
    }

    /** YouTube answers again. */
    private fun answeredYouTube() {
        if (now.youtube == null) return
        early = false
        alarm?.cancel()
        _state.update { state -> state.copy(youtube = null, jobs = state.jobs.map { if (!it.youtube) it else it.copy(youtube = false, words = if (it.step == Job.Step.WAITING) QUEUED else it.words) }) }
        write()
    }

    private fun tellHeld() {
        val words = now.youtube?.words(session.now()) ?: return
        set(now.jobs.map { if (it.awaitsYouTube) it.copy(words = words) else it })
    }

    private fun setAlarm() {
        alarm?.cancel()
        val pause = now.youtube ?: return
        val seconds = pause.until - session.now()
        if (pause.isStopped || seconds <= 0) return
        alarm = session.scope.launch {
            delay(seconds * 1000)
            tellHeld()
            resume()
        }
    }

    fun retry(id: String) {
        if (job(id)?.awaitsYouTube == true) return retryYouTube()
        change(id) { it.copy(step = Job.Step.WAITING, words = QUEUED, isWordless = false, isAutomatic = false, broken = 0, paid = 0) }
        wish()
        session.work { resume() }
    }

    /** Stops it, or takes it off the list. What it brought stays, also the answers that were paid for, so another start asks only for the rest. */
    fun remove(id: String) {
        val old = job(id) ?: return
        val going = current?.takeIf { old.step == Job.Step.RUNNING }
        going?.cancel()
        if (old.lacksTranslation) lacking += id
        // Nobody can start a report again that has left the list. Its work may still be writing.
        if (old.makes) session.work { going?.join(); library.forgetAnswers(old.desk) }
        set(now.jobs.filter { it.id != id })
        if (old.isHeard && now.jobs.none { it.isHeard }) session.work { listener?.forget() }
    }

    fun clearDone() {
        lacking += now.jobs.filter { !it.isOpen && it.lacksTranslation }.map { it.id }
        val reports = now.jobs.filter { !it.isOpen && it.makes }.map { it.desk }
        if (reports.isNotEmpty()) session.work { reports.forEach { library.forgetAnswers(it) } }
        set(now.jobs.filter { it.isOpen })
        if (now.jobs.none { it.isHeard }) session.work { listener?.forget() }
    }

    /** The person has read why the work stopped. */
    fun goOn() {
        if (spent.size >= MOST_AUTOMATIC) spent = emptyList()
        halt(null)
        write()
        session.work { resume() }
    }

    /** Goes on with what waits. Called whenever the app comes back. */
    suspend fun resume() {
        if (!open()) return
        assistant.reload()
        if (work != null) { again = true; return }
        if (now.halt != null && !wished || now.jobs.none { it.step == Job.Step.WAITING && !holds(it) }) return
        wished = false
        pausing = false
        // It begins also when the app ends at once, or the work would never be taken away.
        work = session.scope.launch {
            try { run() } finally { work = null }
            if (again) {
                again = false
                resume()
            }
        }
    }

    /** Waits for the work that is going on. */
    suspend fun finished() {
        while (true) (work ?: break).join()
        files.withLock { }
    }

    /** Leaves the rest for later. */
    fun pause() {
        again = false
        pausing = true
        current?.cancel()
    }

    // Working

    private suspend fun run() {
        var failures = 0
        val later = mutableSetOf<String>()
        while (!pausing) {
            val waiting = now.jobs.filter { it.step == Job.Step.WAITING && it.wish !in later && !holds(it) && (now.halt == null || !it.isAutomatic) }
            // The person's own wishes go first.
            val next = waiting.firstOrNull { !it.isAutomatic } ?: waiting.firstOrNull() ?: return
            val id = next.id
            if (next.isAutomatic) {
                spent = spent.filter { abs(session.now() - it) < 24 * 3600 }
                // A source may bring any number of episodes, and each one costs money.
                if (spent.size >= MOST_AUTOMATIC && !next.isCounted) { stop("一天内已经自动整理了${MOST_AUTOMATIC}篇，先停下了，免得多花钱。"); continue }
            }
            change(id, keeps = false) { it.copy(step = Job.Step.RUNNING, words = "正在准备", begun = it.begun + 1) }
            files.withLock { store() }
            // The person may have stopped it meanwhile.
            if (job(id)?.wish != next.wish) continue
            var result: Outcome? = null
            var problem: Exception? = CancellationException()
            val going = session.scope.launch(start = CoroutineStart.LAZY) {
                try {
                    result = work(next)
                    problem = null
                } catch (failure: Exception) { problem = failure }
            }
            current = going
            if (pausing) going.cancel()
            going.join()
            current = null
            val old = job(id)
            if (next.listens != null && old?.wish != next.wish) listener?.forget()
            // Taken off the list, and perhaps put on it again.
            if (old?.wish != next.wish) continue
            // Meanwhile the person asked for its audio.
            if (old.listens != null && next.listens == null) {
                change(id) { it.copy(step = Job.Step.WAITING, words = QUEUED) }
                continue
            }
            fun wait(words: String, change: (Job) -> Job = { it }) = change(id) { change(it.copy(step = Job.Step.WAITING, words = words, begun = 0)) }
            var error = problem
            if (error == null) {
                failures = 0
                val done = result
                change(id, keeps = false) { it.copy(step = Job.Step.DONE, words = done?.words.orEmpty(), listens = null, begun = 0) }
                // Not before the list says that it is done, or the next start would pay for the same again.
                if (files.withLock { store() } && done?.isWhole == true) library.forgetAnswers(next.desk)
                if (next.listens != null) listener?.forget()
                // The latest twenty tell enough.
                val past = now.jobs.filter { it.step == Job.Step.DONE }.dropLast(20).toSet()
                if (past.isNotEmpty()) set(now.jobs - past)
                continue
            }
            if (error is ModelClient.Interrupted && error.isStorage) {
                // The next answer could not be kept either, and would be paid for again.
                stop(error.message.orEmpty())
                return wait(error.message.orEmpty())
            }
            if (error is ModelClient.Interrupted && error.isBroken) {
                change(id) { it.copy(broken = it.broken + 1) }
                if ((job(id)?.broken ?: 0) >= 3) error = ModelClient.Failure("和模型服务的连接连续断了3次，先不再试，免得重复付费。请检查网络后重试。")
            }
            if (error is Listener.Paused && !pausing) {
                // The others need no recognizer.
                later += next.wish
                wait(error.message.orEmpty())
                continue
            }
            (interruption(error) ?: if (pausing) "已暂停，打开 Spark 时接着做" else null)?.let { words ->
                // The others stop for the same reason.
                state.value.jobs.filter { it.step == Job.Step.WAITING && it.words == QUEUED && it.id != id }.forEach { other -> change(other.id) { it.copy(words = words) } }
                return wait(words)
            }
            if (error is Gone) { change(id) { it.copy(step = Job.Step.DONE, words = "这篇已经不在资料库里") }; continue }
            if (error is Captions.Blocked) {
                // It waits with all the others that need YouTube. The rest goes on.
                later += next.wish
                wait(now.youtube?.words(session.now()) ?: message(error)) { it.copy(youtube = true) }
                continue
            }
            if (error is Delayed) {
                val first = next.delayed ?: session.now()
                if (next.isAutomatic && abs(session.now() - first) < 36 * 3600) {
                    // Captions often come some hours after the video.
                    later += next.wish
                    wait(error.reason) { it.copy(delayed = first) }
                    continue
                }
                error = if (next.isAutomatic) Wordless(false, canListen) else error.cause
            }
            if (error is Wordless && next.isAutomatic) {
                // Nobody asked for this one, and its page offers the audio.
                set(now.jobs.filter { it.id != id })
                continue
            }
            val isWordless = error is Wordless
            change(id) { it.copy(step = Job.Step.FAILED, words = message(error), isWordless = isWordless, begun = 0) }
            look(id)
            if (isWordless) continue
            failures += 1
            if (failures == 3 && now.jobs.any { it.step == Job.Step.WAITING }) return stop("连续3篇没有做成，先停下了。" + message(error))
        }
    }

    private fun stop(reason: String) {
        halt(reason)
        // An earlier wish does not count against what stopped the work now.
        wished = false
        write()
    }

    private fun step(id: String, words: String) = change(id, keeps = false) { if (it.step == Job.Step.RUNNING) it.copy(words = words) else it }

    private fun chosen() = assistant.client ?: throw ModelClient.Failure("还没有选好模型。请到「我的」里的「助手与模型」设置。")

    /** The model for a question of the person, and a way to ask it. */
    internal fun client(desk: LocalLibrary.Desk): Pair<ModelClient, Ask> = chosen().let { it to ask(desk, it) }

    private suspend fun work(job: Job): Outcome {
        if (job.review != null) return write(job, job.review)
        if (job.briefSince != null) return write(job, job.briefSince)
        val material = library.material(job.id) ?: throw Gone()
        if (job.isTranslation) return translate(job.id, material)
        val isInText = withContext(session.background) { !material.isEpisode || material.isSpoken && material.video == null && material.transcript == null && !material.hasWords }
        if (isInText) return sum(job.id, material, chosen())
        val words = words(job, material)
        val client = assistant.client ?: return Outcome("已存下文字记录。选好模型后可以整理", false)
        // The words may have brought a title. With another one every question would be new after an interruption.
        return write(job.id, words, library.material(job.id) ?: throw Gone(), client)
    }

    /** The words of an episode: from earlier, from the podcast, from YouTube, and from its audio only when the person said so. */
    private suspend fun words(job: Job, material: LocalLibrary.Material): Transcript {
        val id = job.id
        if (job.listens != null && material.audio != null) {
            // Who asks for the audio does so because the words are missing or no good.
            if (listener == null) throw ModelClient.Failure("这台设备不能在本机转写。")
            var told = 0
            val parts = listener.hear(material.audio, job.listens) { words ->
                session.work {
                    if (job(id)?.wish != job.wish) return@work
                    told += 1
                    // It gets on, and what is heard is kept, so this is no file that ends Spark.
                    if (told == 5 && (job(id)?.begun ?: 0) > 1) change(id) { it.copy(begun = 1) }
                    step(id, words)
                }
            }
            if (parts.sumOf { it.text.length } < 50) throw ModelClient.Failure("音频里没有听出文字。请核对选的语言。")
            return keep(Transcript(Transcript.parts(parts.map { Transcript.Line(it.at, it.text) }), job.listens, Transcript.Origin.HEARD), id)
        }
        library.words(id)?.let { return it }
        var refusal: Exception? = null
        if (material.transcript != null) {
            step(id, "正在读取文字稿")
            try {
                val data = load.load(material.transcript, null, null).data
                withContext(session.background) { Transcript.published(data, seconds = material.seconds) { ensureActive() } }?.let { return keep(it, id) }
            } catch (problem: Exception) {
                // The next way may work, unless there is no network at all.
                if (interruption(problem) != null || problem is Gone) throw problem
                // What was taken away does not come back.
                if ((problem as? WebLoader.Refused)?.status !in listOf(404, 410)) refusal = problem
            }
        }
        if (material.video != null) {
            val pause = now.youtube
            if (pause != null && pause.holds(session.now()) && !early) {
                // Not one request until the pause is over.
                refusal = Captions.Blocked(pause.isLimited)
            } else {
                step(id, "正在取字幕")
                val wasEarly = early && now.youtube?.holds(session.now()) == true
                early = false
                try {
                    val found = Captions(load).read(material.video)
                    answeredYouTube()
                    if (found.hasCaptions) return keep(found.words, id)
                } catch (problem: Exception) {
                    if (problem is Captions.Blocked) refused(problem, wasEarly)
                    if (interruption(problem) != null || problem is Gone) throw problem
                    refusal = problem
                }
            }
        }
        if (refusal is Captions.Blocked) throw refusal
        if (refusal != null) throw Delayed("暂时没有取到文字，稍后再试", refusal)
        val none = Wordless(material.audio != null, canListen)
        throw if (material.video == null) none else Delayed("还没有字幕，稍后再看", none)
    }

    private suspend fun keep(whole: Transcript, id: String): Transcript {
        // A file without paragraphs would be one question that no answer is long enough for, and too much for one row of a page.
        val words = withContext(session.background) { whole.inPieces() }
        val new = library.keep(words, id) ?: throw Gone()
        change(id) { it.copy(title = new.title, listens = null, delayed = null) }
        session.openLibrary()?.changed(id)
        return words
    }

    /** Asks the model, and takes the answer of an earlier attempt where there is one. A question that comes twice in one attempt wants another answer. */
    private fun ask(desk: LocalLibrary.Desk, client: ModelClient): Ask {
        val asked = Collections.synchronizedSet(HashSet<String>())
        val id = when (desk) {
            is LocalLibrary.Desk.Article -> desk.id
            is LocalLibrary.Desk.Report -> desk.id
            is LocalLibrary.Desk.Questions, LocalLibrary.Desk.Organizer -> null
        }
        return Ask { prompt, limit, seconds ->
            val question = question(prompt, client)
            if (asked.add(question)) library.answer(question, desk)?.let { return@Ask it }
            // The article may be in the trash by now, and the person may have changed or removed the model.
            if (desk is LocalLibrary.Desk.Article && !library.isKept(desk.id)) throw Gone()
            if (id != null) pay(id)
            val answer = try { client.complete(prompt, limit, seconds) } catch (problem: ModelClient.Interrupted) {
                // Nothing was sent, so nothing was paid.
                if (id != null && !problem.isBroken) change(id) { it.copy(paid = maxOf(0, it.paid - 1)) }
                throw problem
            }
            // It is paid for, whatever happens now.
            withContext(NonCancellable) {
                try { library.keepAnswer(answer, question, desk) } catch (problem: ModelClient.Interrupted) {
                    // An answer to a question of the person goes on the screen, also when there is no room for it.
                    if (id != null) throw problem
                }
            }
            if (id != null) job(id)?.let { if (it.broken > 0 || it.begun > 1) change(id) { job -> job.copy(broken = 0, begun = 1) } }
            answer
        }
    }

    /** The longest episode needs less than [MOST_QUESTIONS]. A text can be made so that every answer leaves something open. */
    private fun pay(id: String) {
        val job = job(id) ?: return
        if (job.paid >= MOST_QUESTIONS) throw ModelClient.Failure("已经问了模型${MOST_QUESTIONS}次还没有做完，停在「${job.words}」，免得多花钱。要接着做，请点重试。", isRefusal = true)
        if (job.isAutomatic && !job.isCounted) spent += session.now()
        change(id) { it.copy(paid = it.paid + 1, isCounted = it.isCounted || it.isAutomatic) }
    }

    /** Every paragraph in Chinese below its original. What was translated earlier is not sent again. */
    private suspend fun translate(id: String, material: LocalLibrary.Material): Outcome {
        val (pieces, count) = withContext(session.background) { ArticleTranslation.pieces(material.text) to untranslated(material) }
        if (count == 0) return Outcome("没有要翻译的段落", true)
        val ask = onMain(ask(LocalLibrary.Desk.Article(id), chosen()))
        val places = pieces.indices.filter { pieces[it].wants }
        if (isTooLong(places.map { pieces[it].source })) throw ModelClient.Failure("这篇太长，不翻译。")
        step(id, "正在翻译${places.size}段")
        val language = Transcript.language(material.text)
        val name = if (language.startsWith("en")) "英文" else SpeechScript.languageName(language)
        // A paragraph that is longer than any answer is not translated.
        val texts = places.map { place -> pieces[place].source.let { if (it.length > 12_000) "[-]" else it } }
        val (found, problem) = withContext(session.background) { SpeechScript.translated(texts, name, ArticleTranslation.BATCH, { ArticleTranslation.prompt(it, name) }, ask) }
        currentCoroutineContext().ensureActive()
        val desk = LocalLibrary.Desk.Article(id)
        val isRepair = pieces.any { it.isTranslated }
        val translations = withContext(session.background) {
            found.entries.mapNotNull { (number, text) ->
                val piece = pieces[places.getOrNull(number - 1) ?: return@mapNotNull null]
                ArticleTranslation.usable(text, piece, isRepair)?.let { piece.marker + piece.source to it }
            }.toMap()
        }
        if (translations.isEmpty()) {
            // After an interruption the next try goes on behind these answers. Without one they would only come again.
            if (problem == null) library.forgetAnswers(desk)
            problem?.let { throw it }
            // The article has its translation. What the model leaves open is no reason for an error.
            if (isRepair) return Outcome("其余译文都在，有${places.size}段模型没有译出", true)
            throw ModelClient.Failure("模型给的译文不能用，没有写进文章。可以换一个模型再试。")
        }
        // What is there is worth keeping. Another try asks for the rest only, because it finds these in the text.
        val (placed, missing) = library.translate(id, translations) ?: throw Gone()
        library.forgetAnswers(desk)
        if (placed == 0) throw ModelClient.Failure("翻译时正文改过了，译文没有写进去。请重试。")
        look(id)
        session.openLibrary()?.changed(id)
        if (problem != null && missing > 0) throw ModelClient.Failure("已配上${placed}段译文，还缺${missing}段：" + message(problem) + "重试只补缺的部分。")
        return Outcome("已配上中文译文" + if (missing == 0) "" else "，有${missing}段模型没有译出", true)
    }

    // The brief of the day

    /** What is to be said about the brief of today while there is none. */
    sealed interface BriefStatus {
        data object Writing : BriefStatus
        /** Why it goes on later. */
        data class Waiting(val why: String) : BriefStatus
        /** Why it was not written. */
        data class Failed(val why: String) : BriefStatus
        data object NeedsModel : BriefStatus
    }

    /** Null when it is there, when nothing is new, or when the person wants none. */
    fun briefStatus(work: State, choice: Assistant.State): BriefStatus? {
        if (!choice.writesBriefs) return null
        // Why yesterday's was not written says nothing about today.
        val brief = work.jobs.lastOrNull { it.isBrief && it.step != Job.Step.DONE && !(it.step == Job.Step.FAILED && it.changed < PhoneBrief.day(session.now())) }
        if (brief != null) return when (brief.step) {
            Job.Step.RUNNING -> BriefStatus.Writing
            Job.Step.WAITING -> if (brief.words == QUEUED && work.halt == null) BriefStatus.Writing else BriefStatus.Waiting(work.halt ?: brief.words)
            else -> BriefStatus.Failed(brief.words)
        }
        return if (choice.briefChoice == null) BriefStatus.NeedsModel else null
    }

    internal suspend fun isBriefDue(): Boolean {
        assistant.reload()
        val choice = assistant.state.value
        if (!choice.writesBriefs || choice.briefChoice == null || !open()) return false
        val now = session.now()
        // A clock that was wrong must not keep it away for ever.
        return briefed?.let { it < PhoneBrief.day(now) || it > now + 86_400 } ?: true
    }

    /** Whether the person can have the brief of today written once more. */
    fun canRewriteBrief(work: State, choice: Assistant.State) = choice.writesBriefs && choice.briefChoice != null && work.jobs.none { it.isBrief && it.isOpen }

    /**
     * [again]: the person asked for it, so one that is there already does not count. It covers the same days, and the earlier one stays in the library.
     * False when nothing was begun.
     */
    internal suspend fun startBrief(again: Boolean = false): Boolean {
        suspend fun isWanted() = if (again) open() && canRewriteBrief(now, assistant.state.value) else isBriefDue()
        val local = session.openLibrary() ?: return false
        if (!isWanted()) return false
        // One that never got done leaves its days to the next, also when it was taken off the list.
        var last = owed ?: briefed
        if (again && owed == null && !isBriefDue()) last = covered
        val since = PhoneBrief.since(last, session.now())
        val there = local.guests?.snapshot()
        val states = local.store.freshStates()
        try {
            if (!again && library.hasBrief(PhoneBrief.day(session.now()), states, there)) return false
            if (library.news(since, states, there).isEmpty()) return false
        } catch (_: LocalLibrary.Problem) { return false }
        // Another call may have been quicker.
        if (!isWanted()) return false
        now.jobs.filter { it.isBrief && it.step != Job.Step.DONE }.forEach { remove(it.id) }
        val begun = session.now()
        briefed = begun
        owed = since
        covered = since
        add(Job(PhoneBrief.newId(), PhoneBrief.title(begun), briefSince = since))
        // By itself it does not start again what was stopped. At the person's word it does, as every wish.
        if (again) wish()
        resume()
        return true
    }

    private suspend fun dropBrief() {
        if (!open()) return
        now.jobs.filter { it.isBrief && it.isOpen }.forEach { remove(it.id) }
    }

    /** What a brief is asked of, gathered once for all of its attempts. */
    @Serializable
    private class BriefDraft(val material: PhoneBrief.Material, val sources: List<BriefSource>, val accounts: Set<String>, /** So much was new. */ val total: Int)

    @Serializable
    private class BriefSource(val line: String, /** Null for what lies only on a service. */ val id: String? = null)

    private suspend fun briefDraft(since: Long, id: String, ask: Ask): BriefDraft {
        val local = session.openLibrary() ?: throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        val interests = local.interests(session.now())
        val states = local.store.freshStates()
        val there = local.guests?.snapshot()
        // What came after it was begun belongs to the next one.
        val end = briefed ?: session.now()
        val news = library.news(since, states, there).filter { it.moment <= end }
        var chosen = PhoneBrief.choose(news, interests, PhoneBrief.TITLED)
        if (chosen.size > PhoneBrief.MANY) {
            step(id, "正在看${chosen.size}篇的标题")
            chosen = PhoneBrief.kept(chosen, ask.ask(PhoneBrief.skimming(chosen, interests, end), 1000, 300))
        }
        val items = withContext(session.background) {
            chosen.take(PhoneBrief.MOST).mapNotNull { one -> one.words()?.let { one to it } }
        }
        if (items.isEmpty()) throw ReviewDesk.Nothing("没有新的内容，今天不写简报。")
        // Now, because an article or the service may be gone when the answer comes.
        var accounts = interests.accounts + library.accounts(items.filter { !it.first.key.isAway }.map { it.first.key.id }, states)
        val service = local.guests?.service
        if (service != null && items.any { it.first.key.isAway }) accounts = accounts + service.store.identity.file
        val earlier = library.earlierBriefs(PhoneBrief.day(end), items.filter { !it.first.key.isAway }.map { it.first.key.id }, accounts)
        return BriefDraft(PhoneBrief.material(items, interests, earlier, end), items.map { (one) -> BriefSource(PhoneBrief.line(one), one.key.id.takeIf { !one.key.isAway }) }, accounts, news.size)
    }

    private suspend fun write(job: Job, briefSince: Long): Outcome {
        val id = job.id
        val desk = job.desk
        var written = library.entry(id)
        if (written == null) {
            val client = assistant.briefClient ?: throw ModelClient.Failure("还没有给今日简报选模型。请到「我的」里的「助手与模型」设置。")
            step(id, "正在挑选最近的内容")
            val draft = ReviewDesk.Keeper(library, desk).get<BriefDraft>("material") { briefDraft(briefSince, id, ask(desk, client)) }
            val count = draft.sources.size
            step(id, "正在用${count}篇写简报")
            val pick = if (count <= PhoneBrief.FEW) null else PhoneBrief.picked(ask(desk, client).ask(PhoneBrief.picking(draft.material), 3000, 600), count)
            if (count > PhoneBrief.FEW) step(id, "正在细读选中的内容并写简报")
            val prompt = PhoneBrief.writing(draft.material, pick)
            val answer = ask(desk, client).ask(prompt, 6000, 600)
            val read = PhoneBrief.read(answer, count)
            if (read == null) {
                // Another try has to ask again.
                library.forgetAnswer(question(prompt, client), desk)
                throw ModelClient.Failure("模型写的简报没有标明出处，没有存下。请重试，或换一个模型。")
            }
            val allowed = PhoneBrief.sources(read.lead).filter { it in 1..read.used.size }.toSet()
            var (card, others) = PhoneBrief.cardLead(read.lead, allowed)
            if (!SOURCED.containsMatchIn(card) || PhoneBrief.fit(read.lead).second.isNotEmpty() && PhoneBrief.width(card) < PhoneBrief.SPARSE) {
                step(id, "正在把开头改短")
                // The brief itself is there and paid for, so nothing that goes wrong here may keep it away.
                val short = try { ask(desk, client).ask(PhoneBrief.shorter(read.lead), 500, 300) } catch (problem: Exception) {
                    if (problem is CancellationException) throw problem
                    ""
                }
                val (again, rest) = PhoneBrief.cardLead(PhoneBrief.cited(PhoneBrief.tight(short).replace("\n", ""), read.used.size), allowed)
                if (rest.isEmpty() && SOURCED.containsMatchIn(again)) {
                    card = again
                    others = ""
                } else if (!SOURCED.containsMatchIn(card)) {
                    // Whatever the model does, the card is not left without its words or its source.
                    card = PhoneBrief.sourcedExcerpt(read.lead, allowed)
                    others = read.lead
                }
            }
            currentCoroutineContext().ensureActive()
            if (job(id)?.wish != job.wish) throw Gone()
            val sources = read.used.map { draft.sources[it - 1] }
            val list = "## 出处\n\n" + sources.withIndex().joinToString("\n") { (place, one) -> "${place + 1}. " + one.line }
            val facts = "- 生成时间：${Review.stamp(session.now(), client.choice.model)}\n- 看了 $count 篇新内容" + if (draft.total > count) "，一共有 ${draft.total} 篇" else ""
            val body = listOf(card, others, read.rest, list, facts).filter { it.isNotEmpty() }.joinToString("\n\n", transform = EpisodePrompt::contained)
            written = library.report(id, job.title, body, card, client.choice.title, sources.mapNotNull { it.id }, draft.accounts, PhoneBrief.CATEGORY, PhoneBrief.SOURCE)
        }
        owed = null
        write()
        change(id, keeps = false) { it.copy(title = written.title) }
        session.openLibrary()?.changed(id)
        return Outcome("已写好", true)
    }

    private suspend fun write(job: Job, review: Review): Outcome {
        val id = job.id
        val desk = job.desk
        var written = library.entry(id)
        if (written == null) {
            val client = chosen()
            val ask = ask(desk, client)
            val keep = ReviewDesk.Keeper(library, desk)
            step(id, "正在读资料库")
            val states = states()
            val texts = library.texts()
            val begun = keep.get<Long>("begun") { session.now() }
            val asking = onMain(ask)
            val here = currentCoroutineContext()[kotlin.coroutines.ContinuationInterceptor]!!
            val draft = try {
                keep.get<ReviewDesk.Draft>("draft") {
                    withContext(session.background) { ReviewDesk(review, begun, texts, states).draft(asking, keep) { words -> withContext(here) { step(id, words) } } }
                }
            } catch (nothing: ReviewDesk.Nothing) {
                library.forgetAnswers(desk)
                throw nothing
            }
            // Now, because an article may be gone when the answer comes.
            val accounts = keep.accounts(draft.sources + draft.seen, states)
            step(id, "正在用${draft.sources.size}篇写复盘")
            val answer = ask.ask(draft.prompt, 8000, 1200)
            val (title, text) = if (review.kind == Review.Kind.CLAIMS) "" to answer else ReviewPrompt.splitTitle(answer)
            if (text.isBlank()) {
                // Another try has to ask again.
                library.forgetAnswer(question(draft.prompt, client), desk)
                throw ModelClient.Failure("模型没有写出内容，请重试。")
            }
            currentCoroutineContext().ensureActive()
            // The person may have taken it off the list during the last answer.
            if (job(id)?.wish != job.wish) throw Gone()
            val facts = listOfNotNull("生成时间：" + Review.stamp(session.now(), client.choice.model), draft.titled?.takeIf { title.isNotEmpty() }) + draft.facts
            val body = listOf(facts.joinToString("\n") { "- $it" }, draft.lead, text.trim(), "## 出处\n\n" + draft.names.joinToString("\n") { "- $it" }).joinToString("\n\n", transform = EpisodePrompt::contained)
            written = library.report(id, if (title.isEmpty()) draft.title else draft.prefix + title, body, draft.lead, client.choice.title, draft.sources, accounts)
        }
        change(id, keeps = false) { it.copy(title = written.title) }
        session.openLibrary()?.changed(id)
        return Outcome("已写好", true)
    }

    private suspend fun write(id: String, whole: Transcript, material: LocalLibrary.Material, client: ModelClient): Outcome {
        // Stored before that was cut.
        val words = withContext(session.background) { whole.inPieces() }
        val desk = LocalLibrary.Desk.Article(id)
        val ask = ask(desk, client)
        val heading = withoutTags(if (words.title.isNotEmpty() && material.title.startsWith("http")) words.title else material.title)
        // Both stand in every question. With others the answers that are paid for would not fit any more.
        val kept = question("kept " + fingerprint(json.encodeToString(words).toByteArray()), client)
        val before = library.answer(kept, desk)?.let { decodeOrNull<Kept>(it) }
        val title = before?.title ?: heading
        var failure: Exception? = null
        val seconds = if (material.seconds > 0) material.seconds else words.seconds
        // A short one is read as fast as its summary.
        val isShort = material.isSubscribed && seconds in 1..180
        var summary = EpisodePrompt.Summary()
        if (!isShort) {
            step(id, "正在写小结")
            summary = EpisodePrompt.parse(ask.ask(withContext(session.background) { EpisodePrompt.episode(title, seconds, words.parts) }, 8000, 600))
        }
        val isTooLong = isTooLong(words.parts.map { it.text })
        var speakers = words.named
        // Every two hundred paragraphs are a question. A file with thousands of tiny ones is broken.
        if (before != null) speakers = before.found
        else if (speakers == null && !isShort && !isTooLong && words.parts.size <= 4000) {
            step(id, "正在分辨发言人")
            val about = words.about.ifEmpty { withContext(session.background) { ArticleText.plain(material.text.take(20_000)) } }
            try { speakers = SpeakerLabels.label(title, words.parts.map { it.text }, about, if (material.isSubscribed) material.source else words.show, material.isSubscribed, ask) } catch (problem: Exception) {
                if (SpeechScript.isEnd(problem) || interruption(problem) != null) throw problem
                // The names stand in every question about the text, so they come first. The second time it goes on without them.
                val nameless = question("nameless", client)
                if (library.answer(nameless, desk) == null) {
                    library.keepAnswer("1", nameless, desk)
                    failure = problem
                }
            }
        }
        if (before == null && failure == null) library.keepAnswer(json.encodeToString(Kept(title, speakers?.isConversation, speakers?.speakers)), kept, desk)
        step(id, "正在写整理稿")
        var script: SpeechScript.Result? = null
        val asking = onMain(ask)
        if (failure != null) { if (material.writer != null) throw failure }
        else if (!isTooLong) try {
            script = withContext(session.background) { SpeechScript.generate(title, words.parts, words.language, speakers, asking) }
        } catch (problem: Exception) {
            // An answer that was no use must not come again. The others are paid for and stay.
            if (problem is SpeechScript.Failure) problem.prompts.forEach { library.forgetAnswer(question(it, client), desk) }
            // The summary is worth keeping without it, but not in the place of a whole one.
            if (SpeechScript.isEnd(problem) || interruption(problem) != null || isShort || material.writer != null) throw problem
            failure = problem
        }
        if (script == null && isShort) throw ModelClient.Failure("整理稿没有写成，请重试。")
        val source = if (words.origin == Transcript.Origin.HEARD) "本机转写的文字" else words.origin.title
        val parts = mutableListOf<String>()
        if (!isShort) parts += summary(summary, material.video, client, source, words.parts.sumOf { it.text.length + 1 })
        if (script != null) {
            val names = if (speakers?.isConversation == true && words.named == null) "，发言人是根据上下文推测的" else ""
            parts += "## 整理稿\n\n*由 ${client.choice.model} 根据${source}整理$names，可能有改写或翻译误差。*\n\n" + EpisodePrompt.contained(script.text.trim())
        }
        put(id, parts.joinToString("\n\n"), summary, client)
        // What was answered stays, so another try asks only for the rest.
        if (failure != null) throw ModelClient.Failure("已写好小结。整理稿没有写成：" + message(failure))
        script?.problem?.let { throw ModelClient.Failure("已写好小结和整理稿，译文没有写全：" + message(it) + "重试只补缺的部分。") }
        return Outcome(if (isTooLong) "文字太长，只写了小结" else if (isShort) "已写好整理稿" else "已写好小结和整理稿", true)
    }

    /** The list and the choice belong to the main thread, and the texts are worked on elsewhere. */
    private suspend fun onMain(ask: Ask): Ask {
        val here = currentCoroutineContext()[kotlin.coroutines.ContinuationInterceptor]!!
        return Ask { prompt, limit, seconds -> withContext(here) { ask.ask(prompt, limit, seconds) } }
    }

    private fun summary(summary: EpisodePrompt.Summary, video: String?, client: ModelClient, source: String, count: Int, heading: String = "小结", most: Int = EpisodePrompt.MOST): String {
        // Nothing after that was sent.
        val part = if (count > most) "的前${maxOf(1, most * 100L / count)}%" else ""
        return listOf(
            "## $heading",
            if (summary.tldr.isEmpty()) "" else "**${EpisodePrompt.contained(summary.tldr)}**",
            if (summary.guests.isEmpty()) "" else "嘉宾：" + summary.guests.joinToString("、"),
            if (summary.topics.isEmpty()) "" else "话题：" + summary.topics.joinToString("、"),
            EpisodePrompt.contained(EpisodePrompt.linked(summary.body, video)),
            "*由 ${client.choice.model} 根据$source${part}写成，可能有误。*",
        ).filter { it.isNotEmpty() }.joinToString("\n\n")
    }

    /** An article, or an episode whose words stand in the article itself. */
    private suspend fun sum(id: String, material: LocalLibrary.Material, client: ModelClient): Outcome {
        if (!material.isWorkable) throw ModelClient.Failure("正文太短，不用写小结。")
        val ask = ask(LocalLibrary.Desk.Article(id), client)
        step(id, if (material.isPaper) "正在写导读" else "正在写小结")
        if (material.isPaper) {
            val text = withContext(session.background) { ArticleText.plain(Paper.beforeReferences(ArticleTranslation.original(material.text))) }
            val guide = EpisodePrompt.parsePaper(ask.ask(EpisodePrompt.paper(material.source, material.title, text.firstPoints(Paper.MOST), usedTags(id, client)), 4000, 600))
            put(id, summary(guide.copy(topics = emptyList()), null, client, "原文", text.length, "导读", Paper.MOST), guide, client)
            return Outcome("已写好导读", true)
        }
        if (!material.isEpisode) {
            val text = withContext(session.background) { ArticleText.plain(ArticleTranslation.original(material.text).firstPoints(2 * EpisodePrompt.MOST)) }
            val summary = EpisodePrompt.parseArticle(ask.ask(EpisodePrompt.article(material.source, material.title, text, usedTags(id, client)), 4000, 600))
            put(id, summary(summary.copy(topics = emptyList()), null, client, "原文", material.text.length), summary, client)
            return Outcome("已写好小结", true)
        }
        val paragraphs = SpeechScript.paragraphs(material.text)
        val summary = EpisodePrompt.parse(ask.ask(EpisodePrompt.episode(material.title, material.seconds, paragraphs.map { Transcript.Part(0.0, it) }), 8000, 600))
        var translations = emptyMap<String, String>()
        var problem: Exception? = null
        var missing = 0
        val language = Transcript.language(material.text)
        if (!language.startsWith("zh") && (material.writer == null || job(id)?.lacksTranslation == true) && !isTooLong(paragraphs)) {
            step(id, "正在翻译文字稿")
            // Pictures and rules look like the cues of a stage, which are not translated. Nor is a paragraph that is longer than any answer.
            val texts = paragraphs.map { if (it.length > 12_000 || it.startsWith("![") || it.startsWith("---") || it.startsWith("```")) "[-]" else it }
            val asking = onMain(ask)
            val found = withContext(session.background) { SpeechScript.translated(texts, SpeechScript.languageName(language), ask = asking) }
            problem = found.second
            missing = texts.withIndex().count { (place, text) -> place + 1 !in found.first && !TranslationRule.isStageCue(text) }
            translations = found.first.entries.associate { paragraphs[it.key - 1] to EpisodePrompt.contained(it.value) }
        }
        val made = summary(summary, null, client, "原文", material.text.length)
        // Where some are missing the text stays as it is, so that the same questions find the answers that are paid for.
        put(id, made, summary, client, if (problem == null) translations else emptyMap())
        change(id) { it.copy(lacksTranslation = problem != null) }
        if (problem != null) throw ModelClient.Failure("已写好小结，译文没有写全：" + message(problem) + "重试只补缺的部分。")
        return Outcome(if (translations.isEmpty()) "已写好小结" + if (missing == 0) "" else "，模型给的译文不能用，没有配上"
                       else "已写好小结，文字稿配了译文" + if (missing == 0) "" else "，有${missing}段模型没有译出", true)
    }

    /** What an attempt decided once for all of its questions. */
    @Serializable
    private class Kept(val title: String, val isConversation: Boolean? = null, val speakers: List<String>? = null) {
        val found get() = if (isConversation == null || speakers == null) null else SpeakerLabels.Found(isConversation, speakers)
    }

    private suspend fun put(id: String, made: String, summary: EpisodePrompt.Summary, client: ModelClient, translations: Map<String, String> = emptyMap()) {
        currentCoroutineContext().ensureActive()
        library.finish(id, made, summary.tldr, client.choice.title, translations) ?: throw Gone()
        // An episode has up to six, as in Spark 1.0. An answer without any takes nothing away.
        val tags = ArticleTags.found(summary.topics, 6)
        if (tags.isNotEmpty()) session.openLibrary()?.let { local -> ShelfItem.Key(ResourceKind.DOC, id).let { key -> local.store.change(key) { it.tagging { giving(tags) } }; local.pages[key]?.refresh() } }
        look(id)
        session.openLibrary()?.changed(id)
    }

    /** The tags that the question about this article names. They stay the same until it is done, or another try would be another question and cost again. */
    private suspend fun usedTags(id: String, client: ModelClient): List<String> {
        val desk = LocalLibrary.Desk.Article(id)
        val place = question("tags", client)
        library.answer(place, desk)?.let { decodeOrNull<List<String>>(it) }?.let { return it }
        val used = ownTags().take(EpisodePrompt.USED_TAGS)
        library.keepAnswer(json.encodeToString(used), place, desk)
        return used
    }

    /** Those that came from no account. Others go to no model with an article that has nothing to do with them. */
    internal suspend fun ownTags(): List<String> {
        val own = library.all().filter { it.origin == null }.map { it.id }.toSet()
        val records = session.openLibrary()?.store?.all.orEmpty().filterKeys { it.kind == ResourceKind.DOC && it.id in own }.values
        return Topics.ranked(records.map { record -> record.tags - record.tagged?.sources.orEmpty().keys }).map { it.name }
    }

    /** The words of an episode, for its page. */
    suspend fun words(id: String): Transcript? = try { library.words(id) } catch (_: LocalLibrary.Problem) { null }

    companion object {
        private const val QUEUED = "排队中"
        private const val MOST_QUESTIONS = 400
        private const val MOST_AUTOMATIC = 30
        private val SOURCED = Regex("\\[\\d+\\]")
        private val TAGS = Regex("(?:\\s+#[^\\s#\\d][^\\s#]*)+\\s*$")

        private fun withoutTags(title: String) = title.replace(TAGS, "").trim().ifEmpty { title }

        /** About twelve hours of talk. A whole text costs a question for every few pages, and nobody asked what a broken file would cost. */
        private fun isTooLong(texts: List<String>) = texts.sumOf { it.length + 1 } > 600_000

        /** Spark 1.0 leaves out what is hardly longer than a title. */
        private fun untranslated(material: LocalLibrary.Material) =
            if (!material.isEpisode && material.text.length >= 200 && !Transcript.language(material.text).startsWith("zh")) ArticleTranslation.missing(material.text) else 0

        internal fun question(prompt: String, client: ModelClient) = fingerprint((client.choice.title + client.choice.base + "\n" + prompt).toByteArray())

        /** Why the work waits, for everything that is no failure. */
        internal fun interruption(problem: Exception): String? = when {
            problem is ModelClient.Interrupted -> problem.message
            problem is LocalLibrary.Problem && problem.kind != LocalLibrary.Problem.Kind.MISSING -> problem.words
            problem is CancellationException -> "已停下，打开 Spark 时接着做"
            problem is Listener.Paused -> problem.message
            problem is PageReader.Offline -> "没有网络，连上后接着做"
            else -> null
        }

        internal fun message(problem: Exception): String = when (problem) {
            is FeedSource.Failure, is IOException -> FeedSource.message(problem)
            is ModelClient.Failure, is SpeechScript.Failure, is Listener.Refused, is Wordless, is Captions.Blocked, is LocalLibrary.Problem, is ReviewDesk.Nothing -> problem.message.orEmpty()
            else -> "没有做成，请重试。"
        }
    }
}
