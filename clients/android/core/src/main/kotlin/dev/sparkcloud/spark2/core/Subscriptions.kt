package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.time.Instant
import java.util.UUID
import kotlin.math.abs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.encodeToString

/**
 * The subscriptions of this phone. It asks the sources itself, so no computer and no service is needed.
 * Every feed has a file of its own, written once its new articles are in the library. Use it from the main thread only.
 * The rules are those of `Subscriptions.swift`.
 */
class Subscriptions internal constructor(private val library: LocalLibrary, load: FeedSource.Load, private val session: MobileSession) {
    /** Off in Spark: what a subscription brings goes to the shelf at once. */
    fun requireSelection() { selection = true }
    private var selection = false
    private val confirmations = Mutex()
    /** Preserve exactly the feed entry that was previewed. The same stamp may be reused for edited text. */
    class Candidate internal constructor(val source: String, internal val entry: FeedItem) {
        val stamp get() = entry.stamp
        // Do not restore a checkmark onto changed content with the same feed GUID.
        val selectionKey get() = fingerprint((source.length.toString() + ":" + source + entry.toString()).toByteArray())
        val title get() = entry.title
        val preview get() = entry.text.take(500).trim().let {
            if (it.codePointCount(0, it.length) <= 160) it else it.substring(0, it.offsetByCodePoints(0, 160)) + "…"
        }
        internal fun matches(item: FeedItem) = item == entry
        override fun equals(other: Any?) = other is Candidate && source == other.source && entry == other.entry
        override fun hashCode() = 31 * source.hashCode() + stamp.hashCode()
    }
    fun candidates(feed: Feed) = feed.pending.map { Candidate(feed.id, it) }

    /** Keep the seen stamps so a skipped item stays out of subsequent checks. */
    suspend fun skip(chosen: Set<Candidate>) = confirmations.withLock {
        for ((id, choices) in chosen.groupBy { it.source }) {
            val current = feed(id) ?: continue
            val remaining = current.pending.filterNot { Candidate(id, it) in choices }
            if (remaining.size < current.pending.size && !save(current.copy(pending = remaining))) break
        }
    }

    /** Recheck membership after every suspension. Never restore a removed subscription. */
    suspend fun confirm(chosen: Set<Candidate>): Int = collectSelected(chosen).size

    data class Collected(val id: String, val title: String, val source: String, val category: String, val textGroup: String? = null)
    fun collectedGroups(records: List<Collected>) = records.groupBy { it.textGroup ?: it.id }.values.toList()

    suspend fun collectSelected(chosen: Set<Candidate>): List<Collected> = collectSnapshot(chosen.toList())

    private suspend fun collectSnapshot(chosen: List<Candidate>): List<Collected> = confirmations.withLock {
        if (BatchLimit.isLarge(chosen.size, session.batchDevice)) {
            _state.update { it.copy(problem = BatchLimit.message(session.batchDevice)) }
            return@withLock emptyList()
        }
        withContext(NonCancellable) {
            val added = mutableListOf<Collected>()
            for (choice in chosen) {
                val source = feed(choice.source) ?: continue
                val item = source.pending.firstOrNull(choice::matches) ?: continue
                try {
                    library.take(item, source, session.now())?.let { id -> added += Collected(id, item.title, source.title, source.kind,
                        item.text.trim().takeIf { item.isWhole && !item.isEpisode && it.length >= 80 }?.let { fingerprint(it.toByteArray()) }) }
                } catch (problem: LocalLibrary.Problem) {
                    _state.update { it.copy(problem = problem.words) }
                    break
                }
                val current = feed(source.id) ?: continue
                if (!save(current.copy(pending = current.pending - item))) break
            }
            if (added.isNotEmpty()) { finish(); count() }
            added
        }
    }

    data class Progress(val done: Int, val total: Int)

    data class State(
        val feeds: List<Feed> = emptyList(),
        val loaded: Boolean = false,
        /** Set while the sources are asked. */
        val progress: Progress? = null,
        /** What the last round brought. */
        val result: String? = null,
        /** When that was. */
        val told: Long? = null,
        val problem: String? = null,
        val damaged: Int = 0,
        /** How many articles there are of every source, by its name. */
        val tallies: Map<String, LocalLibrary.Tally> = emptyMap(),
        /** Whether opening Spark asks the sources when an hour has passed. */
        val isAutomatic: Boolean = true,
    ) {
        val failed get() = feeds.filter { !it.paused && it.failure != null }
        /** All sources were asked since then. Null while one was never asked. */
        val lastChecked get() = if (feeds.any { it.attempted == null }) null else feeds.minOfOrNull { it.attempted!! }
        val groups: List<String> get() = feeds.map { it.group }.filter { it.isNotEmpty() }.distinct().sortedWith(NameOrder())

        fun tally(feed: Feed) = tallies[feed.title]
        /** Two of the same name share their articles, which count once. */
        fun unread(feeds: List<Feed> = this.feeds) = feeds.map { it.title }.distinct().sumOf { tallies[it]?.unread ?: 0 }

        /** Those of the same rank go by their names. */
        fun sorted(feeds: List<Feed>, order: Order): List<Feed> = when (order) {
            Order.NAME -> feeds
            Order.NEWEST -> feeds.sortedByDescending { tally(it)?.latest ?: 0 }
            Order.UNREAD -> feeds.sortedByDescending { tally(it)?.unread ?: 0 }
        }
    }

    enum class Order(val title: String) { NEWEST("按最近更新"), NAME("按名称"), UNREAD("未读多的在前") }

    /** What was found at an address, before the person adds it. */
    class Offer internal constructor(val title: String, val kind: String, val recent: List<String>, internal val address: String, internal val found: FeedSource.Found)

    class Listing internal constructor(internal val feeds: List<FeedSource.Listed>, val known: Int, val left: Int) {
        /** Not yet on this phone. */
        val count get() = feeds.size
    }

    /** The words are shown to the person. */
    class Refused(val words: String) : Exception(words)

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val source = FeedSource(load)
    suspend fun videoName(video: String) = source.videoName(video)
    private val folder = File(library.root, "Feeds")
    private val files = Mutex()
    /** As the files have them. */
    private val stored = mutableMapOf<String, Feed>()
    private class Round { lateinit var job: Job; /** The sources that it asked so far. */ val done = mutableSetOf<String>() }
    private var round: Round? = null
    /** When the person stopped a round, and how often. */
    private var stopped: Long? = null
    private var stops = 0
    /** When each source was asked, also when that could not be stored. */
    private val tried = mutableMapOf<String, Long>()

    private fun feed(id: String) = state.value.feeds.firstOrNull { it.id == id }
    private suspend fun <T> disk(run: () -> T): T = withContext(Dispatchers.IO + NonCancellable) { run() }

    // Files

    private fun file(id: String) = File(folder, "$id.json")

    /** False when they cannot be read. Nothing is changed then, so no subscription can be taken for missing. */
    suspend fun open(): Boolean {
        if (state.value.loaded) return true
        if (!read()) return false
        // The app may have ended while the articles got a new name.
        try { follow() } catch (_: LocalLibrary.Problem) {}
        return true
    }

    private suspend fun follow() { while (library.follow(state.value.feeds)) Unit }

    private suspend fun read(): Boolean = files.withLock {
        if (state.value.loaded) return true
        try {
            val new = disk {
                val list = if (folder.exists()) folder.listFiles() ?: throw IOException("closed") else emptyArray()
                val found = mutableListOf<Feed>()
                var broken = 0
                for (file in list) if (file.name.endsWith(".json") && !file.name.startsWith(".")) {
                    val feed = decodeOrNull<Feed>(String(file.contents() ?: continue))
                    if (feed == null || file.name != feed.id + ".json") broken += 1
                    else found += if (feed.legacySkip) feed.copy(legacySkip = false, shortsChoice = true) else feed
                }
                val words = File(folder, "result").contents()?.let { String(it) }
                State(found.sortedWith(byName()), true, damaged = broken, result = words?.substringAfter('\n'), told = words?.substringBefore('\n')?.toLongOrNull(), isAutomatic = !File(folder, "manual").exists())
            }
            new.feeds.forEach { stored[it.id] = it }
            _state.update { if (it.result == null) new.copy(tallies = it.tallies) else new.copy(result = it.result, told = it.told, tallies = it.tallies) }
            true
        } catch (_: IOException) {
            _state.update { it.copy(problem = "订阅暂时读不出来，内容仍在这台设备上。请稍后再试。") }
            false
        }
    }

    private fun byName(): Comparator<Feed> = compareBy<Feed, String>(NameOrder()) { it.title }.thenBy { it.id }

    /** The screen has it at once. The file follows in the order of the changes. */
    private suspend fun save(feed: Feed): Boolean {
        _state.update { now -> now.copy(feeds = (now.feeds.filter { it.id != feed.id } + feed).sortedWith(byName())) }
        return files.withLock {
            // Left meanwhile.
            if (feed(feed.id) == null) return true
            try {
                disk {
                    folder.makeFolder()
                    file(feed.id).replace(json.encodeToString(feed).toByteArray())
                }
                stored[feed.id] = feed
                true
            } catch (_: IOException) {
                _state.update { it.copy(problem = UNSAVED,
                    // What the screen shows is what the file says.
                    // A later change is still to be written.
                    feeds = if (it.feeds.none { one -> one === feed }) it.feeds else (it.feeds.filter { one -> one !== feed } + listOfNotNull(stored[feed.id])).sortedWith(byName())) }
                false
            }
        }
    }

    private suspend fun tell(result: String) {
        val now = session.now()
        _state.update { it.copy(result = result, told = now) }
        try {
            disk {
                folder.makeFolder()
                File(folder, "result").replace("$now\n$result".toByteArray())
            }
        } catch (_: IOException) {}
    }

    suspend fun setAutomatic(on: Boolean) {
        _state.update { it.copy(isAutomatic = on) }
        files.withLock {
            try {
                disk {
                    folder.makeFolder()
                    File(folder, "manual").run { if (on) delete() else createNewFile() }
                }
            } catch (_: IOException) { _state.update { it.copy(problem = "这个选择没有存下，请检查剩余空间。", isAutomatic = !on) } }
        }
    }

    /** The articles of these sources that were not read, for writing summaries of them. */
    suspend fun unread(sources: Set<String>): List<String> {
        val local = session.openLibrary() ?: return emptyList()
        return try { library.unread(sources, local.store.states(), local.guests?.snapshot()) } catch (_: LocalLibrary.Problem) { emptyList() }
    }

    fun forgetProblem() = _state.update { it.copy(problem = null) }

    /** Counts the articles again. */
    suspend fun count() {
        val local = session.openLibrary() ?: return
        val new = try { library.tallies(local.store.states(), local.guests?.snapshot()) } catch (_: LocalLibrary.Problem) { return }
        _state.update { if (it.tallies == new) it else it.copy(tallies = new) }
    }

    // Adding and changing

    private fun known(address: String) = state.value.feeds.firstOrNull { it.address == address || it.feed == address }

    /** Asks the address what it offers. Nothing is kept yet. */
    suspend fun look(text: String): Offer {
        if (!open()) throw Refused(state.value.problem.orEmpty())
        val address = FeedSource.address(text) ?: throw Refused("请输入一个完整的网址。")
        val found = try { withContext(session.background) { source.find(address) } } catch (stopped: CancellationException) { throw stopped } catch (problem: Exception) {
            throw Refused(FeedSource.message(problem))
        }
        (known(address) ?: known(found.address))?.let { throw Refused("已经订阅了「${it.title}」。") }
        return Offer(found.title.firstPoints(TITLE), found.kind, found.items.take(5).map { it.title }, address, found)
    }

    private fun new(title: String, kind: String, group: String, address: String, start: Int) =
        Feed(UUID.randomUUID().toString().uppercase(), title.trim().ifEmpty { WebAddress.host(address).orEmpty() }.firstPoints(TITLE), kind, group.trim(), address = address, added = session.now(), start = start)

    fun feed(offer: Offer): Feed? = known(offer.address)

    /** Subscribes to what was found and takes the latest articles. */
    suspend fun add(offer: Offer, title: String, kind: String, group: String, start: Int, updates: Boolean = true): Boolean = withContext(NonCancellable) {
        // It has just been asked, so opening Spark must not ask it again while its articles are written.
        val feed = new(title.ifBlank { offer.title }, if (kind in Feed.KINDS) kind else offer.kind, group, offer.address, if (updates) start else 0).copy(feed = offer.found.address, attempted = session.now())
        val found = if (feed.skipsShorts && offer.found.isChannelUploads) {
            try {
                withContext(session.background) { source.find(offer.found.address, skipsShorts = true) }
            } catch (stop: CancellationException) { throw stop }
            catch (problem: Exception) {
                _state.update { it.copy(problem = FeedSource.message(problem)) }
                return@withContext false
            }
        } else offer.found
        if (!open() || known(feed.address) != null || known(offer.found.address) != null || !save(feed)) return@withContext false
        try { follow() } catch (_: LocalLibrary.Problem) {}
        val new = receive(found, feed.id)
        if (new.problem != null) _state.update { it.copy(problem = new.problem) }
        if (!updates) {
            val current = feed(feed.id) ?: return@withContext false
            if (!save(current.copy(paused = true))) return@withContext false
        }
        tell(if (!updates) "已添加「${feed.title}」，不自动更新。" else if (selection) "已添加订阅，${new.count}项待选。" else summary(new.count, 0, emptyList(), 1))
        if (!selection) finish()
        true
    }

    class Entry internal constructor(internal val item: FeedItem, val isCollected: Boolean) {
        val id get() = item.stamp
        val title get() = item.title
        val published get() = item.published
    }

    data class Catalogue(val feed: String, val entries: List<Entry>, val isPartial: Boolean) {
        fun markCollected(ids: Set<String>) = copy(entries = entries.map {
            if (it.id in ids) Entry(it.item, true) else it
        })
    }

    suspend fun catalogue(id: String): Catalogue {
        if (!open()) throw Refused(state.value.problem.orEmpty())
        val owner = feed(id) ?: throw Refused("这个订阅已取消。")
        return try {
            val whole = withContext(session.background) { source.everything(owner) }
            val fresh = library.uncollected(whole.items, owner).mapTo(hashSetOf()) { it.stamp }
            Catalogue(id, whole.items.distinctBy { it.stamp }.map { Entry(it, it.stamp !in fresh) }, whole.isPartial)
        } catch (stop: CancellationException) { throw stop }
        catch (problem: LocalLibrary.Problem) { throw Refused(problem.words) }
        catch (problem: Exception) { throw Refused(FeedSource.message(problem)) }
    }

    data class CollectionResult(val articles: List<String>, val created: Int, val left: Int, val taken: Set<String>)

    /** A deliberate selection never starts automatic episode processing. */
    suspend fun collect(entries: List<Entry>, id: String): CollectionResult = confirmations.withLock {
        if (BatchLimit.isLarge(entries.size, session.batchDevice)) {
            _state.update { it.copy(problem = BatchLimit.message(session.batchDevice)) }
            return@withLock CollectionResult(emptyList(), 0, entries.size, emptySet())
        }
        forgetProblem()
        val articles = mutableListOf<String>()
        val taken = mutableSetOf<String>()
        var created = 0
        var left = 0
        val now = session.now()
        for ((place, entry) in entries.withIndex()) {
            if (!currentCoroutineContext().isActive) break
            val owner = feed(id) ?: break
            val at = minOf(entry.published ?: (now - 8 * 86_400 - place), now)
            val receipt = try { library.accept(entry.item, owner, at) }
            catch (problem: LocalLibrary.Problem) {
                _state.update { it.copy(problem = problem.words) }
                break
            }
            if (receipt == null) {
                left++
                continue
            }
            articles += receipt.id
            taken += entry.id
            if (receipt.created) created++
        }
        feed(id)?.let { current ->
            val seen = current.seen.toHashSet()
            val marks = entries.filter { it.id in taken }.flatMap { it.item.stamps }.filter { seen.add(it) }
            if (marks.isNotEmpty()) save(current.copy(seen = marks + current.seen))
        }
        if (created > 0) { finish(); count() }
        CollectionResult(articles, created, left, taken)
    }

    suspend fun readPages(ids: List<String>) {
        session.openLibrary()?.clipper?.readFirst(ids)
    }

    /** Reads a list from another app or from Spark 1.0. Nothing is kept yet. Null when the file holds no such list. */
    suspend fun listing(data: ByteArray): Listing? {
        if (!open()) return null
        val list = withContext(session.background) { FeedSource.list(data) } ?: return null
        val new = list.feeds.filter { known(it.address) == null }
        return Listing(new, list.feeds.size - new.size, list.left)
    }

    /** Subscribes to a whole list. The sources are asked afterwards, some at a time. */
    suspend fun add(listing: Listing, start: Int) {
        if (!open()) return
        var left = listing.feeds.size
        withContext(NonCancellable) {
            for (row in listing.feeds) if (known(row.address) == null && !save(new(row.title, row.kind, row.group, row.address, start))) break else left -= 1
            try { follow() } catch (_: LocalLibrary.Problem) {}
        }
        if (left > 0) _state.update { it.copy(problem = "只导入了${listing.feeds.size - left}个订阅，还有${left}个没有存下。请清出空间后再导入一次。") }
        session.work { ask(state.value.feeds.filter { it.checked == null }.map { it.id }.toSet()) }
    }

    suspend fun change(id: String, title: String, kind: String, group: String, skipsShorts: Boolean? = null, paused: Boolean? = null, manual: Boolean? = null) = withContext(NonCancellable) {
        val old = feed(id) ?: return@withContext
        val name = title.trim().firstPoints(TITLE).ifEmpty { old.title }
        if (!save(old.copy(title = name, kind = if (kind in Feed.KINDS) kind else old.kind, group = group.trim(), shortsChoice = skipsShorts?.takeIf { it != old.skipsShorts } ?: old.shortsChoice, paused = paused ?: old.paused, manual = manual ?: old.manual))) return@withContext
        try { follow() } catch (problem: LocalLibrary.Problem) { _state.update { it.copy(problem = problem.words) } }
        val folded = session.openLibrary()?.folded
        if (folded != null && old.title in folded.names.value) {
            folded.set(name, true)
            if (state.value.feeds.none { it.title == old.title }) folded.set(old.title, false)
        }
        session.openLibrary()?.refreshLists()
        Unit
    }

    /** Takes over a subscription of the person's own Mac. What its source shows already is old, because the Mac hands its own articles over. */
    internal suspend fun bring(row: MacShare.Feed): Feed? {
        val address = row.addresses.firstOrNull()?.let(FeedSource::address) ?: return null
        val feed = new(row.title, if (row.kind in Feed.KINDS) row.kind else Feed.KINDS.first(), row.group, address, 0)
            .copy(macShorts = row.shorts, manual = row.manual == true, macManual = row.manual)
        return if (save(feed)) feed else null
    }

    /** What the Mac says about checking this one. With [offered] this device has just given it to the Mac, whose first word is not a choice. */
    internal suspend fun follow(id: String, macManual: Boolean?, offered: Boolean = false) {
        val old = feed(id) ?: return
        if (macManual == null || old.macManual == macManual) return
        // Nor does its first word, when that is "on its own", undo "by hand" chosen here.
        val takes = !offered && (macManual || old.macManual != null)
        save(old.copy(macManual = macManual, manual = if (takes) macManual else old.manual))
    }

    internal suspend fun followShorts(id: String, skips: Boolean): Boolean {
        val old = feed(id) ?: return false
        return save(old.copy(macShorts = skips, shortsChoice = old.shortsChoice?.takeIf { it == skips }))
    }

    /** The articles stay in the library. [tells] is false for what the Mac said itself. */
    suspend fun remove(id: String, tells: Boolean = true) {
        val feed = feed(id)
        files.withLock {
            try {
                disk { java.nio.file.Files.deleteIfExists(file(id).toPath()) }
                stored -= id
                _state.update { now -> now.copy(feeds = now.feeds.filter { it.id != id }) }
                if (tells && feed != null) session.mac?.left(feed)
            } catch (_: IOException) {
                _state.update { it.copy(problem = "没有退订成功，请再试一次。") }
                return
            }
        }
        session.episodes?.dropAutomatic(id)
    }

    // Checking

    /** Asks the sources that were not asked for an hour, when the person wants that. */
    suspend fun checkIfDue(now: Long = session.now()) {
        fun isRecent(moment: Long?) = moment != null && abs(now - moment) < HOUR
        // What an older version left waiting goes to the shelf, also when nothing is asked.
        if (round == null && open() && hasBacklog()) ask(emptySet())
        // A round that is going on asks them, or was stopped on purpose.
        if (round != null || isRecent(stopped) || !open() || !state.value.isAutomatic || round != null) return
        val due = state.value.feeds.filter { !it.paused && !it.manual && !isRecent(it.attempted) && !isRecent(tried[it.id]) }.map { it.id }.toSet()
        if (due.isEmpty()) return
        val (times, last) = disk { begun() }
        if (round != null) return
        // One of them may end the app every time. It must stay possible to open Spark.
        if (times >= 3 && abs(now - last) < 24 * HOUR) {
            _state.update { it.copy(problem = "前几次检查订阅时 Spark 意外中断，先不自动检查。可以在订阅页逐个检查。") }
            return
        }
        ask(due)
    }

    /** Waits for the round that is going on. */
    internal suspend fun settled() { round?.job?.join() }

    /** The app leaves the screen. When it ends from now on, no source is to blame. */
    internal fun leave() { File(folder, "begun").delete() }

    /** How many rounds in a row began and never ended, and when the last one began. */
    private fun begun(): Pair<Int, Long> = try {
        val words = File(folder, "begun").contents()?.let { String(it) }?.split(' ')?.mapNotNull { it.toLongOrNull() }
        if (words?.size == 2) words[0].toInt() to words[1] else 0 to 0L
    } catch (_: IOException) { 0 to 0L }

    /** Asks these sources, or all of them. What a round that is going on asks is not asked twice. */
    suspend fun check(ids: Set<String>? = null) {
        forgetProblem()
        ask(ids)
    }

    private suspend fun ask(ids: Set<String>?) {
        if (!open()) return
        val before = stops
        var rest = ids ?: state.value.feeds.map { it.id }.toSet()
        while (true) {
            val going = round ?: break
            going.job.join()
            if (round === going) round = null
            // That was meant for everything that waited.
            if (stops != before) return
            rest = rest - going.done
        }
        if (rest.isEmpty() && !hasBacklog()) return
        val new = Round()
        round = new
        // It begins also when it is stopped at once, or the round would never be taken away.
        @OptIn(ExperimentalCoroutinesApi::class)
        new.job = session.scope.launch(start = CoroutineStart.ATOMIC) {
            try { run(rest, new) } finally {
                round = null
                _state.update { it.copy(progress = null) }
            }
        }
        new.job.join()
    }

    fun stop() {
        val going = round ?: return
        stopped = session.now()
        stops += 1
        going.job.cancel()
    }

    private fun hasBacklog() = !selection && state.value.feeds.any { it.pending.isNotEmpty() }

    /**
     * Older versions kept new items back until the person chose them. They go to the shelf, also those of paused sources.
     * Nobody asked for a transcript or a summary of them, so none is made. What cannot be stored goes on waiting.
     */
    private suspend fun shelveBacklog(): Int = if (!hasBacklog()) 0 else confirmations.withLock {
        withContext(NonCancellable) {
            var count = 0
            for (id in state.value.feeds.map { it.id }) {
                val waiting = feed(id)?.pending.orEmpty()
                if (waiting.isEmpty()) continue
                val done = mutableSetOf<FeedItem>()
                var stored = 0
                var problem: String? = null
                for ((place, item) in waiting.withIndex()) {
                    // Left meanwhile.
                    val source = feed(id) ?: break
                    if (source.skipsShorts && item.isShort) {
                        done += item
                        continue
                    }
                    val at = session.now() - place
                    try {
                        if (library.take(item, source, minOf(item.published ?: at, at)) != null) stored += 1
                        done += item
                    } catch (trouble: LocalLibrary.Problem) {
                        problem = trouble.words
                        break
                    }
                }
                count += stored
                val now = feed(id)
                if (now != null && done.isNotEmpty() && !save(now.copy(pending = now.pending.filterNot { it in done }, arrived = if (stored > 0) session.now() else now.arrived))) break
                if (problem != null) {
                    _state.update { it.copy(problem = problem) }
                    break
                }
            }
            if (count > 0) try { follow() } catch (_: LocalLibrary.Problem) {}
            count
        }
    }

    private suspend fun run(ids: Set<String>, round: Round) {
        val shelved = shelveBacklog()
        val asked = state.value.feeds.filter { !it.paused && it.id in ids && (!it.manual || ids.size == 1) }
        if (asked.isEmpty()) {
            if (shelved > 0) withContext(NonCancellable) {
                tell(summary(shelved, 0, emptyList(), 1))
                finish()
            }
            return
        }
        _state.update { it.copy(progress = Progress(0, asked.size)) }
        withContext(NonCancellable) {
            try { disk { folder.makeFolder(); File(folder, "begun").replace("${begun().first + 1} ${session.now()}".toByteArray()) } } catch (_: IOException) {}
        }
        var new = shelved
        var left = 0
        var done = 0
        val failed = mutableListOf<String>()
        var isOffline = false
        var isStopped = false
        /** Why nothing more can be stored. Asking the others would only cost data. */
        var problem: String? = null
        try {
            coroutineScope {
                val (videos, others) = asked.partition { feed ->
                    feed.places.any { WebAddress.host(it) in FeedSource.YOUTUBE }
                }
                val youtube = videos.iterator()
                val rest = others.iterator()
                repeat(6) { worker ->
                    launch {
                        while (!isOffline && problem == null) {
                            val feed = when {
                                worker == 0 && youtube.hasNext() -> youtube.next()
                                rest.hasNext() -> rest.next()
                                else -> break
                            }
                            if (feed(feed.id)?.paused != false) continue
                            try {
                                val whole = feed.wholeAt == null || abs(session.now() - feed.wholeAt) >= 24 * HOUR
                                val found = withContext(session.background) { source.read(feed, whole) }
                                // What was begun is finished, or articles would come without being remembered.
                                val taken = withContext(NonCancellable) { receive(found, feed.id) }
                                new += taken.count
                                left += taken.left
                                taken.problem?.let { problem = it }
                            } catch (stopped: CancellationException) {
                                throw stopped
                            } catch (_: PageReader.Offline) {
                                isOffline = true
                            } catch (trouble: Exception) {
                                val words = FeedSource.message(trouble)
                                feed(feed.id)?.let {
                                    withContext(NonCancellable) { save(it.copy(failure = words, attempted = session.now())) }
                                    failed += it.title
                                }
                            }
                            if (!isOffline) {
                                tried[feed.id] = session.now()
                                round.done += feed.id
                            }
                            done += 1
                            _state.update { it.copy(progress = Progress(done, asked.size)) }
                        }
                    }
                }
            }
        } catch (_: CancellationException) { isStopped = true }
        withContext(NonCancellable) {
            disk { File(folder, "begun").delete() }
            problem?.let { words -> _state.update { it.copy(problem = words) } }
            val begin = if (isStopped) "已停止。" else if (isOffline) "没有网络，连上后再检查。" else if (problem != null) "空间不足，新内容没有存完。" else ""
            val name = if (asked.size == 1 && state.value.feeds.size > 1) "「${asked[0].title}」" else ""
            tell(begin + if ((isOffline || isStopped || problem != null) && new == 0) "" else if (failed.size == asked.size && asked.size == 1) "没有打开「${asked[0].title}」。" else if (selection) "${new}项新增待选，${failed.size}个来源检查失败。" else name + summary(new, left, failed, asked.size))
            if (new > 0 && !selection) finish()
        }
    }

    private class Taken(val count: Int, val left: Int, val problem: String? = null)
    private class Plan(val wanted: List<FeedItem>, val rest: List<FeedItem>, val passed: List<String>, /** Something stands there that was seen before. */ val isAnchored: Boolean)

    /** What of this is new. A long feed takes a while. */
    private fun plan(found: FeedSource.Found, feed: Feed): Plan {
        val isFirst = feed.checked == null
        val old = feed.seen.toHashSet()
        val known = HashSet<String>()
        val passed = mutableListOf<String>()
        val new = mutableListOf<FeedItem>()
        // A list without dates may reach further back than the feed did. What stands below something known is old.
        val edge = if (isFirst || !found.isNewestFirst) -1 else found.items.indexOfFirst { it.stamps.any(old::contains) }
        found.items.forEachIndexed { place, item ->
            if (item.stamps.any { it in old || it in known }) return@forEachIndexed
            known += item.stamps
            // A source that changes its marks or shows more of its past brings nothing new. A day is left for time zones.
            val isOld = !isFirst && item.published != null && feed.since != null && item.published < feed.since - 86_400
            if (isOld || edge in 0 until place || feed.skipsShorts && item.isShort) passed += item.stamps else new += item
        }
        // On upgrade the first full list establishes a baseline for the older videos.
        for (item in found.more) {
            if (item.stamps.any { it in old || it in known }) continue
            known += item.stamps
            if (isFirst || feed.wholeAt == null || feed.skipsShorts && item.isShort) passed += item.stamps else new += item
        }
        // Items without a date stand where the source put them.
        if (new.all { it.published != null }) new.sortByDescending { it.published }
        val count = if (isFirst) feed.start else MOST
        return Plan(new.take(count), new.drop(count), passed, found.items.any { it.stamps.any(old::contains) })
    }

    private fun FeedSource.Found.keepsList(feed: Feed) = feed.wholeAt != null || isAll || more.isNotEmpty()

    private fun FeedSource.Found.wholeAt(feed: Feed, plan: Plan, now: Long) =
        if (isAll && (feed.checked == null || feed.wholeAt == null || plan.rest.isEmpty())) now else feed.wholeAt

    private suspend fun receive(found: FeedSource.Found?, id: String): Taken {
        if (!selection || found == null) return take(found, id)
        val old = feed(id)?.takeUnless { it.paused } ?: return Taken(0, 0)
        val plan = withContext(session.background) { plan(found, old) }
        val fresh = try {
            library.uncollected(plan.wanted, old)
        } catch (problem: LocalLibrary.Problem) { return Taken(0, 0, problem.words) }
        val current = feed(id)?.takeUnless { it.paused } ?: return Taken(0, 0)
        if (current.kind != old.kind || current.skipsShorts != old.skipsShorts) return Taken(0, 0)
        val pending = (current.pending + fresh).distinctBy { it.stamp }
        // Do not advance the cursor past an item we could not retain.
        if (pending.size > 200 || pending.sumOf { it.text.length.toLong() } > 4_000_000L)
            return Taken(0, 0, "待选内容过多，请先处理已有待选，再刷新。")
        val first = old.checked == null
        val now = session.now()
        val dates = found.items.mapNotNull { it.published }
        val marks = plan.passed + (if (first) found.items else plan.wanted).flatMap { it.stamps } + current.pending.flatMap { it.stamps }
        val seen = if (found.keepsList(old)) (marks + old.seen).distinct().take(3 * FeedSource.MOST_LISTED)
            else (marks + old.seen.take(400)).distinct()
        val stored = save(current.copy(pending = pending, seen = seen, feed = found.address, wholeAt = found.wholeAt(old, plan, now),
            checked = now, attempted = now, failure = null,
            since = if (first) (plan.wanted.mapNotNull { it.published }.minOrNull() ?: dates.maxOrNull())?.coerceAtMost(now) else old.since,
            latest = (dates.filter { it <= now } + listOfNotNull(old.latest)).maxOrNull(),
            mark = found.mark.takeIf { first || plan.rest.isEmpty() }))
        return if (stored) Taken(pending.size - current.pending.size, 0) else Taken(0, 0, UNSAVED)
    }

    /** Puts what is new into the library and then remembers it. If the app ends in between, the library knows the articles by their names. */
    private suspend fun take(found: FeedSource.Found?, id: String): Taken {
        val old = feed(id)?.takeUnless { it.paused } ?: return Taken(0, 0)
        if (found == null) return Taken(0, 0, if (save(old.copy(checked = session.now(), attempted = session.now(), failure = null))) null else UNSAVED)
        val isFirst = old.checked == null
        val plan = withContext(session.background) { plan(found, old) }
        val marks = plan.passed.toMutableList()
        var count = 0
        plan.wanted.forEachIndexed { place, item ->
            // Left meanwhile.
            val feed = feed(id)?.takeUnless { it.paused } ?: return Taken(count, 0)
            try {
                // What was there before the subscription is not new today.
                val at = session.now() - place
                val new = library.take(item, feed, if (isFirst) minOf(item.published ?: at, at) else at)
                if (new != null) {
                    count += 1
                    // What a source shows of its past is not worth money that nobody was asked for.
                    if (feed(id) != null && !isFirst && item.isEpisode && (item.published?.let { it > (old.latest ?: 0) } ?: plan.isAnchored)) session.episodes?.arrived(new, item.title)
                }
            } catch (problem: LocalLibrary.Problem) {
                return Taken(count, 0, problem.words)
            }
            marks += item.stamps
        }
        // It may have been changed or removed while the library was written.
        val feed = feed(id) ?: return Taken(count, 0)
        if (feed.title != old.title) try { follow() } catch (_: LocalLibrary.Problem) {}
        val now = session.now()
        val seen = withContext(session.background) {
            if (isFirst) plan.rest.flatMapTo(marks) { it.stamps }
            val all = marks + feed.seen
            if (found.keepsList(old)) return@withContext all.take(3 * FeedSource.MOST_LISTED)
            // What the source still shows, and as much again of what it showed before.
            val shown = found.items.flatMapTo(HashSet()) { it.stamps }
            val (still, gone) = all.partition(shown::contains)
            still + gone.take(400)
        }
        val dates = found.items.mapNotNull { it.published }
        val last = feed(id) ?: return Taken(count, 0)
        val isSaved = save(last.copy(
            // A date that is still to come must not make everything before it old.
            since = if (isFirst) (plan.wanted.mapNotNull { it.published }.minOrNull() ?: dates.maxOrNull())?.coerceAtMost(now) else last.since,
            latest = (dates.filter { it <= now } + listOfNotNull(last.latest)).maxOrNull(), seen = seen, checked = now, attempted = now, failure = null, feed = found.address,
            wholeAt = found.wholeAt(old, plan, now),
            // What is left has to be sent again.
            mark = found.mark.takeIf { isFirst || plan.rest.isEmpty() },
            arrived = if (count > 0) now else last.arrived))
        return Taken(count, if (isFirst) 0 else plan.rest.size, if (isSaved) null else UNSAVED)
    }

    private suspend fun finish() {
        val local = session.openLibrary() ?: return
        local.refreshLists()
        local.clipper?.run()
        session.episodes?.resume()
    }

    private companion object {
        /** The most articles that one source brings at a time. */
        const val MOST = 20
        const val HOUR = 3600
        const val UNSAVED = "订阅没有存下，请检查剩余空间。"
        const val TITLE = 200

        fun summary(new: Int, left: Int, failed: List<String>, total: Int): String = listOf(
            if (new > 0) "收到${new}篇新内容" else if (failed.size == total) "" else "没有新内容",
            if (left > 0) "还有${left}篇，再检查一次接着收" else "",
            if (failed.isEmpty()) "" else "${failed.size}个来源没有打开：" + failed.take(3).joinToString("、") + if (failed.size > 3) "等" else "",
        ).filter { it.isNotEmpty() }.joinToString("；") + "。"
    }
}

/** Sources and groups that a list shows as one row each, as in Spark 1.0. The person chooses them on this phone. */
class FoldedSources internal constructor(private val file: File) {
    private val _names = MutableStateFlow(emptySet<String>())
    val names: StateFlow<Set<String>> = _names.asStateFlow()
    private val _rules = MutableStateFlow(emptyList<FoldRule>())
    /** An article belongs to the first group that it fits. */
    val rules: StateFlow<List<FoldRule>> = _rules.asStateFlow()
    private val ruleFile = File(file.parentFile, "folds.json")
    /** False while a file cannot be read, so that it is never written over. */
    private var loaded = false

    init { load() }

    private fun load(): Boolean {
        if (loaded) return true
        val (names, rules) = try { file.contents() to ruleFile.contents() } catch (_: IOException) { return false }
        _names.value = names?.let { decodeOrNull<Set<String>>(String(it)) }.orEmpty()
        _rules.value = rules?.let { decodeOrNull<List<FoldRule>>(String(it)) }.orEmpty()
        loaded = true
        return true
    }

    /** What stands for this article in a list: the identifier of a rule, or the name of a source. */
    internal fun group(item: ShelfItem): String? = rule(item)?.let { "rule ${it.id}" } ?: item.source?.takeIf { it in names.value }?.let { "source $it" }

    fun rule(item: ShelfItem): FoldRule? = if (rules.value.isEmpty()) null else Where.Subject(item.id, item.title, item.category.orEmpty(), item.source.orEmpty(), item.link).let { subject -> rules.value.firstOrNull { it.where.matches(subject) } }

    fun holds(item: ShelfItem) = group(item) != null

    /** Only the first row of every group, which stands for all of them. */
    fun fold(items: List<ShelfItem>): List<ShelfItem> {
        val seen = mutableSetOf<String>()
        return items.filter { item -> group(item)?.let(seen::add) ?: true }
    }

    fun set(name: String, on: Boolean) {
        if (name.isEmpty() || !load()) return
        _names.update { if (on) it + name else it - name }
        // Only how a list looks, so its loss costs nothing.
        try {
            file.parentFile.makeFolder()
            file.replace(json.encodeToString(names.value).toByteArray())
        } catch (_: IOException) {}
    }

    /** False when it could not be stored. A rule that is there already stays as it is. */
    internal fun add(rule: FoldRule, place: Int = rules.value.size): Boolean = rules.value.any { it.id == rule.id } || keep { all -> all.take(place) + rule + all.drop(place) }

    fun remove(id: String): Boolean = keep { all -> all.filter { it.id != id } }

    private fun keep(change: (List<FoldRule>) -> List<FoldRule>): Boolean {
        if (!load()) return false
        val new = change(rules.value)
        try {
            ruleFile.parentFile.makeFolder()
            ruleFile.replace(json.encodeToString(new).toByteArray())
        } catch (_: IOException) { return false }
        _rules.value = new
        return true
    }

    internal companion object { const val MOST_RULES = 100 }
}
