package dev.sparkcloud.spark2.core

import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * Brings what a person did on this phone to the service, and what they did elsewhere to this phone.
 *
 * Every article is settled by itself: read what the service has, join both sides, then send only what is missing.
 * A side that did not change since they last agreed gives way. Where both changed, both are kept.
 */
class ReadingSync internal constructor(private val connection: Connection) {
    /** Milliseconds from a change to its sending, and from a failure to the next try. */
    internal class Pauses(val change: Long = 1_500, val place: Long = 4_000, val retry: Long = 60_000, val watch: Long = 30_000)

    internal var pauses = Pauses()
    private val store get() = connection.store
    private val scope get() = connection.session.scope
    private val _problem = MutableStateFlow<String?>(null)
    /** Why something is still waiting, when it is more than a missing network. */
    val problem: StateFlow<String?> = _problem.asStateFlow()
    private var timer: Job? = null
    /** Changed a moment ago. More may come. */
    private val fresh = mutableSetOf<ShelfItem.Key>()
    private val running = mutableSetOf<ShelfItem.Key>()
    private val again = mutableSetOf<ShelfItem.Key>()
    private val leaving = mutableSetOf<ShelfItem.Key>()
    /** Gone, or refused for a reason that asking again does not change. They wait until the app comes back to the front. */
    private val skipped = mutableSetOf<ShelfItem.Key>()
    private var retry: Job? = null
    internal val busy get() = isDraining || running.isNotEmpty()
    private var isDraining = false
    private var drainsAgain = false
    /** The service did not answer the last time. */
    internal var isCutOff = false
        private set
    private var countsChanged = false
    /** Articles in a row that did not get through. */
    private var misses = 0
    /** The service refuses everything for now. */
    private var isOverloaded = false
    /** How often in a row it refused for now. */
    private var refusals = 0
    /** Articles of this person that were found to be no reports. */
    internal val own = mutableSetOf<ShelfItem.Key>()

    /** Whether this service and this person can sync at all. */
    val isPossible get() = !connection.isLocal && connection.info.mayWrite && connection.info.continuity.hasPersonal
    val isOn get() = !connection.ended && isPossible && store.syncs.value == true
    /** There are notes that were written with another service, so the person decides. */
    val asks get() = isPossible && store.syncs.value == null && store.problem.value == null
    /** Articles with something that the service has yet to hear of. */
    val waiting get() = store.all.values.count { it.waits }

    internal fun start() {
        if (connection.isLocal) return
        store.changed = ::touched
        if (asks && store.noted == 0 && waiting == 0) store.setSyncs(true)
        scope.launch { drain() }
    }

    internal fun stop() {
        store.changed = null
        timer?.cancel()
        retry?.cancel()
    }

    fun turn(on: Boolean) {
        store.setSyncs(on)
        _problem.value = null
        if (on) scope.launch { drain() }
    }

    private fun touched(key: ShelfItem.Key) {
        if (!isOn || !store.record(key).waits) return
        fresh += key
        timer?.cancel()
        timer = scope.launch {
            // Many articles can change at once, and go to the service one after the other.
            delay(pauses.change)
            fresh.clear()
            // What once began is not stopped by the next change.
            scope.launch { drain() }
        }
    }

    /** Everything that waits, such as after a time without a network. */
    internal suspend fun drain() {
        if (isDraining) { drainsAgain = true; return }
        isDraining = true
        try {
            do {
                drainsAgain = false
                pass()
            } while (drainsAgain && isOn && !isCutOff)
        } finally {
            isDraining = false
            rest()
        }
    }

    private suspend fun pass() {
        for (key in store.all.filter { it.value.waits && it.key !in skipped }.keys.sortedBy { it.name }) {
            if (!isOn) return
            // It goes together with what else the person does there.
            if (key in fresh) continue
            settle(key)
            // Without a network the others would only wait as well.
            if (isCutOff && !stillAnswers()) return
        }
        sendPlaces()
    }

    private fun quiet(key: ShelfItem.Key) = ReaderPage(connection.listed(ShelfItem(key.kind, key.id, "", 0, 0)), connection)

    /** Where the person read on without a network. A device that read later wins, as it does when the article is opened. */
    private suspend fun sendPlaces() {
        for ((key, _) in store.all.entries.filter { it.value.unsent && it.key !in skipped }.sortedByDescending { it.value.moved ?: 0 }.take(10).map { it.toPair() }) {
            if (!isOn || isCutOff && !stillAnswers()) return
            connection.pages[key]?.takeIf { it.state.value.document != null }?.let { it.report(); continue }
            val page = quiet(key)
            page.read()
            if (page.state.value.document != null) {
                // An edit may have left no place to speak of.
                if (page.place == null) store.change(key, shows = false) { it.copy(unsent = false) }
                page.report()
                settle(key, page, leaving = true)
            } else isUnreadable(page, key)
        }
    }

    /** [leaving] also files the places of the other drafts. */
    internal suspend fun settle(key: ShelfItem.Key, on: ReaderPage? = null, leaving: Boolean = false) {
        if (!isOn) return
        if (leaving) this.leaving += key
        if (!running.add(key)) {
            again += key
            // The app may sleep as soon as this returns.
            while (leaving && isOn && key in running) delay(20)
            return
        }
        // A screen that closes meanwhile must not end it, because others count on it.
        scope.launch {
            try {
                do {
                    again -= key
                    val isDone = round(key, on, this@ReadingSync.leaving.remove(key))
                } while (isDone && key in again && isOn)
            } finally {
                running -= key
                rest()
            }
        }.join()
    }

    /** Shows what another device changes in an article while it stays on the screen. Ends with the task that called it. */
    suspend fun watch(page: ReaderPage) {
        while (isPossible) {
            delay(pauses.watch)
            glance(page)
        }
    }

    /** Reads only the notes and choices. A new text would move the lines under the reader, so it waits until the article is opened again. */
    internal suspend fun glance(page: ReaderPage) {
        val key = page.item.key
        val document = page.state.value.document ?: return
        fun isBusy() = page.writing > 0 || !isOn || key in skipped || key in fresh || key in running
        // Words on the way go through [settle], which reads the other side as well.
        if (isBusy()) return
        val known = store.record(key)
        val generation = store.mark
        try {
            val state = connection.client.personal(key)
            if (generation != store.mark) return
            // [settle] may have come and gone meanwhile. Then this answer is older than what is known, and would bring back what the person changed.
            val now = store.record(key)
            if (isBusy() || now.version != known.version || now.restored != known.restored || state.version == known.version && state.restored == known.restored ||
                page.state.value.document?.rev != document.rev || (state.rev ?: document.rev) != document.rev || !page.join(state)) return
            if (store.record(key).waits) settle(key, page)
        } catch (problem: ReadingProblem) {
            // Nothing waits, so the next look is early enough.
            if (!problem.isPassing) failed(problem, page)
        }
    }

    /** Counts again once nothing is under way, and not after each of many articles. */
    private fun rest() {
        if (running.isNotEmpty() || isDraining || !countsChanged || connection.ended) return
        countsChanged = false
        if (connection.hasLists && connection.facets.state.value.value != null) scope.launch { connection.facets.load() }
    }

    private suspend fun round(key: ShelfItem.Key, shown: ReaderPage?, leaving: Boolean): Boolean {
        // Nobody looks at a page that is not open, so it does not join the others.
        val page = shown ?: connection.pages[key] ?: quiet(key)
        repeat(3) { attempt ->
            if (page.state.value.document == null || attempt > 0) page.read()
            if (!isOn) return false
            val document = page.state.value.document
            if (document == null || attempt > 0 && page.failure != null) {
                isUnreadable(page, key)
                return false
            }
            try {
                val state = connection.client.personal(key)
                if (!isOn) return false
                // The places of the marks belong to the present text, not to the one that is open here.
                if (page.state.value.document?.rev != document.rev || (state.rev ?: document.rev) != document.rev || !page.join(state)) return@repeat
                isCutOff = false
                misses = 0
                skipped -= key
                if (skipped.isEmpty()) _problem.value = null
                // What it says about the limit stays.
                send(page, document, state.version, leaving)
                refusals = 0
                return true
            } catch (problem: ReadingProblem) {
                // The article or another device moved on. Read both again.
                if (problem.isRefusal(409)) return@repeat
                failed(problem, page)
                return false
            }
        }
        later()
        return false
    }

    /** After one article did not get through: whether the service is there for the others. */
    internal suspend fun stillAnswers(): Boolean {
        // Several in a row are not about one article any more, and neither is a full disk.
        if (misses >= 3 || isOverloaded) return false
        try { connection.client.status() } catch (_: ReadingProblem) { return false }
        isCutOff = false
        return true
    }

    private fun isUnreadable(page: ReaderPage, key: ShelfItem.Key) {
        val failure = page.failure
        if (failure != null && !failure.isPassing) skipped += key else {
            if (failure != null) cutOff(failure)
            later()
        }
    }

    private suspend fun send(page: ReaderPage, document: ReaderDocument, base: Int, leaving: Boolean) {
        val key = page.item.key
        var version = base
        val patch = page.choices(leaving)
        if (!patch.isEmpty) {
            page.trying(patch)
            version = connection.writer.patch(patch, key, document.rev, version)
            if (connection.ended) return
            if (patch.flags.isNotEmpty()) countsChanged = true
            page.arrived(patch, version)
        }
        if (!connection.info.continuity.hasExactMarks) return
        var steps = page.steps()
        var size = 100
        while (steps.isNotEmpty()) {
            if (!isOn || page.state.value.document?.rev != document.rev) return
            // Taken away since these were prepared, and never sent.
            val left = store.record(key).highlights.map { it.id }.toSet()
            steps = steps.filter { it !is Step.Mark || it.id in left }
            if (steps.isEmpty()) return
            // What was taken away goes first and by itself, because it makes room for the rest.
            val part = steps.take(size).takeWhile { it is Step.Remove == steps[0] is Step.Remove }
            page.trying(part)
            try {
                version = connection.writer.patch(patch(part), key, document.rev, version)
            } catch (problem: ReadingProblem) {
                val isLimit = problem.isRefusal(413) && problem.reason != "storage_limit"
                if (!problem.isRefusal(400) && !isLimit) throw problem
                // One of them does not fit, and the service takes all or none.
                if (part.size > 1) { size = if (isLimit) maxOf(1, part.size / 2) else 1; continue }
                page.refuse(part)
                steps = steps.drop(1)
                if (isLimit) {
                    // No other new one fits either. Words for those that are there may.
                    if (part[0] is Step.Mark) {
                        page.refuse(steps.filterIsInstance<Step.Mark>())
                        steps = steps.filter { it !is Step.Mark }
                    }
                    _problem.value = "一篇最多同步500条划线，多出的只留在这台设备上。"
                }
                continue
            }
            if (connection.ended) return
            countsChanged = true
            page.arrived(part, version)
            steps = steps.drop(part.size)
        }
    }

    internal suspend fun failed(problem: ReadingProblem, page: ReaderPage) {
        when {
            connection.ended -> Unit
            problem.isPassing -> { cutOff(problem); later() }
            problem.endsSession -> connection.session.check(problem, connection)
            problem.isRefusal(404) -> { skipped += page.item.key; page.failed(problem) }
            else -> { skipped += page.item.key; _problem.value = "有些笔记或进度还没有同步。" + MobileSession.message(problem) }
        }
    }

    private fun cutOff(problem: ReadingProblem) {
        isCutOff = true
        misses += 1
        isOverloaded = problem.isRefusal(429, 503, 507)
        if (problem.kind == ReadingProblem.Kind.REFUSED) refusals += 1
    }

    private fun later() {
        if (connection.ended || retry?.isActive == true || store.all.none { (it.value.waits || it.value.unsent) && it.key !in skipped }) return
        retry = scope.launch {
            // A service that has trouble gets more and more time.
            delay(pauses.retry * minOf(60L, 1L shl minOf(refusals, 6)))
            retry = null
            isCutOff = false
            misses = 0
            drain()
        }
    }

    /** Back in front, where the network may have returned. */
    internal suspend fun resume() {
        retry?.cancel()
        retry = null
        isCutOff = false
        misses = 0
        skipped.clear()
        drain()
    }
}
