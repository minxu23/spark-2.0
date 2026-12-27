package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.LocalLibrary.Brought
import dev.sparkcloud.spark2.core.LocalLibrary.Entry
import dev.sparkcloud.spark2.core.LocalLibrary.Problem
import java.io.File
import java.io.IOException
import java.util.Base64
import java.util.UUID
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/**
 * Keeps the library of this phone and the person's own articles on the service alike.
 *
 * Every article remembers what both sides had when they last agreed. A side that did not change since gives way.
 * Where both changed, both texts are kept. Nothing leaves this phone before the person agreed once for this account.
 * The rules follow `LibrarySync.swift`.
 */
class LibrarySync internal constructor(private val library: LocalLibrary, private val connection: Connection, private val local: Connection) {
    /** What both sides had in common. */
    @Serializable
    private data class Pair(
        val remote: String,
        /** The revisions on the service and on this phone. */
        val rev: Int, val own: Int,
        /** The title and the text, and the attachments, that both had. */
        val digest: String, val fileDigest: String, val title: String,
        val archived: Boolean = false,
        /** Other people can read it on the service. Changing it there would end that. */
        val shared: Boolean = false,
        /** Deleted here for good. It comes back only if it changes on the service. */
        val gone: Boolean = false,
        /** The service was set back to a backup since, so its number no longer says which text it has. */
        val unsure: Boolean = false,
        val state: Personal? = null,
        /** What the list of the service said about the reading state. */
        val listed: Listed? = null,
        /** Its tags were read. An earlier Spark knew nothing of them. */
        val tagged: Boolean = false,
    )

    /** What a person did with an article, in a form that both sides can be compared in. */
    @Serializable
    internal data class Personal(val flags: Set<ReadingFlag> = emptySet(), val reflection: String = "", /** The notes of the highlights, by their names. */ val notes: Map<String, String> = emptyMap(),
                                 val moved: Long? = null, val tags: Set<String> = emptySet()) {
        fun without(foreign: Foreign) = copy(reflection = if (foreign.reflection) "" else reflection, notes = notes - foreign.notes, tags = tags - foreign.tags)
    }

    @Serializable
    private data class Listed(val flags: Set<ReadingFlag> = emptySet(), val notes: Int = 0)

    internal class Foreign(val reflection: Boolean, val notes: Set<String>, val tags: Set<String>)

    @Serializable
    private data class Contents(
        val version: Int = 1, val identity: ReadingStore.Identity, val on: Boolean? = null, val pairs: Map<String, Pair> = emptyMap(),
        /** Reports may quote other people, so they stay on the service. */
        val reports: Set<String> = emptySet(),
        /** Unix seconds. */
        val last: Long? = null,
        /** Changes when the service was set back to a backup. Empty when that never happened. */
        val restored: String? = null,
        /** The service that all this was agreed with, as in [ReadingStore]. */
        val place: String? = null,
        /** The files with the notes of both sides. */
        val marks: List<String> = emptyList(),
    )

    @Serializable
    private data class Outgoing(val remote: String, val digest: String, val fileDigest: String, val title: String, val own: Int,
                                /** It arrived, and only the record of it is not written yet. */ @kotlinx.serialization.Transient val isKnown: Boolean = false)

    /** An article that waits for the person. */
    class Held internal constructor(val id: String, val title: String, val reason: Reason, /** Words for the person, when the service refused it. */ val words: String = "",
                                    /** The revision here, or for a shared one the revision on the service that the person sees. */ internal val rev: Int = 0) {
        enum class Reason {
            /** The service would stop sharing it. */
            SHARED,
            /** It was deleted here, and would leave the service and everyone who reads it there. */
            SHARED_AND_DELETED,
            REFUSED,
            /** Both sides wrote a note, and together they are longer than one note may be. */
            NOTES,
        }
    }

    data class State(val isOn: Boolean = false, val isWorking: Boolean = false, /** Whether the person was asked for this account. */ internal val isAnswered: Boolean = true, val problem: String? = null,
                     val held: List<Held> = emptyList(), /** How many articles of this round are done, while there is more than a handful. */ val done: Int = 0, val all: Int = 0,
                     /** Unix seconds of the last whole comparison. */ val last: Long? = null)

    /** Milliseconds from a change to its sending, and the wait for a service that does not answer. Seconds between two whole comparisons. */
    internal class Pauses(val change: Long = 5_000, val retry: Long = 60_000, val whole: Long = 60)

    /** The connection ended, or the person switched it off. */
    private class Stopped : Exception()

    /** Articles and episodes on their way to this phone. It lies in a file, so that it goes on after Spark was ended. */
    @Serializable
    data class Download(
        internal val place: String,
        /** Still to come, as the list of the service had them. */
        internal val left: List<ShelfItem> = emptyList(),
        /** How many it was in all. */
        val all: Int = 0,
        /** The names on the service and on this phone of those that came. */
        internal val came: Set<String> = emptySet(),
        /** Those that the service does not give, or that are damaged. */
        val failed: List<String> = emptyList(),
    ) {
        val done get() = all - left.size - failed.size
        val isOver get() = left.isEmpty()
        internal fun has(item: ShelfItem) = item.there.key.name.let { it in came || it in failed }
    }

    /** The download, and why it stands still. */
    data class Downloads(val download: Download? = null, val problem: String? = null)

    private val _downloads = MutableStateFlow(Downloads())
    val downloads: StateFlow<Downloads> = _downloads.asStateFlow()
    private var download: Download?
        get() = _downloads.value.download
        set(value) = _downloads.update { it.copy(download = value) }
    private var downloadProblem: String?
        get() = _downloads.value.problem
        set(value) = _downloads.update { it.copy(problem = value) }
    private var isTaking = false
    private var nextTry: Job? = null
    private var triesDone = 0
    /** How often each of them did not get through. */
    private val tries = mutableMapOf<String, Int>()
    internal var pauses = Pauses()
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val session get() = connection.session
    private val scope get() = session.scope
    private val account = connection.store.identity.file
    private val file = File(File(library.root, "Sync"), account)
    private val way = File(file.path + ".sending")
    private val queue = File(file.path + ".downloads")
    private var contents = Contents(identity = connection.store.identity)
    /** What the file holds. */
    private var written = contents
    private var pairs = mutableMapOf<String, Pair>()
    private var loaded = false
    private var unsaved = 0
    /** Texts on their way to the service. After a lost reply, or when Spark was ended, they tell that a text there came from here. */
    private var outgoing = mutableMapOf<String, Outgoing>()
    private var again = false
    private var stopped = false
    private var timer: Job? = null
    /** The person agreed to end the sharing of these, as it was at that revision of the service. */
    private val allowed = mutableMapOf<String, Int>()
    /** What waits after reading from the service, after sending and after joining the notes. */
    private var unread = listOf<Held>()
    private var unsent = listOf<Held>()
    private var unjoined = listOf<Held>()
    /** The account has no room left. Nothing more is stored there in this round. */
    private var isFull = false
    /** One article did not get through, although the service answers. Each time in a row the next try waits longer. */
    private var isSlow = false
    private var hasNoRoom = false
    /** Articles in a row that the service could not handle. */
    private var failed = 0
    /** Rounds in a row that the service refused for now. */
    private var refused = 0
    private var slow = 0
    /** These wait for the next round. */
    private val tired = mutableSetOf<String>()
    private var rows = mapOf<String, ShelfItem>()

    init { load() }

    /** Whether this service can do it for this person. */
    val isPossible get() = connection.info.mayWrite && connection.hasLists && connection.info.library?.labels == true
    /** Asked once for each account. */
    val asks get() = isPossible && loaded && !state.value.isAnswered

    /** How an article of this phone and one of the service belong together. */
    internal class Link(val remote: String, /** The revisions that both had when they last agreed. */ val rev: Int, val own: Int, /** Changes find their way by themselves. */ val settles: Boolean)

    internal fun links(): Map<String, Link> {
        val held = state.value.held.mapTo(HashSet()) { it.id }
        return pairs.mapValues { (id, pair) -> Link(pair.remote, pair.rev, pair.own, state.value.isOn && id !in held) }
    }

    /** Older articles that the person opened. They come to this phone too, although they are not among the latest. */
    private val wished = mutableMapOf<String, ShelfItem>()

    internal fun want(row: ShelfItem) {
        if (!state.value.isOn || stopped || row.id in contents.reports || row.id in wished || pairs.values.any { it.remote == row.id }) return
        wished[row.id] = row
        scope.launch { run(whole = true) }
    }

    // What is remembered

    /** Never writes over a file it could not read: a newer Spark may have written it. */
    private fun load(): Boolean {
        if (loaded) return true
        val data = try { file.contents() } catch (_: IOException) { return false }
        if (data != null) contents = decodeOrNull<Contents>(String(data))?.takeIf { it.version == 1 && it.identity == contents.identity } ?: return false
        written = contents
        pairs = contents.pairs.toMutableMap()
        val place = connection.route.place
        if (contents.place != place) {
            // Another service that calls itself the same gets nothing without a new question, and cannot take anything away.
            if (contents.place != null) {
                contents = contents.copy(on = false.takeIf { contents.on == false }, last = null, restored = null)
                forgetAgreement()
            }
            contents = contents.copy(place = place)
            if (data != null) try { write() } catch (_: IOException) { return false }
        }
        outgoing = try { way.contents() } catch (_: IOException) { null }?.let { decodeOrNull<Map<String, Outgoing>>(String(it)) }.orEmpty().toMutableMap()
        try { queue.contents() } catch (_: IOException) { null }?.let { decodeOrNull<Download>(String(it)) }?.let { kept -> if (kept.place == place) download = kept else queue.delete() }
        loaded = true
        _state.update { it.copy(isOn = contents.on == true, isAnswered = contents.on != null, last = contents.last) }
        return true
    }

    private fun write() {
        contents = contents.copy(pairs = pairs.toMap())
        store(contents)
    }

    private fun store(new: Contents) {
        file.parentFile.makeFolder()
        file.replace(json.encodeToString(new).toByteArray())
        written = new
    }

    private fun writeWay() {
        way.parentFile.makeFolder()
        way.replace(json.encodeToString(outgoing.toMap()).toByteArray())
    }

    private fun note(id: String, change: (Pair) -> Pair) { pairs[id]?.let { pairs[id] = change(it) } }
    private fun known(id: String) { outgoing[id]?.let { outgoing[id] = it.copy(isKnown = true) } }

    /** Written down before it goes, in a small file of its own. */
    private fun sending(id: String, remote: String, whole: LocalLibrary.Whole, rev: Int) {
        outgoing[id] = Outgoing(remote, whole.digest, whole.fileDigest, whole.title, rev)
        try { writeWay() } catch (_: IOException) { throw Problem(Problem.Kind.DISK) }
    }

    /** What was not written is found again by comparing the texts, so not every article needs a writing. */
    private fun save(always: Boolean = false) {
        // Another one may use the files by now. What this one misses is found again by comparing.
        if (stopped) return
        unsaved += 1
        if (!always && unsaved < 20) return
        // Notes that this file knows and their own file does not would count as taken away.
        for (store in listOf(local.store, connection.store)) {
            store.flush()
            if (store.problem.value != null) throw Problem(Problem.Kind.DISK)
        }
        try { write() } catch (_: IOException) { throw Problem(Problem.Kind.DISK) }
        unsaved = 0
        if (outgoing.values.any { it.isKnown }) {
            outgoing.values.removeAll { it.isKnown }
            try { if (outgoing.isEmpty()) way.delete() else writeWay() } catch (_: IOException) {}
        }
    }

    private fun trySaving() { try { save(always = true) } catch (_: Problem) {} }

    // When

    fun turn(on: Boolean) {
        if (!load()) return _state.update { it.copy(problem = "同步记录暂时读不出来，内容还在。请稍后再试。") }
        contents = contents.copy(on = on)
        _state.update { it.copy(isOn = on, isAnswered = true, problem = null) }
        try { save(always = true) } catch (problem: Problem) {
            // The answer counts, although the notes cannot be written now.
            val isKept = try { store(written.copy(on = on)); true } catch (_: IOException) { false }
            _state.update { it.copy(problem = if (isKept) problem.words else "这个开关没有存下来，下次打开 Spark 时可能要再设一次。") }
        }
        if (on) scope.launch { run(whole = true) } else {
            timer?.cancel()
            unread = emptyList(); unsent = emptyList(); unjoined = emptyList()
            showHeld()
        }
        scope.launch { local.refreshLists() }
    }

    /** Back in front, or newly connected. */
    internal suspend fun resume() {
        load()
        triesDone = 0
        downloadProblem = null
        pump()
        val last = state.value.last
        // A clock that was set back must not stop it.
        if (state.value.isOn && (last == null || session.now() - last !in 0..pauses.whole)) run(whole = true) else soon()
    }

    /** Something changed on this phone. */
    internal fun soon() {
        if (!state.value.isOn || stopped) return
        timer?.cancel()
        timer = scope.launch {
            delay(pauses.change)
            // Once it began it goes on, although the next change starts another wait.
            scope.launch { run(whole = false) }
        }
    }

    internal fun stop() {
        timer?.cancel()
        nextTry?.cancel()
        try { keepDownload() } catch (_: Problem) {}
        if (unsaved > 0) trySaving()
        stopped = true
    }

    /** Ends the sharing of this article on the service, so that the text of this phone can go there. */
    suspend fun allow(shared: Held) {
        allowed[shared.id] = shared.rev
        run(whole = false)
    }

    private fun mayEnd(id: String, pair: Pair) = !pair.shared || allowed[id] == pair.rev

    private fun check() { if (!(state.value.isOn || isTaking) || stopped || connection.ended) throw Stopped() }

    suspend fun run(whole: Boolean) {
        if (!isPossible || !state.value.isOn || stopped || connection.ended) return
        if (state.value.isWorking || isTaking) { again = true; wantsWhole = wantsWhole || whole; return }
        _state.update { it.copy(isWorking = true) }
        try { rounds(whole || state.value.last == null) } finally { _state.update { it.copy(isWorking = false, done = 0, all = 0) } }
        pump()
    }

    private var wantsWhole = false

    private suspend fun rounds(first: Boolean) {
        var whole = first
        isFull = false
        hasNoRoom = false
        isSlow = false
        tired.clear()
        var isFetched = false
        // What still moves after that many passes waits for the next round.
        var passes = 5
        do {
            again = false
            passes -= 1
            try {
                if (noticeRestore() || wantsWhole) whole = true
                wantsWhole = false
                if (whole) { fetch(); isFetched = true }
                send()
                joinStates()
                // The first articles are here, so from now on a restore shows.
                if (contents.restored == null) noticeRestore()
                showHeld()
                if (whole) {
                    contents = contents.copy(last = session.now())
                    _state.update { it.copy(last = contents.last) }
                }
                _state.update { it.copy(problem = if (hasNoRoom) NO_ROOM else if (isFull) FULL else null) }
                save(always = true)
                refused = 0
                if (!again || passes == 0) {
                    if (isSlow) slow += 1 else if (isFetched) slow = 0
                    // A round that only sends says nothing about what did not arrive here, and it ended the wait for that.
                    if (slow > 0) {
                        _state.update { it.copy(problem = "有文章没有传完，可能是网络太慢，过一会儿再试。") }
                        waitForService(true, minOf(60L, 1L shl minOf(slow, 6)))
                    }
                }
            } catch (_: Stopped) {
                showHeld()
                if (unsaved > 0) trySaving()
                return
            } catch (failure: Exception) {
                if (failure !is ReadingProblem && failure !is Problem) throw failure
                showHeld()
                if (unsaved > 0) trySaving()
                local.refreshLists()
                if (connection.ended) return
                val isAway = failure is ReadingProblem && (failure.kind == ReadingProblem.Kind.UNREACHABLE || failure.isLost)
                _state.update { it.copy(problem = if (isAway) "连不上服务，连上后接着同步。" else words(failure)) }
                if (isAway) waitForService(whole)
                else if (failure is ReadingProblem && failure.isPassing) {
                    // It is there, but has trouble. Asking all the time would not help it.
                    refused += 1
                    waitForService(whole, minOf(60L, 1L shl minOf(refused, 6)))
                }
                if (failure is ReadingProblem) session.check(failure, connection)
                return
            }
            whole = false
        } while (again && passes > 0 && state.value.isOn && !stopped)
    }

    private fun words(failure: Exception) = if (failure is ReadingProblem) MobileSession.message(failure) else (failure as Problem).words

    private fun waitForService(whole: Boolean, times: Long = 1) {
        if (stopped) return
        timer?.cancel()
        timer = scope.launch {
            delay(pauses.retry * times)
            scope.launch { run(whole) }
        }
    }

    private fun showHeld() { _state.update { it.copy(held = (unread + unsent + unjoined).distinctBy(Held::id)) } }

    /** After a restore the same number may stand for another text, and notes that are missing were not taken away. */
    private suspend fun noticeRestore(): Boolean {
        if (!connection.info.continuity.hasPersonal || pairs.isEmpty()) return false
        val some = connection.client.versions(pairs.values.filter { !it.archived && !it.gone }.map { it.remote }).keys.sorted().take(5)
        if (some.isEmpty()) return false
        var now: String? = null
        for ((place, one) in some.withIndex()) {
            check()
            try { now = connection.client.personal(ShelfItem.Key(ResourceKind.DOC, one)).restored.orEmpty() } catch (problem: ReadingProblem) {
                // One article that fails says nothing about the others.
                if (!problem.isRefusal(404) && (!problem.isPassing || problem.kind == ReadingProblem.Kind.UNREACHABLE || place == some.lastIndex)) throw problem
            }
            if (now != null) break
        }
        check()
        if (now == null) return false
        val before = contents.restored
        contents = contents.copy(restored = now)
        if (before == null || before == now) return false
        forgetAgreement()
        save(always = true)
        return true
    }

    private fun forgetAgreement() { for (id in pairs.keys.toList()) note(id) { it.copy(state = null, listed = null, tagged = false, unsure = true) } }
    private fun forgetStates() { for (id in pairs.keys.toList()) note(id) { it.copy(state = null, listed = null, tagged = false) } }

    // From the service

    private suspend fun fetch() {
        unread = emptyList()
        val client = connection.client
        val asked = session.now()
        val found = mutableListOf<ShelfItem>()
        val cursors = mutableSetOf<String>()
        var after = ""
        for (page in 1..PAGES) {
            if (found.size >= LIMIT) break
            val shelf = client.shelf(after = after, filter = ShelfFilter(isMine = true))
            check()
            found += shelf.items.filter { it.kind == ResourceKind.DOC && it.owner == connection.info.member && it.category != "报告" }
            after = shelf.next?.takeIf(cursors::add) ?: break
        }
        connection.remember(found, asked)
        val wishes = wished.toMap()
        rows = wishes + found.associateBy { it.id }
        // A share can run out without a new revision.
        for ((id, pair) in pairs.toMap()) rows[pair.remote]?.let { row -> if (row.rev == pair.rev && row.shared != null && row.shared != pair.shared) note(id) { it.copy(shared = row.shared) } }

        val versions = client.versions(pairs.values.map { it.remote })
        check()
        followRemovals(versions)

        val locals = pairs.values.map { it.remote }.toSet()
        // The latest come first, because the first round may take a while.
        val wanted = (pairs.values.filter { pair -> versions[pair.remote]?.let { pair.unsure || it != pair.rev || pair.archived && !pair.gone } == true }.map { it.remote } +
            (wishes.keys + found.map { it.id }).filter { it !in locals && it !in contents.reports }).distinct()
        var changed = false
        failed = 0
        for ((place, remote) in wanted.withIndex()) {
            if (wanted.size > 5) _state.update { it.copy(done = place, all = wanted.size) }
            try { changed = take(remote) || changed; failed = 0 } catch (failure: Exception) {
                when {
                    // Gone or changed since the list was made. The next round knows more.
                    failure is ReadingProblem && failure.isRefusal(400, 403, 404, 409) -> client.status()
                    // One article that is damaged must not stop the others, unless the service answers nothing properly.
                    isAboutOne(failure) -> {
                        client.status()
                        hold(remote, "这一篇的内容不完整，没有取到这台设备。请在电脑上打开它，重新保存一次。")
                    }
                    // A long article on a weak network must not stop the others.
                    failure is ReadingProblem && isAboutThis(failure) -> { client.status(); isSlow = true }
                    else -> throw failure
                }
            }
            check()
            save()
            if (place % 50 == 49 && changed) local.refreshLists()
        }
        wished -= wishes.keys
        _state.update { it.copy(done = 0, all = 0) }
        if (changed) local.refreshLists()
    }

    /** One article may be too long for the network or for what stands before the service. After a few in a row it is no longer about one. */
    private fun isAboutThis(failure: ReadingProblem): Boolean {
        if (!failure.isLost && !failure.isRefusal(500, 502, 504)) return false
        failed += 1
        return failure.isLost || failed < 3
    }

    private fun isAboutOne(failure: Exception) = failure is Problem && failure.kind == Problem.Kind.MISSING ||
        failure is ReadingProblem && (failure.kind == ReadingProblem.Kind.UNREADABLE || failure.isRefusal(500) && failure.reason == "attachment_corrupt")

    private fun hold(remote: String, words: String) {
        val known = pairs.entries.firstOrNull { it.value.remote == remote }
        unread = unread + Held(known?.key ?: remote, rows[remote]?.title ?: known?.value?.title.orEmpty(), Held.Reason.REFUSED, words)
    }

    /** Articles that the service no longer lists lie in its trash, or it was set back to an older copy. */
    private suspend fun followRemovals(versions: Map<String, Int>) {
        val missing = pairs.filterValues { it.remote !in versions && !it.archived && !it.gone }
        if (missing.isEmpty()) return
        val trash = connection.client.archived(connection.info.member)
        check()
        for ((id, pair) in missing) {
            check()
            val there = trash[pair.remote]
            if (there == null) {
                // The text of this phone goes there again.
                pairs.remove(id)
                unsent = unsent.filter { it.id != id }
            } else if (there < pair.rev) {
                // It lay in the trash when the backup was made, and was taken out later.
                connection.writer.setArchived(false, pair.remote, there)
                check()
                note(id) { it.copy(rev = there + 1, unsure = true) }
                again = true
            } else try { bury(id, there) } catch (problem: Problem) { if (problem.kind == Problem.Kind.MISSING) hold(pair.remote, INCOMPLETE) else throw problem }
        }
        local.refreshLists()
    }

    /** A text that came from another account does not go on to this one, even when both once had the same article. */
    private fun isOurs(entry: Entry) = !(entry.origin == null && entry.id !in pairs && connection.session.mac?.isPaired == true) && (entry.origin == null || entry.origin == account)

    /** Whether the service has this article. */
    fun holds(id: String) = !load() || id in pairs

    /** Follows the service into the trash. */
    private suspend fun bury(id: String, rev: Int) {
        val pair = pairs[id] ?: return
        val entry = library.entry(id)
        if (entry != null && !entry.archived && isOurs(entry)) {
            val present = try { library.whole(id) } catch (problem: Problem) { if (problem.kind == Problem.Kind.MISSING) null else throw problem }
            library.bury(id, pair.digest, copied(entry.title))
            local.forget(ShelfItem.Key(ResourceKind.DOC, id))
            // Taken out of the trash again, a text that the service never had still has to go there.
            note(id) { it.copy(own = entry.rev, title = entry.title, digest = present?.digest ?: it.digest, fileDigest = present?.fileDigest ?: it.fileDigest) }
            again = true
        }
        note(id) { it.copy(archived = true, rev = rev, shared = false) }
    }

    private class Unpacked(val digest: String, val fileDigest: String, val files: List<NamedFile>)

    private suspend fun unpack(content: DocumentContent): Unpacked = withContext(session.background) {
        val files = content.attachments.orEmpty().map { file ->
            val data = try { Base64.getDecoder().decode(file.data) } catch (_: IllegalArgumentException) { null }
            if (data == null || fingerprint(data) != file.sha256) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
            NamedFile(file.name, data)
        }
        Unpacked(digest(content), fileDigest(content), files)
    }

    private fun digest(content: DocumentContent) = LocalLibrary.digest(content.title, content.body.orEmpty())
    private fun fileDigest(content: DocumentContent) = LocalLibrary.fileDigest(content.attachments.orEmpty().map { it.name to it.sha256 })

    /** Compares one article of the service with this phone. True when something changed here. */
    private suspend fun take(remote: String): Boolean {
        val content = connection.client.content(remote)
        check()
        if (content.owner != connection.info.member || content.archived) return false
        if (connection.info.reports.version == 1 && pairs.values.none { it.remote == remote }) {
            if (connection.client.isReport(remote)) {
                contents = contents.copy(reports = contents.reports + remote)
                return false
            }
            check()
        }
        val there = unpack(content)
        val row = rows[remote]
        check()
        val known = pairs.entries.firstOrNull { it.value.remote == remote }?.toPair()
        val new = Brought(content.title, content.body!!, row?.category.orEmpty(), row?.source.orEmpty(), row?.updated, there.files, account, row?.track?.ifEmpty { null }, row?.number)
        fun agree(id: String, own: Int) {
            pairs[id] = Pair(remote, content.rev, own, there.digest, there.fileDigest, content.title, shared = content.shared == true, state = pairs[id]?.state, listed = pairs[id]?.listed)
            // Both sides know each other again, so a later text there that happens to be the same did not come from here.
            known(id)
        }
        var wasArchived: Boolean? = null
        suspend fun bring(id: String, over: Int?, copy: String? = null): Boolean {
            if (over == null && library.isBroken(id)) {
                hold(remote, "这台设备上的这一篇读不出来，两边都没有动。请更新 Spark 后再试。")
                return false
            }
            val rev = library.bring(new, id, over, copy, wasArchived)
            // Changed here a moment ago. The next round compares again.
            if (rev == null) { again = true; return false }
            // The notes here went away together with the article. Nobody took them off the text.
            if (over == null) note(id) { it.copy(state = null, listed = null, tagged = false) }
            agree(id, rev)
            local.pages[ShelfItem.Key(ResourceKind.DOC, id)]?.renew()
            return true
        }

        val free = if (LocalLibrary.isName(remote)) remote else UUID.randomUUID().toString()
        val id = known?.first ?: outgoing.entries.firstOrNull { it.value.remote == remote }?.key ?: remote.takeIf { library.entry(it) != null } ?: new.link?.let { library.linked(it, pairs.keys.toSet(), account) }
        val entry = id?.let { library.entry(it) }
        val own = id?.let { library.whole(it) }
        val pair = known?.second
        if (id == null || entry == null || own == null) {
            val went = id?.let { outgoing[it] }
            if (pair == null && went != null && went.remote == remote && went.digest == there.digest && went.fileDigest == there.fileDigest && library.deleted(id) != null) {
                // It arrived, this phone heard no answer, and the person deleted it. The deletion follows.
                agree(id, went.own)
                again = true
                return false
            }
            val isAsBefore = pair != null && pair.digest == there.digest && pair.fileDigest == there.fileDigest
            if (isAsBefore && !pair!!.archived && library.deleted(known.first) != null) {
                // Deleted here, and only its number moved on there. The deletion still has to go there.
                note(known.first) { it.copy(rev = content.rev, shared = content.shared == true, unsure = false) }
                return false
            }
            // Deleted here for good, and the same as before.
            if (isAsBefore && (pair!!.gone || pair.archived) && pair.rev >= content.rev) {
                note(known.first) { it.copy(unsure = false, rev = content.rev) }
                return false
            }
            return bring(id ?: free, null)
        }
        wasArchived = entry.archived
        val isSame = own.digest == there.digest && own.fileDigest == there.fileDigest
        val sent = outgoing[id]
        if (!isSame && sent != null && !sent.isKnown && sent.remote == remote && sent.digest == there.digest && sent.fileDigest == there.fileDigest) {
            // This phone sent it and heard no answer. What was written here since goes there next.
            agree(id, sent.own)
            again = true
            return false
        }
        // Only its number moved on, such as by sharing it. What changed here goes there afterwards.
        val isOnlyHere = pair != null && !pair.unsure && pair.digest == there.digest && pair.fileDigest == there.fileDigest
        if (isSame || isOnlyHere) {
            // Taken out of the trash on the service. An article that was put into the trash here still has to go there.
            val isRestored = pair?.archived == true && entry.archived
            if (isRestored) library.setArchived(id, false)
            agree(id, if (isSame) entry.rev else pair!!.own)
            return isRestored
        }
        if (pair != null) {
            if (!pair.unsure && entry.rev == pair.own && (entry.title == pair.title || own.digest == pair.digest)) return bring(id, entry.rev)
        } else if (entry.feed != null && !isWorked(entry)) {
            return bring(id, entry.rev)
        } else if (id != remote) {
            // The same page was collected on both sides, and somebody worked on it.
            return bring(free, null)
        }
        // Both changed. The text of the service takes the place that both know, and the one of this phone stands beside it.
        val isKept = pair == null || pair.unsure || own.digest != pair.digest || own.fileDigest != pair.fileDigest
        return bring(id, entry.rev, copied(entry.title).takeIf { isKept })
    }

    // What the person chose to download

    /** Without any audio. What is here already, or on its way, is left out. */
    fun take(items: List<ShelfItem>) {
        if (!isPossible || !load()) { downloadProblem = "同步记录暂时读不出来。请稍后再试。"; return }
        val old = download?.takeIf { !it.isOver } ?: Download(connection.route.place)
        val seen = old.left.mapTo(HashSet()) { it.key }
        val new = items.filter(::canTake).map { it.there }.filter { seen.add(it.key) }
        if (new.isEmpty()) return
        val names = new.map { it.key.name }.toSet()
        val failed = old.failed.filter { it !in names }
        tries.clear()
        triesDone = 0
        _downloads.value = Downloads(old.copy(left = old.left + new, all = old.all - (old.failed.size - failed.size) + new.size, failed = failed))
        try { keepDownload() } catch (problem: Problem) { return stand(problem.words) }
        pump()
    }

    /** What came stays. */
    fun cancelDownload() {
        nextTry?.cancel()
        _downloads.value = Downloads()
        try { keepDownload() } catch (_: Problem) {}
    }

    /** Puts away what it says after its end. */
    fun closeDownload() { if (download?.isOver == true) cancelDownload() }

    fun retryDownload() {
        triesDone = 0
        downloadProblem = null
        pump()
    }

    /** How far these rows are, as done and all. Null when none of them is on its way. */
    fun progress(items: List<ShelfItem>): kotlin.Pair<Int, Int>? {
        val download = download?.takeIf { !it.isOver } ?: return null
        val waiting = download.left.mapTo(HashSet()) { it.key }
        val left = items.count { it.there.key in waiting }
        if (left == 0) return null
        val done = items.count { it.there.key !in waiting && download.has(it) }
        return done to done + left
    }

    private fun keepDownload() {
        // What was never read stays where it is.
        if (!loaded) return
        val download = download?.takeIf { !it.isOver }
        try {
            if (download == null) { queue.delete(); return }
            queue.parentFile.makeFolder()
            queue.replace(json.encodeToString(download).toByteArray())
        } catch (_: IOException) { throw Problem(Problem.Kind.DISK) }
    }

    private val canServe get() = download?.isOver == false && downloadProblem == null && !stopped && isPossible && !connection.ended

    /** Goes on with the download, unless a round is running, which does that itself afterwards. */
    private fun pump() {
        if (!canServe || state.value.isWorking || isTaking) return
        isTaking = true
        scope.launch {
            try { serve() } finally { isTaking = false }
            // Somebody wanted to compare both sides meanwhile. That goes on with the download as well.
            if (state.value.isOn && again) run(wantsWhole) else { again = false; pump() }
        }
    }

    private suspend fun serve() {
        var fresh = 0
        while (canServe) {
            val next = download?.left?.firstOrNull() ?: break
            try {
                val id = if (next.kind == ResourceKind.JOB) takeEpisode(next) else takeArticle(next)
                check()
                settle(next, id)
                if (id != null) fresh += 1
                triesDone = 0
            } catch (_: Stopped) {
                break
            } catch (failure: Exception) {
                if (failure !is ReadingProblem && failure !is Problem) throw failure
                miss(next, failure)
            }
            // What was not written is found again by comparing, so not every one needs a writing.
            if (fresh >= 20) {
                keepProgress()
                local.refreshLists()
                fresh = 0
            }
            if (state.value.isOn && again) break
        }
        if (!stopped) keepProgress()
        local.refreshLists()
    }

    private fun keepProgress() {
        try { keepDownload(); save(always = true) } catch (problem: Problem) { stand(problem.words) }
    }

    /** Null stands for one that does not come. */
    private fun settle(item: ShelfItem, id: String?) {
        // The person may have ended it meanwhile.
        val now = download?.takeIf { now -> now.left.any { it.key == item.key } } ?: return
        val left = now.left.filter { it.key != item.key }
        download = if (id == null) now.copy(left = left, failed = now.failed + item.key.name)
        else now.copy(left = left, came = now.came + item.key.name + ShelfItem.Key(ResourceKind.DOC, id).name)
    }

    private fun stand(words: String) { if (download?.isOver == false) downloadProblem = words }

    private suspend fun miss(item: ShelfItem, failure: Exception) {
        if (connection.ended || stopped) return
        fun wait(words: String) {
            stand(words)
            nextTry?.cancel()
            val times = minOf(60L, 1L shl minOf(triesDone, 6))
            nextTry = scope.launch {
                delay(pauses.retry * times)
                if (downloadProblem == null) return@launch
                downloadProblem = null
                pump()
            }
            triesDone += 1
        }
        if (isAboutOne(failure)) return settle(item, null)
        if (failure !is ReadingProblem) return stand((failure as Problem).words)
        when {
            failure.kind == ReadingProblem.Kind.UNREACHABLE -> wait("连不上服务，连上后接着下载。")
            failure.isRefusal(429) -> wait("服务正忙，过一会儿接着下载。")
            failure.isLost || failure.kind == ReadingProblem.Kind.REFUSED && failure.status >= 400 -> {
                // It concerns this one alone only while the service answers otherwise.
                try { connection.client.status() } catch (other: ReadingProblem) {
                    session.check(other, connection)
                    return wait("连不上服务，连上后接着下载。")
                }
                val count = (tries[item.key.name] ?: 0) + 1
                tries[item.key.name] = count
                if (failure.kind == ReadingProblem.Kind.REFUSED && failure.status < 500 || count >= 3) return settle(item, null)
                // The others go first.
                download?.let { now -> download = now.copy(left = now.left.filter { it.key != item.key } + now.left.filter { it.key == item.key }) }
                if (count > 1) wait("服务暂时没有答复，过一会儿接着下载。")
            }
            else -> {
                wait(MobileSession.message(failure))
                session.check(failure, connection)
            }
        }
    }

    /** The name on this phone of an article that both sides have. */
    private suspend fun here(remote: String): String? =
        pairs.entries.firstOrNull { it.value.remote == remote }?.key?.takeIf { library.entry(it)?.archived == false }

    /** By the same rules as every other article that both sides have. Null when the service does not give it. */
    private suspend fun takeArticle(row: ShelfItem): String? {
        here(row.id)?.let { return it }
        // One that was changed here at the same moment is compared again.
        repeat(2) {
            rows = rows + (row.id to row)
            take(row.id)
            here(row.id)?.let { return it }
            if (row.id in contents.reports) return null
        }
        return null
    }

    /** An episode as the phone writes its own. It has no counterpart that could be written on the service, so it never goes back. */
    private suspend fun takeEpisode(row: ShelfItem): String? {
        val id = ofEpisode(row.id)
        if (!LocalLibrary.isName(id) || library.isBroken(id)) return null
        val episode = connection.client.reader(row.key)
        check()
        val link = episode.video?.let { "https://www.youtube.com/watch?v=$it" } ?: episode.page?.takeIf { it.startsWith("https://") || it.startsWith("http://") }
        val parts = listOf("小结" to episode.summary, "整理稿" to episode.body).map { it.first to it.second.trim() }.filter { it.second.isNotEmpty() }
        if (episode.owner != null && episode.owner != connection.info.member || parts.isEmpty()) return null
        val body = (listOfNotNull(link?.let { "原网页：$it" }) + parts.map { "## ${it.first}\n\n" + EpisodePrompt.contained(it.second) }).joinToString("\n\n")
        val old = library.entry(id)
        if (old != null && !old.archived && library.whole(id)?.digest == LocalLibrary.digest(episode.title, body)) return id
        val new = Brought(episode.title, body, row.category?.ifEmpty { null } ?: "播客", row.source.orEmpty(), episode.updated, emptyList(), EPISODE, row.track?.ifEmpty { null }, row.number)
        check()
        // Only the first text is surely the one of the service. What was written here since stays beside the new one.
        library.bring(new, id, old?.rev, old?.takeIf { it.rev > 1 && !it.archived }?.let { copied(it.title) }, old?.archived) ?: return null
        local.pages[ShelfItem.Key(ResourceKind.DOC, id)]?.renew()
        return id
    }

    // To the service

    private fun isWorked(entry: Entry) = entry.writer != null || entry.isEdited

    /** Everything that a person collected or worked on. What a subscription brought and nobody touched stays on this phone. */
    private fun isWanted(entry: Entry, state: LocalLibrary.State?) = !entry.archived && (entry.page == null || entry.page.reason != null) &&
        (entry.feed == null || isWorked(entry) || state != null && (state.starred || state.later || state.notes > 0 || state.tags.isNotEmpty()))

    private suspend fun send() {
        val states = local.store.states()
        val entries = library.all()
        val waiting = mutableListOf<Held>()
        val earlier = unsent
        val visited = mutableSetOf<String>()
        failed = 0
        var isDone = false
        try {
            // The words of another account stand in it now, such as in an answer that was made of them.
            for (entry in entries) if (!isOurs(entry) && !entry.archived && entry.id in pairs) {
                visited += entry.id
                waiting += Held(entry.id, entry.title, Held.Reason.REFUSED, "里面有另一个账号的内容，不再同步到这里。", entry.rev)
            }
            for (entry in entries) {
                if (!isOurs(entry) || entry.id !in pairs && !isWanted(entry, states[entry.id]) || entry.id in tired) continue
                visited += entry.id
                fun wait(words: String) { waiting += Held(entry.id, entry.title, Held.Reason.REFUSED, words, entry.rev) }
                // A refused text is not sent again before it changes.
                val old = earlier.firstOrNull { it.reason == Held.Reason.REFUSED && it.id == entry.id && it.rev == entry.rev }
                if (old != null && !entry.archived) { waiting += old; continue }
                try {
                    val pair = pairs[entry.id]
                    if (pair != null) {
                        if (!update(entry, pair)) waiting += Held(entry.id, entry.title, if (entry.archived) Held.Reason.SHARED_AND_DELETED else Held.Reason.SHARED, rev = pairs[entry.id]?.rev ?: pair.rev)
                    } else if (!isFull) create(entry)?.let(::wait)
                    failed = 0
                } catch (failure: Exception) {
                    when {
                        failure is ReadingProblem && failure.isRefusal(413) && failure.reason == "storage_limit" -> isFull = true
                        failure is Problem && failure.kind == Problem.Kind.MISSING -> wait(INCOMPLETE)
                        failure is ReadingProblem && failure.isRefusal(507) -> { isFull = true; hasNoRoom = true }
                        failure is ReadingProblem && isAboutThis(failure) -> { connection.client.status(); isSlow = true; tired += entry.id }
                        isAboutOne(failure) -> { connection.client.status(); wait("服务上的这一篇内容不完整，没有同步。请在电脑上打开它，重新保存一次。") }
                        // One article that is refused must not stop the others, unless this device may do nothing at all.
                        failure is ReadingProblem && failure.isRefusal(400, 403, 404, 413) -> {
                            known(entry.id)
                            connection.client.status()
                            wait(if (failure.status == 413) "正文或附件太大，服务没有收下。请删掉一些内容，改动后会再试。" else "服务没有收下这一篇。改动后会再试。")
                        }
                        else -> throw failure
                    }
                }
                check()
            }
            val present = entries.map { it.id }.toSet()
            for (id in pairs.keys.sorted()) if (id !in present) follow(id)?.let { visited += id; waiting += it }
            isDone = true
        } finally {
            // After an error the rest still waits as before.
            unsent = waiting + if (isDone) emptyList() else earlier.filter { it.id !in visited }
        }
    }

    /** An article that is no longer here. Returns what the person has to decide. */
    private suspend fun follow(id: String): Held? {
        var pair = pairs[id]?.takeIf { !it.gone } ?: return null
        if (library.entry(id) != null) return null
        // One that cannot be read stays as it is.
        if (library.isBroken(id)) return null
        val title = library.deleted(id)
        if (title == null) {
            // Nobody deleted it, and one that is lost comes from the service again.
            pairs.remove(id)
            return null
        }
        if (pair.unsure && !pair.archived) {
            // After a backup came back, its number may stand for another text.
            try { compare(id) } catch (failure: Exception) { if (isAboutOne(failure)) connection.client.status() else throw failure }
            pair = pairs[id]?.takeIf { !it.unsure && !it.gone } ?: return null
            if (library.entry(id) != null) return null
        }
        if (!pair.archived) {
            if (!mayEnd(id, pair)) return Held(id, title, Held.Reason.SHARED_AND_DELETED, rev = pair.rev)
            archive(id, pair)
        }
        // Its notes went away with it, which says nothing about those on the service.
        note(id) { if (it.archived) it.copy(gone = true, state = null, listed = null) else it }
        save()
        check()
        return null
    }

    /** The reason when the service does not take it. */
    private suspend fun create(entry: Entry): String? {
        val whole = library.whole(entry.id) ?: return null
        check()
        // Its own name there, or another one when a second member of the workspace stored it before.
        var remote = outgoing[entry.id]?.remote ?: entry.id
        while (true) {
            // It may have been switched off while the first name was refused.
            check()
            try {
                sending(entry.id, remote, whole, entry.rev)
                connection.writer.create(remote, whole.title, whole.body, entry.category, label(entry.source), whole.files)
                pairs[entry.id] = Pair(remote, 1, entry.rev, whole.digest, whole.fileDigest, whole.title)
                known(entry.id)
            } catch (problem: ReadingProblem) {
                when {
                    problem.isRefusal(403) && problem.reason == "not_owner" && remote == entry.id -> { remote = LocalLibrary.name(entry.id + account); continue }
                    problem.isRefusal(409) -> {
                        // It is there already, such as after a lost reply or on a phone that was set up again.
                        take(remote)
                        if (entry.id !in pairs) return if (remote == entry.id) find(entry, whole) else REFUSED
                    }
                    problem.isLost -> try { take(remote) } catch (again: ReadingProblem) { throw if (again.isRefusal(404)) problem else again }
                    else -> throw problem
                }
            }
            break
        }
        save()
        return null
    }

    /** The service has this article, but not among those that come to this phone. */
    private suspend fun find(entry: Entry, whole: LocalLibrary.Whole): String? {
        if (entry.id in contents.reports) return "服务上的这一篇是报告，没有覆盖。请把这里的内容另存为一篇新的随手记。"
        val content = connection.client.content(entry.id)
        check()
        if (!content.archived || content.owner != connection.info.member) return REFUSED
        // It lies in the trash there. Nothing here says that it was ever the same, so a text of its own stays outside.
        pairs[entry.id] = Pair(entry.id, content.rev, entry.rev, digest(content), fileDigest(content), entry.title)
        bury(entry.id, content.rev)
        // What lies in the trash here is still the text of this phone.
        note(entry.id) { it.copy(digest = whole.digest, fileDigest = whole.fileDigest) }
        save()
        return null
    }

    /** False when the article is shared and the person has to decide. */
    private suspend fun update(entry: Entry, pair: Pair): Boolean {
        val id = entry.id
        if (entry.rev == pair.own && entry.title == pair.title && entry.archived == pair.archived) return true
        val whole = library.whole(id) ?: return true
        if (pair.unsure && !pair.archived) {
            compare(id)
            return true
        }
        val isNew = whole.digest != pair.digest
        val areNew = whole.fileDigest != pair.fileDigest
        if (!isNew && !areNew) note(id) { it.copy(own = entry.rev, title = entry.title) }
        if (!((isNew || areNew) && !entry.archived || entry.archived != pair.archived)) return true
        if (!mayEnd(id, pair)) return false
        check()
        if (entry.archived) {
            archive(id, pair)
            return true
        }
        try {
            var rev = pair.rev
            if (pair.archived) {
                // It may have been changed there before it went into the trash.
                val content = try { connection.client.content(pair.remote) } catch (problem: ReadingProblem) {
                    if (!problem.isRefusal(404)) throw problem
                    // The backup that the service was set back to does not have it, so it goes there anew.
                    pairs.remove(id)
                    again = true
                    return true
                }
                check()
                connection.writer.setArchived(false, pair.remote, rev)
                rev += 1
                val isOther = digest(content) != pair.digest || fileDigest(content) != pair.fileDigest
                // Reading it may fail now. Its number alone must not say that both have the same.
                note(id) { it.copy(archived = false, gone = false, rev = rev, shared = false, unsure = it.unsure || isOther) }
                if (isOther) {
                    take(pair.remote)
                    save()
                    return true
                }
                note(id) { it.copy(unsure = false) }
            }
            if (isNew || areNew) {
                if (isFull) return true
                check()
                sending(id, pair.remote, whole, entry.rev)
                // Pictures of a page may have come after the article went there.
                rev = connection.writer.save(pair.remote, rev, whole.title, whole.body, whole.files.takeIf { areNew })
                note(id) { it.copy(rev = rev, own = entry.rev, digest = whole.digest, fileDigest = whole.fileDigest, title = whole.title, shared = false) }
                known(id)
            }
            allowed.remove(id)
            connection.renamed(ShelfItem.Key(ResourceKind.DOC, pair.remote), whole.title, rev)
            connection.pages[ShelfItem.Key(ResourceKind.DOC, pair.remote)]?.renew()
        } catch (problem: ReadingProblem) {
            if (!problem.isRefusal(409) && !problem.isLost) throw problem
            compare(id)
            // Too long for this network. Sending all of it again at once would end the same way.
            if (problem.isLost && pairs[id]?.let { !it.archived && it.digest != whole.digest } == true) { isSlow = true; tired += id }
        }
        save()
        return true
    }

    private suspend fun archive(id: String, pair: Pair) {
        check()
        try {
            connection.writer.setArchived(true, pair.remote, pair.rev)
            note(id) { it.copy(archived = true, rev = pair.rev + 1, shared = false) }
            allowed.remove(id)
            connection.forget(ShelfItem.Key(ResourceKind.DOC, pair.remote))
        } catch (problem: ReadingProblem) {
            if (problem.isRefusal(409)) compare(id) else if (problem.isRefusal(404)) note(id) { it.copy(archived = true) } else throw problem
        }
        save()
    }

    /** The service has another number than this phone thought. Sharing it and moving it to the trash change the number as well. */
    private suspend fun compare(id: String) {
        val pair = pairs[id] ?: return
        val content = connection.client.content(pair.remote)
        check()
        if (content.archived) {
            // It went into the trash there. When this phone was taking it out, only the number was old.
            if (pair.archived) note(id) { it.copy(rev = content.rev) } else bury(id, content.rev)
        } else if (!pair.unsure && digest(content) == pair.digest && fileDigest(content) == pair.fileDigest) {
            note(id) { it.copy(rev = content.rev, shared = content.shared == true, archived = false) }
        } else take(pair.remote)
        again = true
    }

    // Choices and notes

    private suspend fun joinStates() {
        val sync = connection.sync
        val here = local.store
        val there = connection.store
        if (!sync.isOn || here.problem.value != null || there.problem.value != null) return
        unjoined = emptyList()
        val marks = listOf(here.mark, there.mark)
        if (contents.marks != marks) {
            // The notes of one side were lost. That is no wish to take them away on the other one.
            if (contents.marks.isNotEmpty()) forgetStates()
            contents = contents.copy(marks = marks)
            save(always = true)
        }
        val entries = library.all().associateBy { it.id }
        failed = 0
        for (id in pairs.keys.sorted()) {
            val pair = pairs[id] ?: continue
            val entry = entries[id] ?: continue
            // Highlights only fit the same text.
            if (pair.archived || pair.gone || entry.archived || !isOurs(entry) || entry.rev != pair.own) continue
            val own = ShelfItem.Key(ResourceKind.DOC, id)
            val far = ShelfItem.Key(ResourceKind.DOC, pair.remote)
            // The words of another device would take the place of those that somebody is writing. They come when that is done.
            if ((local.pages[own]?.writing ?: 0) > 0 || (connection.pages[far]?.writing ?: 0) > 0) continue
            val row = rows[pair.remote]
            val base = pair.state ?: Personal()
            val listed = row?.let { Listed(ReadingFlag.entries.filter { flag -> it[flag] == true }.toSet(), it.notes ?: 0) }
            val foreign = foreign(here.record(own))
            val record = there.record(far)
            // An older service only tells the choices and the number of notes, so it is asked once about each article.
            val isAsBefore = if (row == null) true else if (row.personal != null) row.personal == 0 || row.personal <= (record.version ?: 0) && pair.state != null && pair.tagged
                else pair.state != null && pair.tagged && listed == (pair.listed ?: Listed().takeIf { pair.state == Personal() })
            if (personal(here.record(own), null, null).without(foreign) == base.without(foreign) &&
                (record == ReadingRecord() || personal(record, row, base).without(foreign) == base.without(foreign)) && isAsBefore) continue
            // Its pair says that it is no report.
            sync.own += far
            sync.settle(far)
            check()
            if (sync.isCutOff) {
                // One article that does not get through must not stop the others.
                if (!sync.stillAnswers()) throw ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
                isSlow = true
                failed += 1
                if (failed >= 3) throw ReadingProblem(ReadingProblem.Kind.REFUSED, 503)
                continue
            }
            // Only a reading of this article tells what the service has.
            if (there.record(far).version == null) continue
            // Deleted for good meanwhile, its notes are gone here too. That must not reach those of the service.
            val still = library.entry(id)
            if (still == null || still.archived || still.rev != entry.rev) { again = true; continue }
            val now = pairs[id]?.takeIf { it.own == entry.rev && !it.archived } ?: continue
            val state = join(own, far, row, now.state)
            if (state == null) {
                unjoined = unjoined + Held(id, entry.title, Held.Reason.NOTES, rev = entry.rev)
                continue
            }
            note(id) { it.copy(state = state, listed = listed ?: it.listed, tagged = true) }
            local.pages[own]?.refresh()
            connection.pages[far]?.refresh()
            sync.settle(far)
            check()
            save()
        }
    }

    /** The words that came from an account other than this one. */
    private fun foreign(record: ReadingRecord) = Foreign(record.reflection.isNotEmpty() && record.reflectionOrigin.let { it != null && it != account },
                                                         record.highlights.filter { it.origin != null && it.origin != account }.map { it.key }.toSet(),
                                                         record.tagged?.sources.orEmpty().filterValues { it != account }.keys)

    /** [row] is what the service listed, for choices that this phone knows nothing about. Without it nothing says that they changed. */
    private fun personal(record: ReadingRecord, row: ShelfItem?, base: Personal?) = Personal(
        ReadingFlag.entries.filter { record[it]?.value ?: row?.get(it) ?: (base != null && it in base.flags) }.toSet(), record.reflection,
        record.highlights.filter { it.seal.length > 0 }.associate { it.key to it.note }, record.moved, record.tags.toSet())

    /** Joins the two records and returns what both have now. Null, and nothing changed, when a note would be too long. */
    private fun join(own: ShelfItem.Key, far: ShelfItem.Key, row: ShelfItem?, known: Personal?): Personal? {
        val one = local.store.record(own)
        val other = connection.store.record(far)
        // What came from another account stays as it is on both sides.
        val foreign = foreign(one)
        val mine = personal(one, null, null).without(foreign)
        val theirs = personal(other, row, known).without(foreign)
        val base = known?.without(foreign)
        // A choice that changed on one side counts. Without a common state, one that was made counts.
        val flags = ReadingFlag.entries.filter { flag ->
            val here = flag in mine.flags
            val there = flag in theirs.flags
            if (base == null) here || there else if (here != flag in base.flags) here else there
        }.toSet()
        val reflection = words(mine.reflection, theirs.reflection, base?.reflection.orEmpty(), ReadingRecord.REFLECTION_LIMIT) ?: return null
        val highlights = (other.highlights + one.highlights).filter { it.seal.length > 0 && it.key !in foreign.notes }.associateBy { it.key }
        val notes = mutableMapOf<String, String>()
        for (name in highlights.keys) {
            val before = base?.notes?.get(name)
            val a = mine.notes[name]
            val b = theirs.notes[name]
            notes[name] = if (a != null && b != null) words(a, b, before.orEmpty(), Highlight.NOTE_LIMIT) ?: return null
                // Taken away on the other side, unless its note changed on this one.
                else (a ?: b)?.takeIf { it != before } ?: continue
        }

        val tags = ArticleTags.joined(mine.tags.sorted(), theirs.tags.sorted(), base?.tags.orEmpty())

        fun write(store: ReadingStore, key: ShelfItem.Key, now: Personal, item: ShelfItem, source: ReadingRecord, origin: String?) {
            for (flag in ReadingFlag.entries) if (flag in flags != flag in now.flags) store.set(flag, flag in flags, item)
            store.change(key) { old ->
                var new = old
                if (!foreign.reflection && old.reflection != reflection) new = new.copy(reflection = reflection, reflectionOrigin = origin.takeIf { reflection.isNotEmpty() })
                // In the order that this side has.
                val present = old.tags.filter { it !in foreign.tags }
                if (present.toSet() != tags.toSet()) new = new.tagging { with(old.tags.filter { it in tags || it in foreign.tags } + tags.filter { it !in present }, origin) }
                val gone = old.highlights.filter { it.seal.length > 0 && it.key !in foreign.notes && it.key !in notes }
                val marks = (old.highlights - gone.toSet()).map { if (it.key in notes && it.note != notes[it.key]) it.copy(note = notes.getValue(it.key), updated = session.now(), origin = origin) else it }
                val names = marks.map { it.key }.toSet()
                val ids = marks.map { it.id }.toSet()
                val added = notes.filterKeys { it !in names }.toSortedMap().map { (name, note) ->
                    highlights.getValue(name).let { it.copy(id = if (it.id in ids) UUID.randomUUID().toString() else it.id, name = name.takeIf { key -> key != it.id || it.id in ids }, note = note, agreed = null, sent = null, origin = origin) }
                }
                new = new.copy(highlights = marks + added, removed = new.removed + gone.mapNotNull { one -> listOfNotNull(one.agreed, one.sent).takeIf { it.isNotEmpty() }?.let { one.key to it } } - added.map { it.key }.toSet())
                // Whoever read later knows where the reading goes on.
                val moved = source.moved
                if (moved == null || moved <= (old.moved ?: 0)) new
                else if (source.places.isEmpty()) new.copy(moved = moved) else new.copy(moved = moved, places = source.places, part = source.part, section = source.section, unsent = origin == null)
            }
        }
        // The store learns from the item what holds without a choice of its own.
        fun item(key: ShelfItem.Key, now: Personal) = ShelfItem(ResourceKind.DOC, key.id, "", 0, 0, read = ReadingFlag.READ in now.flags, starred = ReadingFlag.STARRED in now.flags, later = ReadingFlag.LATER in now.flags)
        write(local.store, own, mine, item(own, mine), other, account)
        write(connection.store, far, theirs, row ?: item(far, theirs), one, null)
        // With tags of another account an article may have no room for all of them. Those that found none were never here, so nobody took them away.
        val kept = local.store.record(own).tags.filter { it in tags }
        // What stayed out of this was still agreed once.
        return Personal(flags, if (foreign.reflection) known?.reflection.orEmpty() else reflection, notes + foreign.notes.mapNotNull { name -> known?.notes?.get(name)?.let { name to it } },
                        listOfNotNull(mine.moved, theirs.moved).maxOrNull(), (kept + known?.tags.orEmpty().filter { it in foreign.tags }).toSet())
    }

    companion object {
        /** The latest articles of the service that come to this phone. */
        const val LIMIT = 1000
        /** A list that never ends must not hold the rest. */
        private const val PAGES = 200
        private const val FULL = "你的存储空间已满，请联系管理员提高上限。"
        private const val NO_ROOM = "服务所在的电脑空间不够，请联系管理员。"
        private const val INCOMPLETE = "这一篇在这台设备上的文件不完整，没有同步。请重新收录一次。"
        private const val REFUSED = "服务没有收下这一篇。请把内容另存为一篇新的随手记。"

        /** Where an episode of the service came from, in place of an account. */
        internal const val EPISODE = "episode"
        /** The name here of an episode that was taken from the service. */
        internal fun ofEpisode(id: String) = "episode-$id"

        /** Whether the person can bring this to the phone. Reports and what others share stay on the service. */
        fun canTake(item: ShelfItem) = item.away == ShelfItem.Away.OWN

        private val ShelfItem.there get() = copy(away = null)

        private fun copied(title: String) = title.firstPoints(280) + "（手机上的改动）"

        /** The service takes no control characters in a name. */
        private fun label(source: String) = source.map { if (Character.isISOControl(it) || it in "\u2028\u2029") ' ' else it }.joinToString("").firstPoints(200)

        /** Where both wrote, both are kept, those of the service first. Null when that is too long. */
        internal fun words(mine: String, theirs: String, base: String, limit: Int): String? = when {
            mine == theirs || theirs == base -> mine
            mine == base || mine in theirs -> theirs
            theirs in mine -> mine
            else -> (theirs + "\n\n" + mine).takeIf { it.codePointCount(0, it.length) <= limit }
        }
    }
}
