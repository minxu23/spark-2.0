package dev.sparkcloud.spark2.core

import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/**
 * What the connected service adds to the lists of this phone.
 *
 * Only the lists are joined. What lies here is the list of the service, in memory, and it goes with the connection.
 * An article that both have stands there once. The rules are in `docs/产品规格/手机版新界面.md`.
 */
class Guests internal constructor(internal val service: Connection, private val local: Connection, private val library: LocalLibrary) {
    data class State(val loading: Boolean = false, /** Unix seconds of the last whole list. */ val last: Long? = null, val problem: String? = null)

    /** What the service has of an article that is on this phone. The latest comes first. */
    internal class Twin(val rows: List<ShelfItem>, /** Those with another text. All stay, and the person can choose. */ val differing: List<ShelfItem>, /** One of them that was changed after the one of this phone. */ val later: ShelfItem?)
    /** An article that is not on this phone, and the same one of other people. */
    internal class Alone(val row: ShelfItem, val others: List<ShelfItem>)

    /** Which articles are the same. [twins] go by the names of this phone, [guests] by [name]. */
    internal class Meld(val twins: Map<String, Twin> = emptyMap(), val guests: Map<String, Alone> = emptyMap()) {
        fun without(key: ShelfItem.Key): Meld {
            fun List<ShelfItem>.rest() = filter { it.key != key }
            return Meld(twins.mapValues { (_, twin) -> Twin(twin.rows.rest(), twin.differing.rest(), twin.later?.takeIf { it.key != key }) }.filterValues { it.rows.isNotEmpty() },
                        guests.values.mapNotNull { one -> (listOf(one.row) + one.others).rest().let { if (it.isEmpty()) null else name(it[0].key) to Alone(it[0], it.drop(1)) } }.toMap())
        }

        /** Every name that belongs to an article, for each of them. */
        val groups: Map<ShelfItem.Key, List<ShelfItem.Key>> by lazy(LazyThreadSafetyMode.PUBLICATION) {
            (twins.map { (id, twin) -> listOf(ShelfItem.Key(ResourceKind.DOC, id)) + twin.rows.map { it.key } } + guests.values.map { listOf(it.row.key) + it.others.map(ShelfItem::key) })
                .filter { it.size > 1 }.flatMap { group -> group.map { it to group } }.toMap()
        }
    }

    /** What the lists of the library need, unchanged while they are read elsewhere. */
    internal class Snapshot(val meld: Meld, /** By [name]. */ val states: Map<String, LocalLibrary.State>, /** Their texts can be read now. */ val isReachable: Boolean, val now: Long)

    private val session get() = local.session
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    /** Everything the person may read there, by its name in the lists of this phone. */
    private var rows = mapOf<ShelfItem.Key, ShelfItem>()
    internal var meld = Meld()
        private set
    /** Unix seconds: when this device came to the service before. */
    var since: Long? = null
        private set
    /** How many of the person's own articles the service has, and how many of them came or changed since [since]. */
    class Tally(val all: Int = 0, val new: Int = 0)
    var tally = Tally()
        private set
    private var loading: Job? = null
    private var following: Job? = null
    private var isGone = false
    /** What went away while the list was being read. */
    private val withdrawn = mutableSetOf<ShelfItem.Key>()

    /** Short, as it stands beside other words. */
    val name get() = if (service.service == ServiceMode.CLOUD) "Cloud" else "Team"

    internal fun start() {
        // A choice on the service shows in the lists of this phone.
        following = session.scope.launch { service.store.stamp.drop(1).collect { local.store.touch() } }
        session.scope.launch { refresh() }
    }

    internal fun stop() {
        isGone = true
        following?.cancel()
        loading?.cancel()
        rows = emptyMap()
        meld = Meld()
        since = null
        tally = Tally()
    }

    /** Reads the whole list again, unless that was done a moment ago. */
    internal suspend fun refresh(always: Boolean = true) {
        val last = state.value.last
        if (isGone || !always && last != null && state.value.problem == null && session.now() - last in 0..FRESH) return
        (loading?.takeIf { it.isActive } ?: session.scope.launch { load() }.also { loading = it }).join()
    }

    private suspend fun load() {
        _state.update { it.copy(loading = true) }
        val earlier = withdrawn.toSet()
        val asked = session.now()
        val found = LinkedHashMap<ShelfItem.Key, ShelfItem>()
        val cursors = mutableSetOf<String>()
        val before = rows.keys
        var isWhole = false
        var after = ""
        suspend fun read(): String? {
            val part = service.client.shelf(after = after)
            if (isGone) return null
            service.remember(part.items, asked)
            for (item in part.items) shown(item)?.takeIf { it.key !in withdrawn || it.key in earlier }?.let { found[it.key] = it }
            return part.next
        }
        if (service.info.library?.visits == true && service.info.mayWrite) try {
            val known = service.writer.visit()
            if (isGone) return
            since = known
        } catch (_: ReadingProblem) {
            // The list says what is wrong. Only what is new stays unknown.
        }
        try {
            for (page in 1..PAGES) {
                val next = read()
                if (isGone) return
                // The newest are there at once. What is missing now is only known when all have come.
                if (page == 1 && next != null) { rows = rows + found; local.refreshLists() }
                if (isGone) return
                isWhole = next == null
                after = next?.takeIf { found.size < MOST && cursors.add(it) } ?: break
            }
            if (cursors.isNotEmpty()) {
                // What changed meanwhile went to the front, past the place that was being read.
                after = ""
                read()
                if (isGone) return
            }
            rows = found - (withdrawn - earlier)
            withdrawn -= earlier
            // What is not listed any more was taken back or trashed. It leaves the searches and the open pages too.
            if (isWhole) (before - rows.keys).forEach(::withdraw)
            _state.value = State(last = session.now())
            local.refreshLists()
        } catch (problem: ReadingProblem) {
            if (isGone) return
            _state.update { it.copy(loading = false, problem = MobileSession.message(problem)) }
            session.check(problem, service)
        }
    }

    /** The row as the lists of this phone show it. Null for a name that they cannot use. */
    private fun shown(item: ShelfItem): ShelfItem? {
        if (item.id.isEmpty() || item.id.any { it.isWhitespace() }) return null
        val isMine = item.owner == service.info.member
        // Nothing real is that late, and the days of the lists cannot be counted with it.
        return item.copy(updated = item.updated.coerceIn(0, LAST), published = item.published?.takeIf { it in 0..LAST }, away = if (!isMine) ShelfItem.Away.SHARED else if (item.category == "报告") ShelfItem.Away.REPORT else ShelfItem.Away.OWN)
    }

    /** Finds out again which articles are the same, after one came, went or changed. */
    internal suspend fun join() {
        val now = rows
        val new = library.meld(now.values, session.librarySync.value?.links().orEmpty(), service.info.member)
        if (isGone || now !== rows) return
        meld = new
        val count = try { library.cloudTally(new, since) } catch (_: LocalLibrary.Problem) { return }
        if (!isGone && meld === new) tally = count
    }

    internal fun row(key: ShelfItem.Key): ShelfItem? = rows[key]

    /** The other names of the same article. */
    internal fun others(key: ShelfItem.Key): List<ShelfItem.Key> = meld.groups[key].orEmpty().filter { it != key }

    private fun withdraw(key: ShelfItem.Key) {
        local.withdraw(key)
        val page = service.pages[key.there] ?: return
        if (!page.isOpen) return page.hide()
        // Whoever reads it now gets the answer of the service. Without one it may not stay, as nobody would ask again.
        session.scope.launch {
            page.open()
            if (page.state.value.problem != null) page.hide()
        }
    }

    /** They came out of the trash. A list that is being read may lack them. */
    internal fun welcomeBack(ids: List<String>) { withdrawn -= ids.map { ShelfItem.Key(ResourceKind.DOC, it, isAway = true) }.toSet() }

    /** The service does not let the person read it any more. */
    internal fun forget(key: ShelfItem.Key) {
        val away = key.copy(isAway = true)
        withdrawn += away
        // Also when the list lost it before, as a search may still show it.
        local.withdraw(away)
        if (away !in rows) return
        rows = rows - away
        // Until the lists are read again.
        meld = meld.without(away)
        local.refreshSoon()
    }

    /** Another list of the service, with whether it goes on. */
    internal class Found(val names: Set<String>, val isCut: Boolean)

    /** The names of what the service finds in its texts. */
    internal suspend fun search(query: String): Found {
        val asked = session.now()
        val items = mutableListOf<ShelfItem>()
        var after: String? = ""
        for (page in 1..SEARCHED) {
            val part = service.client.shelf(query, after = after ?: break)
            if (isGone) return Found(emptySet(), false)
            items += part.items
            after = part.next?.takeIf { it != after }
        }
        service.remember(items, asked)
        val found = items.mapNotNull(::shown).filter { it.key !in withdrawn }
        val new = found.filter { it.key !in rows }
        if (new.isNotEmpty()) {
            rows = rows + new.associateBy { it.key }
            join()
        }
        return Found(found.mapTo(HashSet()) { name(it.key) }, after != null)
    }

    private var stated: Triple<Int, Map<ShelfItem.Key, ShelfItem>, Map<String, LocalLibrary.State>>? = null

    internal fun snapshot(): Snapshot {
        val stamp = service.store.stamp.value
        val states = stated?.takeIf { it.first == stamp && it.second === rows }?.third ?: rows.values.associate { name(it.key) to state(it) }.also { stated = Triple(stamp, rows, it) }
        return Snapshot(meld, states, state.value.problem == null, session.now())
    }

    private fun state(row: ShelfItem): LocalLibrary.State {
        val key = row.key.there
        // Most of thousands of articles have nothing of their own here.
        val record = service.store.all[key] ?: return service.listed(row.copy(away = null)).let { LocalLibrary.State(it.read == true, it.starred == true, it.later == true, more = it.notes ?: 0) }
        val item = service.merged(row.copy(away = null))
        val marks = record.highlights.map { LocalLibrary.State.Mark(it.id, it.quote.orEmpty(), it.note) }
        return LocalLibrary.State(item.read == true, item.starred == true, item.later == true, marks, record.reflection, listOfNotNull(record.stayed, record.moved).maxOrNull(),
                                  more = maxOf(0, (item.notes ?: 0) - marks.size), tags = record.tags)
    }

    internal companion object {
        /** Seconds that a list counts as new. */
        private const val FRESH = 60
        /** A list that never ends must not go on for ever. */
        private const val PAGES = 200
        /** More than anybody has. The memory of the phone must not be filled. */
        private const val MOST = 20_000
        /** Pages of a search. */
        private const val SEARCHED = 5
        /** The end of the year 9999. */
        private const val LAST = 253_402_300_799
        private const val PREFIX = "away/"

        /** From this length on a beginning may have been shortened. */
        private const val CUT = 158
        private val ORIGIN = Regex("""原网页：\S*|[\s…]+""")

        /** Whether two beginnings may be of the same text. This phone and the service shorten them in their own ways. */
        fun agree(one: String, other: String): Boolean {
            val (short, long) = listOf(one, other).map { it to it.replace(ORIGIN, "") }.sortedBy { it.second.length }
            // A short text that merely begins alike is another one, such as the teaser of an article.
            return short.second == long.second || (short.first.endsWith("…") || short.first.length >= CUT) && short.second.isNotEmpty() && long.second.startsWith(short.second)
        }

        /** No article of this phone has a stroke in its name. */
        fun name(key: ShelfItem.Key) = PREFIX + key.name
        fun key(name: String): ShelfItem.Key =
            (if (name.startsWith(PREFIX)) ShelfItem.Key.of(name.removePrefix(PREFIX))?.copy(isAway = true) else null) ?: ShelfItem.Key(ResourceKind.DOC, name)
    }
}
