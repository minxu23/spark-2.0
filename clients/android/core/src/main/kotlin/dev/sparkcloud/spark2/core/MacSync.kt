package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.util.Base64
import java.util.UUID
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.yield
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement

/**
 * Brings the library of the person's own Mac to this phone, over the local network, and takes to it what was done here.
 *
 * First comes what the Mac has, then what was done here goes out. The rules are those of `MacSync.swift`, `MacUpload.swift` and
 * `MacStudies.swift`, and the Mac has to find no difference between an iPhone and this phone.
 *
 * Used from the main thread only, like the session that owns it.
 */
class MacSync internal constructor(internal val session: MobileSession, internal val library: LocalLibrary, internal val device: DeviceStore, internal val transport: Transport) {
    class Kept(val id: String, val title: String, /** The names of files that stayed on the Mac. Empty for an article that was changed on both sides. */ val files: List<String>)

    data class State(
        val isPaired: Boolean = false,
        /** The name of the Mac. */
        val name: String = "",
        /** Unix seconds of the last sync that went through. */
        val last: Long? = null,
        val isWorking: Boolean = false,
        val progress: Pair<Int, Int>? = null,
        /** The Mac reads its library for the first time and has not answered yet. */
        val isWaiting: Boolean = false,
        val problem: String? = null,
        /** The Mac did not answer. That is common, because it sleeps or is somewhere else. */
        val isAway: Boolean = false,
        /** Changed on both sides. */
        val held: List<Kept> = emptyList(),
        /** With files that are too large for this phone. */
        val left: List<Kept> = emptyList(),
        /** With something from here that the Mac could not take. */
        val unsent: List<Kept> = emptyList(),
        /** So much was thrown away here that the person is asked on the Mac first. */
        val isAsked: Boolean = false,
        val feeds: FeedState = FeedState(),
    )

    /** What the page says about the subscriptions. */
    data class FeedState(
        val isOn: Boolean = false,
        /** On both sides. */
        val shared: Int = 0,
        /** Whose address is a key, on the Mac and here. They stay where they are. */
        val secretThere: Int = 0,
        val secretHere: Int = 0,
        /** Which only the Mac can read. */
        val unreadable: Int = 0,
        val problem: String? = null,
    )

    internal val _state = MutableStateFlow(State(isPaired = device.load() != null))
    val state: StateFlow<State> = _state.asStateFlow()
    val isPaired get() = _state.value.isPaired

    /** What this phone and the Mac had in common about one article. */
    @Serializable
    internal data class Shared(
        /** The token of the text that was taken over. Empty when it is not known. */
        val text: String = "",
        /** The revision of the article here at that moment. Zero when it was changed here before. */
        val rev: Int = 0,
        val state: String = "",
        val base: MacShare.State? = null,
        /** The marks here, by the keys of the Mac. One that is no longer there was taken away here. */
        val marks: Map<String, String> = emptyMap(),
        /** Some marks found no place in the text that lies here. */
        val misses: Boolean = false,
        /** Files that stayed on the Mac. */
        val left: List<MacShare.Left>? = null,
        /** Both sides changed the text. That of this phone stays. */
        val isHeld: Boolean = false,
        /** It went into the trash because the Mac deleted it. */
        val isBuried: Boolean = false,
        /** It was thrown away here, and the Mac knows. */
        val isTrashed: Boolean = false,
        /** The digests of the title with the text and of the files when both sides had the same. */
        val content: String? = null,
        /** A request that may have arrived without an answer, by the digest of what it says. */
        val request: Request? = null,
        /** The same for how far the person read. */
        val readingRequest: Request? = null,
        /** What the Mac could not take, by the digest of what was tried. */
        val refused: String? = null,
        val missed: List<String>? = null,
        /** Marks, tags and thoughts that were not found here when both sides met. Whether a person took them away is not known, so they stay on the Mac. */
        val absent: List<String> = emptyList(),
    )

    @Serializable
    internal data class Request(val id: String, val digest: String)

    /** The Mac knows the phone id as an alias until its marks have arrived. */
    @Serializable
    internal data class Handoff(val same: String)

    @Serializable
    internal class Contents(
        var version: Int = 1,
        var library: String = "",
        var name: String = "",
        /** Set once everything of a list was taken over. */
        var stamp: String? = null,
        var last: Long? = null,
        var takesLarge: Boolean = false,
        var pairs: MutableMap<String, Shared> = mutableMapOf(),
        /** New articles that the Mac does not take, with their revision then. */
        var refused: MutableMap<String, Int> = mutableMapOf(),
        var handing: MutableMap<String, Handoff> = mutableMapOf(),
        /** Revisions that stay beside the Mac episode. */
        var merged: MutableMap<String, Int> = mutableMapOf(),
        /** Requests for articles that the Mac does not have yet. */
        var requests: MutableMap<String, Request> = mutableMapOf(),
        /**
         * Nothing of this library was here when both sides met, so all of it came from the Mac by itself and no cable brought any.
         * An article without a pair then lost it to a sudden end. What it lacks was never taken away here.
         */
        var beganEmpty: Boolean = false,
        /** The person wants the subscriptions of both sides alike. */
        var syncsFeeds: Boolean = false,
        /** The subscriptions here that both sides had, with every address that either knew them by. */
        var feeds: MutableMap<String, Set<String>> = mutableMapOf(),
        /** Those that the person left here since, by the same addresses. */
        var feedsLeft: List<Set<String>> = emptyList(),
        /** Last answer from the Mac for each subscription. */
        var shorts: MutableMap<String, Boolean> = mutableMapOf(),
    )

    internal var contents = Contents()
    private var isLoaded = false
    private var client: MacClient? = null
    private var round: Job? = null
    private var following: Job? = null

    internal val folder get() = File(library.root, "Mac")
    private val file get() = File(folder, "pairs.json")
    private val arriving get() = File(folder, "Incoming")

    private val limit get() = if (contents.takesLarge) MacShare.LARGEST_THERE else MacShare.LARGEST

    internal val _batches = MutableStateFlow(MacBatches())
    val batches = _batches.asStateFlow()
    internal var isBatchListLoaded = false

    init {
        load()
        loadBatches()
    }

    /** A phone that opens to the width of a tablet has room for files that a narrow one leaves on the Mac. */
    private var isRoomy = false
    var takesLarge: Boolean
        get() = contents.takesLarge
        set(value) {
            isRoomy = value
            if (!load() || value == contents.takesLarge) return
            // The list is gone through again, for the files that were left out.
            contents.takesLarge = value
            contents.stamp = null
            try { save() } catch (_: LocalLibrary.Problem) {}
        }

    /** Never writes over a file that it could not read. */
    internal fun load(): Boolean {
        if (isLoaded) return true
        val data = try { file.contents() } catch (_: IOException) { return false }
        if (data != null) {
            // A lost baseline can make a partial first sync look like local deletions.
            val read = decodeOrNull<Contents>(String(data)) ?: return false
            if (read.version != 1) return false
            contents = read
        }
        isLoaded = true
        _state.update { it.copy(name = contents.name, last = contents.last, feeds = FeedState(contents.syncsFeeds, contents.feeds.size)) }
        return true
    }

    private fun isDamaged(data: ByteArray) = decodeOrNull<Contents>(String(data)) == null &&
        ((decodeOrNull<JsonObject>(String(data))?.get("version") as? JsonPrimitive)?.content?.toIntOrNull() ?: 1) == 1

    /**
     * A record that makes no sense is laid aside when the person pairs again. Nothing in it is their own. Both sides are then compared
     * by what they have, and what one of them lacks does not count as deleted. One of a newer Spark, or that cannot be read now, stays.
     */
    private fun startAnew() {
        if (load()) return
        try {
            val data = file.contents() ?: return
            if (!isDamaged(data)) return
            File(folder, "pairs-damaged-${session.now()}.json").replace(data)
            contents = Contents(takesLarge = isRoomy)
            save()
            isLoaded = true
        } catch (_: IOException) {} catch (_: LocalLibrary.Problem) {}
    }

    internal fun save() {
        try {
            folder.makeFolder()
            file.replace(json.encodeToString(contents).toByteArray())
        } catch (_: IOException) {
            throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
        }
    }

    // Save a neutral baseline before clearing local notes. Never send the cleared
    // record as a deletion, even if the app stops between the two file writes.
    internal fun beforeClearingNotes(): Boolean {
        if (!load() || state.value.isWorking) return false
        val pairs = contents.pairs
        val stamp = contents.stamp
        contents.pairs = pairs.mapValuesTo(mutableMapOf()) { (_, pair) ->
            pair.copy(state = "?", marks = emptyMap(), base = pair.base?.copy(marks = emptyList(), reflection = "") ?: MacShare.State(),
                      misses = false, missed = null, absent = pair.absent.filter { it.startsWith("tag:") })
        }
        contents.stamp = null
        return try { save(); true } catch (_: LocalLibrary.Problem) {
            contents.pairs = pairs
            contents.stamp = stamp
            false
        }
    }

    // Pairing

    /** The Mac allowed this phone. One Mac at a time. */
    internal fun adopt(new: SavedDevice): Boolean {
        val old = device.load()
        if (old != null && old.token != new.token) {
            val former = MacClient(old.route, old.token, transport)
            session.scope.launch { try { former.leave() } catch (_: ReadingProblem) {} }
        }
        if (!device.save(new)) return false
        startAnew()
        round?.cancel()
        client = null
        _state.update { it.copy(isPaired = true, problem = null, isAway = false) }
        return true
    }

    /** The articles stay. False when the Mac did not hear of it. */
    suspend fun disconnect(): Boolean {
        val old = client ?: device.load()?.let { MacClient(it.route, it.token, transport) }
        rest()
        forget(null)
        if (old == null) return true
        return try { old.leave(); true } catch (problem: ReadingProblem) { problem.endsSession }
    }

    private fun forget(message: String?) {
        device.clear()
        client = null
        following?.cancel()
        following = null
        _state.update { State(problem = message, name = it.name, last = it.last, feeds = it.feeds) }
    }

    // When

    /** While Spark is open, the Mac is asked again every minute. That is one short question as long as nothing changed. */
    fun resume() {
        if (!isPaired || following?.isActive == true) return
        following = session.scope.launch {
            while (true) {
                run()
                delay(60_000)
            }
        }
    }

    /** Before the app sleeps. What is on its way goes on from there the next time. */
    fun rest() {
        following?.cancel()
        following = null
        round?.cancel()
    }

    suspend fun run() {
        while (true) {
            val running = round?.takeIf { !it.isCompleted } ?: break
            running.join()
            // One that was cut short when the app was left does not count.
            if (!running.isCancelled) return
        }
        if (!isPaired) return
        val task = session.scope.launch {
            if (transport is PersonalTransport) transport.round { work() } else work()
        }
        round = task
        _state.update { it.copy(isWorking = true) }
        // The caller can disappear while the session still owns the transfer.
        task.invokeOnCompletion {
            if (round === task) {
                round = null
                _state.update { it.copy(isWorking = false, progress = null, isWaiting = false) }
            }
        }
        task.join()
    }

    private suspend fun work() {
        if (!load()) {
            val damaged = try { file.contents()?.let(::isDamaged) == true } catch (_: IOException) { false }
            _state.update { it.copy(problem = if (damaged) "这部手机的同步记录坏了。请在 Mac 上重新扫码配对，两边的内容会重新比对，都不会删掉。"
                else "读不出这部手机的同步记录，已保留原文件。请检查存储空间或更新 Spark 后再试。") }
            return
        }
        if (client == null) {
            val saved = device.load() ?: return
            client = MacClient(saved.route, saved.token, transport)
        }
        val client = client ?: return
        try {
            val status = client.status()
            if (status.state != PairingStatus.State.ALLOWED) throw ReadingProblem(ReadingProblem.Kind.REFUSED, 403, "access_denied")
            _state.update { it.copy(isAway = false, problem = null) }
            var receipt: String? = null
            try {
                val (deferred, downloadOnly, supportsReading) = take(client)
                if (!downloadOnly && upload(client, deferred, supportsReading)) {
                    // The Mac's list is the same as before for it, not for this phone.
                    contents.stamp = null
                    take(client)
                }
                if (!downloadOnly) {
                    supersede()
                    feeds(client)
                    studies(client)
                    handOver(client)
                }
                // Parts of files that nobody asks for any more.
                if (contents.stamp != null) arriving.deleteRecursively()
                tell()
                if (downloadOnly) receipt = contents.stamp
            } catch (failure: Exception) {
                try { save() } catch (_: LocalLibrary.Problem) {}
                throw failure
            }
            val previous = contents.last
            if (contents.stamp != null && state.value.problem == null) contents.last = session.now()
            try {
                save()
            } catch (failure: LocalLibrary.Problem) {
                contents.last = previous
                throw failure
            }
            _state.update { it.copy(last = contents.last) }
            receipt?.let { stamp ->
                client.call<JsonObject>("download_done", fields("stamp" to text(stamp),
                    "held" to JsonPrimitive(state.value.held.size), "left" to JsonPrimitive(state.value.left.size)))
            }
        } catch (stopped: CancellationException) {
            throw stopped
        } catch (failure: ReadingProblem) {
            if (client !== this.client) return
            when {
                failure.isExpiry -> forget("这部手机和 Mac 已经超过30天没有联系。请重新扫码配对，已经同步的资料都还在。")
                failure.endsSession -> forget("Mac 上已经移除了这部手机。需要同步时请重新扫码，已经同步的资料都还在。")
                failure.kind == ReadingProblem.Kind.UNREACHABLE || failure.kind == ReadingProblem.Kind.LOST -> _state.update { it.copy(isAway = true) }
                else -> _state.update {
                    it.copy(problem = when {
                        failure.kind == ReadingProblem.Kind.CERTIFICATE -> "连到的电脑不是配对时的那一台，没有同步。"
                        failure.isRefusal(507) -> "Mac 的磁盘空间不够，这次没有同步完。"
                        failure.isRefusal(503) -> "Mac 上的资料库现在打不开。请在 Mac 上打开 Spark 看一下。"
                        else -> "Mac 的答复无法读取，请把两边的 Spark 都更新后再试。"
                    })
                }
            }
        } catch (problem: LocalLibrary.Problem) {
            _state.update { it.copy(problem = "没有存进这部手机，请检查剩余空间后重试。") }
        } catch (problem: IOException) {
            _state.update { it.copy(problem = "没有存进这部手机，请检查剩余空间后重试。") }
        }
    }

    // One round

    private fun fields(vararg pairs: Pair<String, JsonElement>) = JsonObject(pairs.toMap())
    private fun text(value: String) = JsonPrimitive(value)

    private suspend fun list(client: MacClient): MacShare.Library {
        while (true) {
            try {
                return client.call("library", fields("since" to text(contents.stamp.orEmpty()), "large" to JsonPrimitive(contents.takesLarge)))
            } catch (problem: ReadingProblem) {
                if (!(problem.isRefusal(503) && problem.reason == "preparing")) throw problem
                _state.update { it.copy(isWaiting = true) }
                delay(3000)
            }
        }
    }

    private suspend fun take(client: MacClient): Triple<Set<String>, Boolean, Boolean> {
        val list = list(client)
        list.dropped?.let { withContext(session.background) { library.removedPictures.keepMac(it) } }
        _state.update { it.copy(isWaiting = false) }
        if (list.library != contents.library) {
            val beganEmpty = library.all().none { it.origin == LocalLibrary.MAC }
            // Said yes to for another library, whose subscriptions would now be mixed with these.
            if (contents.library.isNotEmpty() && contents.syncsFeeds) {
                forgetFeeds()
                _state.update { it.copy(feeds = FeedState(problem = "Mac 换了资料库，订阅同步已经关掉。需要时再打开。")) }
            }
            // The same articles have the same names there, and are compared by what they are.
            contents.library = list.library
            contents.pairs = mutableMapOf()
            contents.refused = mutableMapOf()
            contents.handing.clear()
            contents.merged.clear()
            contents.requests = mutableMapOf()
            contents.stamp = null
            contents.beganEmpty = beganEmpty
            // Known before the first article arrives.
            save()
        }
        contents.name = list.name
        _state.update { it.copy(name = list.name) }
        val items = list.items ?: return Triple(emptySet(), list.downloadOnly, list.supportsReading)
        // Do not write back against an incomplete baseline, even if other rows succeeded.
        val deferred = take(items, if (list.downloadOnly) emptyList() else list.gone.orEmpty(), client)
        contents.stamp = list.stamp.takeIf { deferred.isEmpty() }
        if (deferred.isNotEmpty()) _state.update { it.copy(problem = "有${deferred.size}篇还没同步完，稍后会自动重试。") }
        return Triple(deferred, list.downloadOnly, list.supportsReading)
    }

    private suspend fun take(items: List<MacShare.Row>, gone: List<String>, client: MacClient): Set<String> {
        val deferred = mutableSetOf<String>()
        var saved = session.now()
        var changed = false
        fun keep(always: Boolean = false) {
            if (!always && session.now() - saved < 5) return
            save()
            saved = session.now()
        }
        // What is written here and what is remembered of it go together, also when the round is called off.
        for (id in gone) if (withContext(NonCancellable) { bury(id) }) changed = true

        // First what costs nothing, so that the number of the others is known.
        val wanted = mutableListOf<MacShare.Row>()
        items.filter { LocalLibrary.isName(it.id) }.forEachIndexed { index, row ->
            if (index % 50 == 0) yield()
            if (needs(row)) wanted += row
        }
        if (wanted.isNotEmpty()) _state.update { it.copy(progress = 0 to wanted.size) }
        wanted.forEachIndexed { index, row ->
            try {
                if (fetch(row, client)) changed = true else deferred += row.id
            } catch (problem: ReadingProblem) {
                when {
                    // Changed or deleted on the Mac in the meantime.
                    problem.isRefusal(404) -> deferred += row.id
                    // One article that cannot be handed out must not keep the others away.
                    problem.kind == ReadingProblem.Kind.UNREADABLE || problem.isRefusal(500) -> deferred += row.id
                    else -> throw problem
                }
            }
            _state.update { it.copy(progress = index + 1 to wanted.size) }
            keep()
            if ((index + 1) % 100 == 0) refresh()
        }
        keep(true)

        val known = items.associateBy { it.id }
        val states = items.filter { row -> contents.pairs[row.id]?.let { it.state != row.state && !it.isBuried } == true }.map { it.id }
        for (ids in states.chunked(MacShare.BATCH)) {
            val answer: MacShare.States = client.call("states", fields("ids" to JsonArray(ids.map(::JsonPrimitive))))
            val store = session.openLibrary()?.store ?: throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
            val pending = mutableMapOf<String, Shared>()
            for (id in ids) {
                val one = answer.items[id]
                val row = known[id]
                if (one == null || row == null) { deferred += id; continue }
                val pair = withContext(NonCancellable) { apply(one, row, store) }
                if (pair != null) pending[id] = pair
            }
            // A restart with a newer ledger than the notes would send the missing
            // highlights and flags back as deletions. Commit only after a durable batch.
            store.flushForMac()
            contents.pairs.putAll(pending)
            if (pending.isNotEmpty()) changed = true
            keep()
        }
        if (changed) refresh()
        return deferred
    }

    private suspend fun refresh() { session.openLibrary()?.let { it.store.touch(); it.refreshLists() } }

    // Texts

    /** Whether the article has to be asked for. What can be settled without the Mac is settled here. */
    private suspend fun needs(row: MacShare.Row): Boolean {
        val entry = library.entry(row.id)
            // Deleted here for good, or written by a newer Spark.
            ?: return library.deleted(row.id) == null && !library.isBroken(row.id)
        if (entry.origin != LocalLibrary.MAC) return false
        var pair = contents.pairs[row.id]
        if (!entry.archived && pair?.isBuried == true) {
            // Both sides brought it back, so there is nothing to send anew.
            pair = pair.copy(isBuried = false)
            contents.pairs[row.id] = pair
        }
        if (entry.archived) {
            // Only what this went through itself comes back by itself.
            if (pair?.isBuried != true) return false
            library.setArchived(row.id, false)
            // Its revision went on with the way back.
            val now = library.entry(row.id)?.rev
            pair = pair.copy(isBuried = false, rev = if (now != null && entry.rev == pair.rev) now else pair.rev)
            contents.pairs[row.id] = pair
        }
        if (pair != null) {
            val untouched = (library.entry(row.id)?.rev ?: entry.rev) == pair.rev
            if (pair.text == row.text) return untouched && contents.takesLarge && pair.left?.any { it.size <= limit } == true
            if (!untouched) {
                // The article may be the Mac's text already: Spark ended after writing it and before noting that.
                val own = library.digests(row.id)
                val known = row.known
                contents.pairs[row.id] = if (own != null && known != null && known.isCurrent && own.content == known.content && own.files == known.files)
                    pair.copy(text = row.text, rev = library.entry(row.id)?.rev ?: entry.rev, isHeld = false, content = own.content + own.files)
                else pair.copy(isHeld = true)
            }
            return untouched
        }
        // Never written again since it came. Whether it is the same is only seen with the article itself.
        val known = row.known ?: return true
        val own = library.digests(row.id) ?: return false
        // Nothing was ever done with it on the Mac, so whatever comes later is new.
        val beginning = if (row.state.isEmpty() || contents.beganEmpty) MacShare.State() else null
        if (own.content == known.content && own.files == known.files) {
            if (!known.isCurrent) return true
            contents.pairs[row.id] = Shared(text = row.text, rev = entry.rev, base = beginning, content = own.content + own.files)
        } else {
            // Never the present token of the Mac as the base of an upload: the older text here would take the place of a newer one there.
            // What both had says with an empty token that these are two texts. Something older that was known is no comparison.
            contents.pairs[row.id] = Shared(rev = 0, base = beginning, isHeld = true, content = if (known.isCurrent) known.content + known.files else null)
        }
        return false
    }

    /** False when the article here changed meanwhile. */
    private suspend fun fetch(row: MacShare.Row, client: MacClient): Boolean {
        val new: MacShare.Article = client.call("article", fields("id" to text(row.id), "large" to JsonPrimitive(contents.takesLarge)))
        // The names become names of files here.
        if (new.id != row.id || new.files.any { !DIGEST.matches(it.digest) || it.size !in 1..MacShare.LARGEST_THERE }) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
        val entry = library.entry(row.id)
        val known = new.known
        val isNew = row.id !in contents.pairs
        var pair = (contents.pairs[row.id] ?: Shared()).copy(left = new.left.ifEmpty { null })
        if (isNew && contents.beganEmpty) pair = pair.copy(base = MacShare.State())
        val own = if (entry == null) null else library.digests(row.id)
        if (entry != null && own != null) {
            if (own.content == known.content && own.files == known.files) {
                library.redescribe(new)
                contents.pairs[row.id] = pair.copy(text = new.text, rev = if (isNew || entry.rev == pair.rev) entry.rev else 0, isHeld = false, content = own.content + own.files)
                return true
            }
            // Nobody knows what it was like when it came. After the first revision somebody worked on it here.
            if (isNew && row.known == null && entry.rev > 1) {
                contents.pairs[row.id] = pair.copy(text = "", rev = 0, isHeld = true)
                return true
            }
        }
        val here = entry?.files.orEmpty().mapTo(HashSet()) { it.digest }
        val arrived = mutableMapOf<String, File>()
        for (one in new.files) if (one.digest !in here && one.digest !in arrived) arrived[one.digest] = download(one, row.id, client)
        coroutineContext.ensureActive()
        return withContext(NonCancellable) {
            val rev = library.receive(new, arrived, entry?.rev) ?: return@withContext false
            pair = pair.copy(text = new.text, rev = rev, isHeld = false, content = known.content + known.files, base = if (entry == null) MacShare.State() else pair.base)
            // The words of a mark may stand in this text.
            if (pair.misses) pair = pair.copy(state = "?", misses = false)
            contents.pairs[row.id] = pair
            if (entry == null && contents.syncsFeeds) replace(new)
            true
        }
    }

    /** Goes on where an earlier attempt stopped. */
    private suspend fun download(one: MacShare.File, id: String, client: MacClient): File {
        val place = File(arriving, one.digest)
        arriving.makeFolder()
        repeat(2) {
            var size = if (place.exists()) place.length() else 0L
            while (size < one.size) {
                val part = client.part("file", mapOf("id" to text(id), "digest" to text(one.digest), "offset" to JsonPrimitive(size)))
                if (part.isEmpty() || part.size > one.size - size) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                withContext(session.background) { RandomAccessFile(place, "rw").use { out -> out.seek(size); out.write(part) } }
                size += part.size
            }
            if (size == one.size && withContext(session.background) { digest(place) } == one.digest) return place
            // What lay there before may have been something else. Only one more attempt, from the beginning.
            place.delete()
        }
        throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
    }

    private fun digest(file: File): String {
        val sum = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { stream ->
            val buffer = ByteArray(1 shl 20)
            while (true) {
                val count = stream.read(buffer)
                if (count < 0) break
                sum.update(buffer, 0, count)
            }
        }
        return sum.digest().joinToString("") { "%02x".format(it) }
    }

    /** Deleted on the Mac. It lies in the trash here with its notes, unless its text was changed here. */
    private suspend fun bury(id: String): Boolean {
        val pair = contents.pairs[id] ?: return false
        val entry = library.entry(id) ?: return false
        if (pair.isBuried || entry.archived || entry.rev != pair.rev) return false
        library.setArchived(id, true)
        contents.pairs[id] = pair.copy(isBuried = true, isHeld = false)
        return true
    }

    // Marks, notes and choices

    /** Takes over what changed on the Mac since the last time. What was changed or taken away here stays so. */
    private suspend fun apply(one: MacShare.One, row: MacShare.Row, store: ReadingStore): Shared? {
        val pair = contents.pairs[row.id] ?: return null
        val entry = library.entry(row.id) ?: return null
        val state = one.state
        val key = ShelfItem.Key(ResourceKind.DOC, row.id)
        // Null when nobody knows what this article had when it came. Then nothing is taken away.
        val base = pair.base ?: state.first?.let { first ->
            MacShare.State(first.marks.map { (key, note) -> MacShare.Mark(key, "", 0, 0, note) }, first.reflection, first.tags, first.starred, first.later)
        }
        val unplaced = state.marks.filter { it.key !in pair.marks }
        val places: Map<String, Highlight> = if (unplaced.isEmpty()) emptyMap() else {
            val body = try { library.content(row.id).body } catch (problem: LocalLibrary.Problem) { if (problem.kind == LocalLibrary.Problem.Kind.MISSING || problem.kind == LocalLibrary.Problem.Kind.GONE) return null else throw problem }
            withContext(session.background) {
                val marked = MarkedText(body, entry.title)
                val now = session.now()
                unplaced.mapNotNull { mark -> marked.highlight(mark, now)?.let { mark.key to it } }.toMap()
            }
        }
        val old = base ?: MacShare.State()
        val before = old.marks.associateBy { it.key }
        val linked = pair.marks.toMutableMap()
        var misses = false
        val absent = pair.absent.toMutableList()
        fun noted(mark: Highlight, note: String, base: String): Highlight {
            val new = words(mark.note, note, base)
            return if (new == mark.note) mark else mark.copy(note = new, updated = session.now())
        }
        val kept = store.change(key, tells = false) { record ->
            val highlights = record.highlights.toMutableList()
            val used = linked.values.toMutableSet()
            for (mark in state.marks) {
                val id = linked[mark.key]
                if (id != null) {
                    val at = highlights.indexOfFirst { it.id == id }
                    if (at >= 0) highlights[at] = noted(highlights[at], mark.note, before[mark.key]?.note.orEmpty())
                    continue
                }
                // The cable brought it, or the person marked the same words here.
                // With another number of these words than on the Mac, nobody can say that it was taken away here.
                val place = places[mark.key]
                if (place == null) {
                    misses = true
                    continue
                }
                val same = highlights.indexOfFirst { have ->
                    have.id !in used && have.quote == mark.quote && place.paragraph == have.paragraph && place.leaf == have.leaf && place.start == have.start
                }
                if (same >= 0) {
                    linked[mark.key] = highlights[same].id
                    used += highlights[same].id
                    highlights[same] = noted(highlights[same], mark.note, before[mark.key]?.note.orEmpty())
                } else if (pair.base == null && before[mark.key] != null) {
                    // Only what a cable brought was surely here once, so it was taken away here.
                    // One that the Mac told of may still be waiting for its place.
                    linked[mark.key] = UUID.randomUUID().toString()
                    absent += mark.key
                } else {
                    linked[mark.key] = place.id
                    used += place.id
                    highlights += place
                }
            }
            val now = state.marks.mapTo(HashSet()) { it.key }
            for ((mark, id) in linked.toMap()) if (mark !in now) {
                val at = highlights.indexOfFirst { it.id == id }
                if (at >= 0 && highlights[at].note == before[mark]?.note.orEmpty()) highlights.removeAt(at)
                linked -= mark
            }
            if (pair.base == null) {
                absent += state.tags.filter { it in old.tags && it !in record.tags }.map { "tag:$it" }
                if (record.reflection.isEmpty() && state.reflection.isNotEmpty() && state.reflection == old.reflection) absent += "reflection"
            }
            val tags = ArticleTags.joined(record.tags, state.tags, old.tags.toSet())
            var new = record.copy(highlights = highlights, reflection = words(record.reflection, state.reflection, old.reflection))
            if (tags.toSet() != record.tags.toSet()) new = new.tagging { with(tags) }
            if (state.starred != old.starred || base == null && state.starred) new = new.copy(starred = if (state.starred) LocalFlag(true, false) else null)
            if (state.later != old.later || base == null && state.later) new = new.copy(later = if (state.later) LocalFlag(true, false) else null)
            val reading = state.reading
            val clock = session.now()
            if (reading == null || !reading.isValid(clock) || pair.text != row.text || pair.rev != entry.rev || pair.isHeld) new
            else {
                val own = record.personalReading
                when {
                    own == reading -> new.copy(pendingReading = false)
                    // What was read here while the Mac was away counts, also with a slow clock.
                    record.pendingReading && own != null -> if (own.updated > reading.updated) new else new.copy(personalReading = own.copy(updated = reading.updated + 1))
                    reading.updated > (record.readingForMac(clock)?.updated ?: 0) ->
                        new.copy(personalReading = reading, part = reading.fraction.toFloat(), moved = reading.updated / 1000, section = null, places = record.places - ReadingSection.BODY)
                    else -> new
                }
            }
        }
        if (!kept) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        return pair.copy(state = one.token, base = state.copy(first = null, reading = state.reading?.takeIf { it.isValid(session.now()) }), marks = linked, misses = misses, absent = absent)
    }

    /** What the person may want to know of, by title. */
    private suspend fun tell() {
        val both = mutableListOf<Kept>()
        val large = mutableListOf<Kept>()
        for ((id, pair) in contents.pairs.toMap()) {
            if (!pair.isHeld && pair.left == null) continue
            val entry = library.entry(id)?.takeIf { !it.archived } ?: continue
            if (pair.isHeld) both += Kept(id, entry.title, emptyList())
            pair.left?.let { files -> large += Kept(id, entry.title, files.map { it.name }) }
        }
        _state.update { it.copy(held = both.sortedBy { one -> one.title }, left = large.sortedBy { one -> one.title }) }
    }

    // From the phone to the Mac

    /** True when the Mac has something new, so that its list is worth another look. */
    private suspend fun upload(client: MacClient, deferred: Set<String>, supportsReading: Boolean): Boolean {
        val store = session.openLibrary()?.store ?: return false
        // Everything would look taken away.
        if (!store.isReadable()) {
            _state.update { it.copy(problem = "这台手机上的笔记暂时读不出来，这次没有把改动传给 Mac。") }
            return false
        }
        var sent = false
        val away = mutableListOf<Kept>()
        val states = store.states()
        _state.update { it.copy(isAsked = false) }
        // What a service has already must not go to the Mac as well.
        val atServices = library.heldByServices()
        for (entry in library.all()) {
            coroutineContext.ensureActive()
            if (entry.id in deferred || library.isHeldBack(entry.id)) continue
            fun miss() { away += Kept(entry.id, entry.title, emptyList()) }
            try {
                val pending = contents.handing[entry.id]
                if (pending != null) {
                    hand(entry, pending, store, client)
                    sent = true
                    continue
                }
                if (!entry.archived && contents.merged[entry.id] == entry.rev) miss()
                // A report that a model here made of the Mac's articles is the Mac's too, and has yet to get there.
                if (entry.origin == null || entry.origin == LocalLibrary.MAC && entry.sources != null && entry.id !in contents.pairs) {
                    if (!isWanted(entry, states[entry.id]) || atServices?.held?.contains(entry.id) == true || session.librarySync.value?.holds(entry.id) == true) continue
                    // It may have reached a service or not, or nobody can say. It waits, and the person sees that it does.
                    if (atServices == null || entry.id in atServices.sending) { miss(); continue }
                    if (create(entry, store, client)) sent = true else if (contents.refused[entry.id] == entry.rev) miss()
                    continue
                }
                var pair = contents.pairs[entry.id]
                if (entry.origin != LocalLibrary.MAC || pair == null) continue
                if (entry.archived) {
                    if (!pair.isBuried && !pair.isTrashed && pair.text.isNotEmpty() && trash(entry, pair, client)) sent = true
                    continue
                }
                if (pair.isTrashed || pair.isBuried) {
                    // Taken out of the trash again here. The Mac gets it anew. Revision zero says that it is to be sent.
                    contents.pairs[entry.id] = // What the Mac gets is new to it, so every mark and choice here is sent again, and none counts as taken away there.
                        pair.copy(isTrashed = false, isBuried = false, text = "", content = null, rev = 0,
                                  base = MacShare.State(), marks = emptyMap(), state = "", absent = emptyList(), missed = null)
                }
                if (change(entry, client)) sent = true
                if (supportsReading && reading(entry, store, client)) sent = true
                if (note(entry, store, client)) sent = true
                if (contents.pairs[entry.id]?.let { it.refused != null || it.missed != null } == true) miss()
            } catch (problem: ReadingProblem) {
                when {
                    // The Mac looks through its library again. The rest goes with the next round.
                    problem.isRefusal(503) && problem.reason == "preparing" -> {
                        _state.update { it.copy(problem = "Mac 正在整理资料库，这次没有同步完。稍后会自动重试。") }
                        break
                    }
                    // The Mac changed it at this moment, or has it no more. The next round knows more.
                    problem.isRefusal(409, 404) -> {
                        contents.stamp = null
                        _state.update { it.copy(problem = "Mac 上的资料有变化，这次没有同步完。稍后会自动重试。") }
                    }
                    // The trouble lies in this one article, and the others go on.
                    problem.isRefusal(400, 413, 500) -> miss()
                    else -> throw problem
                }
            } catch (problem: LocalLibrary.Problem) {
                if (problem.kind == LocalLibrary.Problem.Kind.MISSING) miss() else throw problem
            }
        }
        _state.update { it.copy(unsent = away) }
        save()
        return sent
    }

    /** Everything that the person collected or worked on. What a subscription brought and nobody touched stays here. */
    private fun isWanted(entry: LocalLibrary.Entry, state: LocalLibrary.State?): Boolean {
        if (entry.archived || contents.refused[entry.id] == entry.rev) return false
        if (entry.page != null && entry.page.reason == null) return false
        return isTouched(entry, state)
    }

    private suspend fun create(entry: LocalLibrary.Entry, store: ReadingStore, client: MacClient): Boolean {
        val whole = library.leaving(entry.id) ?: return false
        val digest = whole.digest + whole.fileDigest
        val request = contents.requests[entry.id]?.takeIf { it.digest == digest } ?: Request(UUID.randomUUID().toString(), digest)
        contents.requests[entry.id] = request
        val done = send(entry, whole, "", request.id, client)
        contents.requests -= entry.id
        if (done.outcome == "passed") {
            contents.refused[entry.id] = entry.rev
            if (done.same == null || !LocalLibrary.isName(done.same)) return false
            // Clip puts remarks and shared text before the link. A feed can put its own excerpt there.
            val annotated = entry.feed == null && entry.link != null &&
                whole.body.substringBefore("原网页：${entry.link}", "").isNotBlank()
            if (done.covers == true && !entry.isEdited && !annotated && (entry.rev == 1 || entry.rev == 2 && entry.writer != null)) {
                val pending = Handoff(done.same)
                contents.handing[entry.id] = pending
                save()
                hand(entry, pending, store, client)
            } else {
                contents.merged[entry.id] = entry.rev
                save()
            }
            return true
        }
        if (!library.claim(entry.id)) return false
        // Its marks and notes follow once the Mac has given it back.
        contents.pairs[entry.id] = Shared(rev = entry.rev, base = MacShare.State())
        save()
        return true
    }

    private suspend fun hand(entry: LocalLibrary.Entry, pending: Handoff, store: ReadingStore, client: MacClient) {
        val id = entry.id
        val key = ShelfItem.Key(ResourceKind.DOC, id)
        val same = pending.same
        fun finish(keep: Boolean) {
            contents.pairs.remove(id)
            contents.handing.remove(id)
            if (keep) contents.merged[id] = contents.refused.getValue(id)
            save()
        }
        if (entry.archived || entry.rev != contents.refused[id] || entry.hasWords || session.episodes?.state?.value?.job(id)?.isOpen == true ||
            library.deleted(same) != null || library.entry(same)?.archived == true) return finish(!entry.archived)

        // Keep the request and any accepted marks across a restart. Only the phone id is an alias on the Mac.
        val previous = contents.pairs.getOrPut(id) { Shared(text = id, rev = entry.rev, base = MacShare.State()) }
        if (previous.state == "?" || previous.missed != null) return finish(true)
        val was = store.record(key)
        try {
            note(entry, store, client)
        } catch (problem: ReadingProblem) {
            if (problem.isRefusal(404)) return finish(true)
            throw problem
        }
        val pair = contents.pairs[id]
        if (pair == null || pair.missed != null || pair.marks.size != was.highlights.size ||
            library.entry(id)?.rev != entry.rev) return finish(true)
        if (store.record(key) != was) return

        library.setArchived(id, true)
        store.change(ShelfItem.Key(ResourceKind.DOC, same), tells = false) { old ->
            val merged = old.copy(read = was.read ?: old.read)
            if (was.moved != null && (old.moved == null || was.moved > old.moved)) {
                merged.copy(moved = was.moved, stayed = was.stayed)
            } else merged
        }
        finish(false)
        refresh()
    }

    private suspend fun change(entry: LocalLibrary.Entry, client: MacClient): Boolean {
        var pair = contents.pairs[entry.id] ?: return false
        if (entry.rev == pair.rev && !pair.isHeld) return false
        // Compared without reading the files.
        val known = library.digests(entry.id) ?: return false
        val digest = known.content + known.files
        if (pair.content == digest) {
            // Only its place on the shelf changed. If the Mac has a newer text, nothing stands in its way.
            contents.pairs[entry.id] = pair.copy(rev = entry.rev, isHeld = false)
            return pair.isHeld
        }
        // Its text came to be before both sides met, and nobody knows from which one.
        if (pair.text.isEmpty() && pair.content != null || pair.refused == digest) return false
        val whole = library.leaving(entry.id) ?: return false
        val request = pair.request?.takeIf { it.digest == digest } ?: Request(UUID.randomUUID().toString(), digest)
        contents.pairs[entry.id] = pair.copy(request = request)
        val outcome = send(entry, whole, if (pair.isHeld) "" else pair.text, request.id, client).outcome
        pair = (contents.pairs[entry.id] ?: pair).copy(request = null)
        // The Mac has these words now, in the article or beside it. Its article takes the place of this one.
        contents.pairs[entry.id] = if (outcome == "passed") pair.copy(refused = digest) else pair.copy(text = "", rev = entry.rev, isHeld = false, refused = null, content = null)
        save()
        return outcome != "passed"
    }

    private suspend fun trash(entry: LocalLibrary.Entry, pair: Shared, client: MacClient): Boolean {
        val request = pair.request?.takeIf { it.digest == "trash" } ?: Request(UUID.randomUUID().toString(), "trash")
        contents.pairs[entry.id] = pair.copy(request = request)
        val done: MacShare.Done = client.call("change", payload(MacShare.Change(entry.id, request.id, pair.text, isTrash = true)))
        if (done.outcome == "asked") {
            _state.update { it.copy(isAsked = true) }
            return false
        }
        contents.pairs[entry.id] = pair.copy(isTrashed = true, request = null)
        save()
        return done.outcome == "written"
    }

    internal inline fun <reified T> payload(value: T) = MacShare.format.encodeToJsonElement(value) as JsonObject

    private suspend fun send(entry: LocalLibrary.Entry, whole: LocalLibrary.Leaving, base: String, request: String, client: MacClient): MacShare.Done {
        val files = whole.files.map { MacShare.File(it.name, it.digest, it.file.length()) to it.file }
        val change = payload(MacShare.Change(entry.id, request, base, false, whole.title, whole.body, entry.category, entry.source, entry.link, entry.author,
                                             entry.published, entry.created, entry.seconds, entry.summary, files.map { it.first }.filter { it.size > 0 }, entry.video, entry.audio))
        fits(change)
        // Written down first, so that the same request goes out again after a sudden end.
        save()
        for ((one, file) in files) if (one.size > 0) put(one, file, client)
        return client.call("change", change)
    }

    /** The Mac closes the connection on a larger request, which would look like a Mac that went away. */
    private fun fits(request: JsonObject) {
        if (request.toString().toByteArray().size > MacShare.REQUEST) throw ReadingProblem(ReadingProblem.Kind.REFUSED, 413)
    }

    @Serializable
    private class Size(val size: Long)

    private suspend fun put(one: MacShare.File, file: File, client: MacClient) {
        var offset = 0L
        var resets = 0
        while (offset < one.size) {
            val part = withContext(session.background) {
                val bytes = ByteArray(minOf(one.size - offset, MacShare.SENT.toLong()).toInt())
                try { RandomAccessFile(file, "r").use { it.seek(offset); it.readFully(bytes) } }
                catch (_: IOException) { throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.MISSING) }
                Base64.getEncoder().encodeToString(bytes)
            }
            val answer: Size = client.call("put", fields("digest" to text(one.digest), "size" to JsonPrimitive(one.size), "offset" to JsonPrimitive(offset), "data" to text(part)))
            if (answer.size <= offset) resets += 1
            if (resets >= 3 || answer.size !in 0..one.size) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
            offset = answer.size
        }
    }

    private fun ReadingStore.flushForMac() {
        flush()
        if (problem.value != null) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.DISK)
    }

    /** How far the person read. It goes only with a text that both sides have. */
    private suspend fun reading(entry: LocalLibrary.Entry, store: ReadingStore, client: MacClient): Boolean {
        val pair = contents.pairs[entry.id] ?: return false
        val base = pair.base ?: return false
        if (pair.text.isEmpty() || pair.rev != entry.rev || pair.isHeld || pair.state == "?") return false
        val key = ShelfItem.Key(ResourceKind.DOC, entry.id)
        val reading = store.record(key).readingForMac(session.now()) ?: return false
        if (reading.updated <= (base.reading?.updated ?: 0)) return false
        // An older Mac has to refuse this rather than take it for an empty article, so nothing of an article goes along.
        val digest = "reading:${pair.text}:${reading.updated}:${reading.fraction}"
        val request = pair.readingRequest?.takeIf { it.digest == digest } ?: Request(UUID.randomUUID().toString(), digest)
        contents.pairs[entry.id] = pair.copy(readingRequest = request)
        save()
        val done: MacShare.Done = client.call("change", fields("id" to text(entry.id), "base" to text(pair.text), "request" to text(request.id), "reading" to payload(reading)))
        contents.pairs[entry.id]?.let { contents.pairs[entry.id] = it.copy(readingRequest = null) }
        if (done.outcome != "written") return false
        store.change(key, shows = false, tells = false) { if (it.personalReading == reading) it.copy(pendingReading = false) else it }
        return true
    }

    private suspend fun note(entry: LocalLibrary.Entry, store: ReadingStore, client: MacClient): Boolean {
        val pair = contents.pairs[entry.id] ?: return false
        // Without a common beginning everything here would look new, and everything missing would look taken away.
        val base = pair.base ?: return false
        if (pair.text.isEmpty() || pair.state == "?") return false
        val record = store.record(ShelfItem.Key(ResourceKind.DOC, entry.id))
        val here = record.highlights.associateBy { it.id }
        val notes = linkedMapOf<String, MacShare.Words>()
        val removed = mutableListOf<String>()
        for (mark in base.marks) {
            val id = pair.marks[mark.key] ?: continue
            val own = here[id]
            if (own != null) { if (own.note != mark.note) notes[mark.key] = MacShare.Words(mark.note, own.note) } else if (mark.key !in pair.absent) removed += mark.key
        }
        val known = pair.marks.values.toHashSet()
        val new = record.highlights.filter { it.section == ReadingSection.BODY && it.id !in known && !it.quote.isNullOrEmpty() }
        // Persist the snapshot before resolving quotes (which can suspend).
        // Otherwise a crash after the reply can turn a new note into a deletion.
        if (new.isNotEmpty()) store.flushForMac()
        val added = if (new.isEmpty()) emptyList() else {
            val body = library.content(entry.id).body
            withContext(session.background) { surroundings(new, body, entry.title) }
        }
        // What was missing from the first moment on stays on the Mac.
        val starred = record.starred?.value == true
        val later = record.later?.value == true
        var note = MacShare.Note(
            entry.id, "", added, notes, removed,
            if (record.reflection != base.reflection && !(record.reflection.isEmpty() && "reflection" in pair.absent)) MacShare.Words(base.reflection, record.reflection) else null,
            record.tags.filter { it !in base.tags }, base.tags.filter { it !in record.tags && "tag:$it" !in pair.absent },
            starred.takeIf { it != base.starred }, later.takeIf { it != base.later })
        if (note.isEmpty) {
            if (pair.missed != null) contents.pairs[entry.id] = pair.copy(missed = null)
            return false
        }
        if (new.isEmpty()) store.flushForMac()
        val digest = fingerprint(MacShare.format.encodeToString(note).toByteArray())
        // The same thing found no place before.
        if (pair.missed?.firstOrNull() == digest) return false
        val request = pair.request?.takeIf { it.digest == digest } ?: Request(UUID.randomUUID().toString(), digest)
        contents.pairs[entry.id] = pair.copy(request = request)
        save()
        note = note.copy(request = request.id)
        val sent = payload(note)
        fits(sent)
        val answer: MacShare.Noted = client.call("note", sent)
        val missed = answer.missed.toSet()
        val now = contents.pairs[entry.id] ?: return false
        var agreed = now.base ?: return false
        val marks = agreed.marks.toMutableList()
        val linked = now.marks.toMutableMap()
        for (mark in note.added) if (mark.key !in missed) {
            marks += MacShare.Mark(mark.key, mark.quote, 0, 0, mark.note)
            linked[mark.key] = mark.id
        }
        for ((key, words) in note.notes) if (key !in missed) {
            val at = marks.indexOfFirst { it.key == key }
            if (at >= 0) marks[at] = marks[at].let { MacShare.Mark(it.key, it.quote, it.nth, it.count, words.new) }
        }
        for (key in note.removed) if (key !in missed) {
            marks.removeAll { it.key == key }
            linked -= key
        }
        agreed = agreed.copy(marks = marks)
        note.reflection?.let { if ("reflection" !in missed) agreed = agreed.copy(reflection = it.new) }
        if ("tags" !in missed) agreed = agreed.copy(tags = record.tags + base.tags.filter { it !in record.tags && "tag:$it" in now.absent })
        note.starred?.let { agreed = agreed.copy(starred = it) }
        note.later?.let { agreed = agreed.copy(later = it) }
        // Asked once more only when something else changed. What is left of it is known by its digest then.
        val rest = if (missed.isEmpty()) null else listOf(fingerprint(MacShare.format.encodeToString(left(note, missed)).toByteArray()))
        contents.pairs[entry.id] = now.copy(base = agreed, marks = linked, request = null, missed = rest)
        save()
        return true
    }

    /** What of a note is still to be sent, as the next round makes it. */
    private fun left(note: MacShare.Note, missed: Set<String>) = MacShare.Note(
        note.id, "", note.added.filter { it.key in missed }, note.notes.filterKeys { it in missed }, note.removed.filter { it in missed },
        note.reflection.takeIf { "reflection" in missed }, if ("tags" in missed) note.tagged else emptyList(), if ("tags" in missed) note.untagged else emptyList())

    private fun surroundings(marks: List<Highlight>, body: String, title: String): List<MacShare.NewMark> {
        val marked = MarkedText(body, title)
        return marks.mapNotNull { mark ->
            val quote = mark.quote ?: return@mapNotNull null
            val at = marked.passages.indexOfFirst { it.paragraph == mark.paragraph && it.leaf == mark.leaf }
            if (at < 0) return@mapNotNull null
            val words = marked.texts[at]
            val end = mark.start + quote.codePointCount(0, quote.length)
            if (mark.start < 0 || end > words.size) return@mapNotNull null
            MacShare.NewMark(mark.id, quote, words.text(maxOf(0, mark.start - 24), mark.start), words.text(end, minOf(words.size, end + 24)), mark.note)
        }
    }

    // The research projects

    /**
     * The research projects of this phone and of the Mac are kept alike. Each side hands over the lines of the log that the other
     * lacks, so nothing is written over. A record that both changed is kept twice, and the person says which one counts.
     */
    private suspend fun studies(client: MacClient) {
        val theirs: MacShare.Studies = try { client.call("research") } catch (problem: ReadingProblem) {
            // An older Spark on the Mac. The projects stay here until it is updated.
            if (problem.isRefusal(404)) return
            throw problem
        }
        val store = library.studies
        val name = contents.library
        if (name.isEmpty()) return
        val mine = withContext(session.background) { store.held() }.toMutableMap()
        val known = withContext(session.background) { store.synced(name) }
        val there = theirs.projects.associateBy { PhoneResearch.nameOfMac(it.id) }
        var brought = false
        for (id in (there.keys + mine.keys).sorted()) {
            coroutineContext.ensureActive()
            // Taken away on the Mac, or it belongs to another library. It stays on the phone.
            if (id !in there && (id in known || PhoneResearch.isFromMac(id))) continue
            val other = there[id]
            val macName = other?.id ?: PhoneResearch.macName(id)
            try {
                val have = mine[id]?.lines.orEmpty().associate { it.id to ResearchLog.mark(it.data) }
                val wanted = other?.lines.orEmpty().filter { have[it.key] != it.value }.keys.sorted()
                if (wanted.isNotEmpty()) {
                    val part: MacShare.StudyPart = client.call("research_get", fields("id" to text(macName), "lines" to JsonArray(wanted.map(::JsonPrimitive))))
                    withContext(session.background) { store.receive(id, part.lines.map { it.toByteArray() }, other?.lines?.keys.orEmpty()) }
                    brought = true
                }
                var batch = mutableListOf<String>()
                var size = 0
                suspend fun hand() {
                    if (batch.isEmpty()) return
                    client.call<MacShare.StudyPart>("research_put", fields("id" to text(macName), "lines" to JsonArray(batch.map(::JsonPrimitive))))
                    batch = mutableListOf()
                    size = 0
                }
                for (one in mine[id]?.lines.orEmpty()) {
                    if (other?.lines?.containsKey(one.id) == true) continue
                    if (size + one.data.size > MacShare.STUDY_BATCH) hand()
                    batch += String(one.data)
                    size += one.data.size
                }
                hand()
                // Texts after the lines, which say whether a text is still wanted.
                if (other != null || id in mine) mine[id] = withContext(session.background) { store.held(id) }
                val here = mine[id]?.texts.orEmpty()
                val far = other?.texts.orEmpty().toSet()
                for (digest in (far - here).sorted()) {
                    val part: MacShare.StudyPart = client.call("research_get", fields("id" to text(macName), "text" to text(digest)))
                    val data = part.text?.let { try { Base64.getDecoder().decode(it) } catch (_: IllegalArgumentException) { throw ReadingProblem(ReadingProblem.Kind.UNREADABLE) } } ?: continue
                    withContext(session.background) { store.receive(id, data) }
                    brought = true
                }
                for (digest in (here - far).sorted()) {
                    val data = withContext(session.background) { store.textData(id, digest) } ?: continue
                    client.call<MacShare.StudyPart>("research_put", fields("id" to text(macName), "text" to text(Base64.getEncoder().encodeToString(data))))
                }
                if (id in mine) withContext(session.background) { store.remember(id, name) }
            } catch (problem: ReadingProblem) {
                // The trouble lies in this one project, and the others go on.
                if (!problem.isRefusal(400, 404, 409, 413)) throw problem
            }
        }
        if (brought) session.studies.phoneChanged()
    }

    internal companion object {
        internal fun isTouched(entry: LocalLibrary.Entry, state: LocalLibrary.State?) =
            entry.feed == null || entry.writer != null || entry.isEdited || state != null && (state.starred || state.later || state.notes > 0 || state.tags.isNotEmpty())

        private val DIGEST = Regex("[0-9a-f]{64}")

        /** Where both wrote, both are kept. */
        fun words(mine: String, theirs: String, base: String): String = when {
            mine == theirs || theirs == base || theirs.isNotEmpty() && theirs in mine -> mine
            mine == base || mine in theirs -> theirs
            theirs.isEmpty() -> mine
            else -> theirs + "\n\n" + mine
        }
    }
}
