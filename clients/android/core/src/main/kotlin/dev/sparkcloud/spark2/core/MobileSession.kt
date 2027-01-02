package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** One authorized service, or the library of this phone. Everything read through it lives here and disappears with it. */
class Connection internal constructor(
    internal val client: ReadingClient,
    internal val token: String,
    val info: Capabilities,
    val service: ServiceMode,
    /** Unix seconds. */
    val expires: Long,
    internal val session: MobileSession,
    val store: ReadingStore,
    /** The library itself, when this is not a service. */
    internal val library: LocalLibrary? = null,
) {
    val route get() = client.route
    val isLocal get() = library != null
    val title get() = if (isLocal) "本机资料库" else service.title
    val today = ShelfList(this, keepsOrder = true)
    val shelf get() = list(ShelfFilter())
    private val lists = mutableMapOf<ShelfFilter, ShelfList>()
    val facets = Remote(this) { it.facets() }
    val brief = Remote(this) { client ->
        val asked = session.now()
        client.brief(ShelfList.midnight(java.time.Instant.now())).also { remember(it.items, asked) }
    }
    internal val writer = WritingClient(client.route, token, client.transport, session.background)
    /** Brings the notes and choices of a service here and back. */
    val sync = ReadingSync(this)
    val tasks = ServiceTasks(this)
    /** The public directory and the square, on a Cloud that opens them to phones. */
    val square: Square? = if (isLocal || !info.publicSources) null else Square(this)
    /** The items as the service listed them last. */
    private val known = mutableMapOf<ShelfItem.Key, ShelfItem>()
    internal val pages = mutableMapOf<ShelfItem.Key, ReaderPage>()
    internal var ended = false
    private var researchModel: CloudResearch? = null

    fun cloudResearch(isPhone: Boolean): CloudResearch? {
        if (isLocal || ended || !info.paired || service !in listOf(ServiceMode.TEAM, ServiceMode.CLOUD)) return null
        val model = researchModel ?: CloudResearch(client, writer, session.scope, isPhone, session.now).also { researchModel = it }
        model.isPhone = isPhone
        return model
    }

    private val _changes = MutableStateFlow(0)
    /** Counts what came, went or got new words in the library. */
    val changes: StateFlow<Int> = _changes.asStateFlow()
    var clipper: Clipper? = null
        internal set

    /** What a connected service adds to the lists of this phone. */
    var guests: Guests? = null
        private set

    internal fun welcome(new: Guests) {
        guests = new
        new.start()
    }

    /** The connection ended. Whatever came from it leaves the screen at once. */
    internal fun dismiss() {
        val old = guests ?: return
        guests = null
        old.stop()
        (listOf(today) + lists.values + searches.values).forEach { it.removeAway() }
        _picks.value = _picks.value?.filter { it.item.away == null }
        _changes.value += 1
        session.scope.launch { refreshLists() }
    }

    /** One article is not there any more. */
    internal fun withdraw(key: ShelfItem.Key) {
        if (!isLocal && !ended && key.kind == ResourceKind.DOC) session.offline.remove(key.id)
        (listOf(today) + lists.values + searches.values).forEach { it.remove(key) }
        _picks.value = _picks.value?.filter { it.item.key != key }
    }

    /** Asks the service again for its list. */
    suspend fun refreshGuests() { guests?.refresh() }

    /** What the page 「云端」 shows. Null without a service. */
    suspend fun cloud(): CloudShelf? {
        val library = library ?: return null
        val guests = guests ?: return null
        val shelf = library.cloud(store.states(), guests.snapshot(), guests.since)
        // Nothing of a service comes back after its end.
        return shelf.takeIf { guests === this.guests }
    }

    /** One of several texts of the same article. */
    class Version(val title: String, val key: ShelfItem.Key)

    /** All texts, when this phone and the service have different ones. */
    fun versions(key: ShelfItem.Key): List<Version> {
        val guests = guests ?: return emptyList()
        val id = if (key.isAway) guests.others(key).firstOrNull { !it.isAway }?.id else key.id
        val twin = guests.meld.twins[id]
        val there = if (twin != null) twin.differing.ifEmpty { return emptyList() }.let { all ->
            // Whoever reads another one of the service still sees where it lies.
            all + twin.rows.filter { it.key == key && it !in all }
        } else (listOf(key) + guests.others(key)).filter { it.isAway }.mapNotNull(guests::row).takeIf { it.size > 1 } ?: return emptyList()
        val used = mutableMapOf<String, Int>()
        return listOfNotNull(if (twin != null) Version("手机上的版本", ShelfItem.Key(ResourceKind.DOC, id!!)) else null) + there.map { row ->
            val title = if (row.away == ShelfItem.Away.SHARED) "别人分享的版本" else "${guests.name} 上的版本"
            val count = used.merge(title, 1, Int::plus)
            Version(if (count == 1) title else "$title $count", row.key)
        }
    }

    /** The one that knows this article. Null when it was the service and that is gone. */
    private fun host(key: ShelfItem.Key): Connection? = if (key.isAway) guests?.service else this

    /** Sources that stand as one row. Only the library of this phone has them. */
    val folded: FoldedSources? = library?.let { FoldedSources(java.io.File(it.root, "folded.json")).also { folded -> it.rules = { folded.rules.value } } }

    /** Whether the service knows the parts of the shelf. */
    val hasFacets get() = info.library?.filters == true
    val hasLists get() = info.library?.lists == true
    val hasBrief get() = info.library?.brief == true

    /** A reader must not replace the search, sort or paging state of its parent shelf. */
    fun contextList(filter: ShelfFilter) = ShelfList(this, filter)

    suspend fun browsingOptions(scope: ShelfFilter, term: String): LocalLibrary.BrowsingOptions? {
        val base = library?.browsingOptions(store.freshStates(), guests?.snapshot(), scope) ?: return null
        if (term.isBlank()) return base
        val page = client.shelf(query = term.trim(), filter = scope.copy(source = ""))
        val counts = page.items.mapNotNull { it.source?.takeIf(String::isNotBlank) }.groupingBy { it }.eachCount()
        val sources = counts.map { ShelfFacets.Count(it.key, it.value) }.sortedByDescending { it.count }
        val count = if (scope.source.isBlank()) page.items.size else counts[scope.source] ?: 0
        return base.copy(sources = sources, count = count, limited = page.isCut || page.next != null || guests != null)
    }
    suspend fun paperCounts(scope: ShelfFilter) = library?.paperCounts(scope, store.freshStates(), guests?.snapshot())

    suspend fun informationSources() = library?.informationSources(store.freshStates(), guests?.snapshot()).orEmpty()
    fun list(filter: ShelfFilter): ShelfList = lists.getOrPut(filter) {
        ShelfList(this, filter, isAllShelf = filter == ShelfFilter())
    }

    private val searches = mutableMapOf<Pair<String, ShelfFilter>, ShelfList>()

    /** What is found within [filter]. The list itself stays as it is, and so does the search of another [place]. */
    fun search(filter: ShelfFilter, place: String = ""): ShelfList = searches.getOrPut(place to filter) { ShelfList(this, filter) }

    /** The reading page of one item, with the place kept while this connection lasts. */
    fun page(item: ShelfItem): ReaderPage {
        val there = item.takeIf { it.away != null }?.let { guests?.service }
        return there?.page(item.copy(away = null)) ?: pages.getOrPut(item.key) { ReaderPage(item, this) }
    }

    /** The page of an item that a list showed or that is already open. */
    fun page(key: ShelfItem.Key): ReaderPage? =
        if (key.isAway) guests?.let { all -> all.service.pages[key.there] ?: all.row(key)?.let(::page) }
        else pages[key] ?: (known(key) ?: if (isLocal) ShelfItem(key.kind, key.id, "", 0, 0) else null)?.let(::page)

    /** Articles about the same thing as this page. Empty where nobody can say. */
    suspend fun related(page: ReaderPage): List<Kin> {
        val host = page.host
        if (host.ended) return emptyList()
        return try {
            if (host.library != null) host.library.related(page.item.id)
            else if (host.info.library?.related != true) emptyList()
            else host.client.related(page.item.key).let { found -> if (this === host) found else found.mapNotNull { kin -> near(kin.item.key)?.let { kin.copy(item = it) } }.filter { it.item.key != page.key }.distinctBy { it.item.key } }
        } catch (_: ReadingProblem) { emptyList() } catch (_: LocalLibrary.Problem) { emptyList() }
    }

    /** An article of the service as the lists of this phone have it. Null when they don't. */
    private suspend fun near(there: ShelfItem.Key): ShelfItem? {
        val key = there.copy(isAway = true)
        val guests = guests ?: return null
        return guests.others(key).firstOrNull { !it.isAway }?.let { row(it) } ?: guests.row(key)
    }

    /** What the lists say about an article that was opened by its name alone, such as from a report. */
    suspend fun row(key: ShelfItem.Key): ShelfItem? = if (key.isAway) guests?.row(key) else known(key) ?: try { library?.item(key.id) } catch (_: LocalLibrary.Problem) { null }

    /** A list asked for after a choice was taken over knows it, or knows of a later one. */
    internal fun remember(items: List<ShelfItem>, asked: Long) {
        // The library itself has the choices from the store.
        if (isLocal || ended) return
        for (item in items) {
            known[item.key] = item
            val old = ReadingFlag.entries.filter { flag -> store.record(item.key)[flag]?.let { own -> own.agreed?.let { it < asked } == true && item[flag]?.let { it != own.value } == true } == true }
            if (old.isNotEmpty()) store.change(item.key, tells = false) { record -> old.fold(record) { all, flag -> all.with(flag, null) } }
        }
    }

    internal fun listed(item: ShelfItem) = known[item.key] ?: item

    /** The person saved this article here, which made it private. */
    internal fun renamed(key: ShelfItem.Key, title: String, rev: Int) {
        // The next document or list answer supplies the stored timestamp.
        val item = known[key] ?: return
        if (rev < item.rev) return
        known[key] = item.copy(title = title, rev = rev, shared = false)
    }

    private fun known(key: ShelfItem.Key): ShelfItem? = known[key] ?: ((lists.values + searches.values).map { it.state.value.items } + listOf(today.state.value.items, brief.state.value.value?.let { it.items + listOfNotNull(it.edition) }.orEmpty()))
        .firstNotNullOfOrNull { rows -> rows.firstOrNull { it.key == key } }

    /** An item that was removed or is no longer shared leaves the lists too. */
    internal fun forget(key: ShelfItem.Key) {
        known -= key
        today.remove(key)
        (lists.values + searches.values).forEach { it.remove(key) }
        if (!isLocal) session.library?.let { session.openLibrary()?.guests?.takeIf { it.service === this }?.forget(key) }
    }

    /** What was read before, read again after an article came or went. */
    suspend fun refreshLists() {
        guests?.join()
        // First of all, or the choice would still look complete to whoever hears of the change.
        renewPicks()
        _changes.value += 1
        // A search reads every text, so it is not repeated for each article that comes.
        // A list still on its first answer asks again, because that answer may be from before the change.
        for (list in listOf(today) + lists.values) if (list.state.value.let { it.loaded || it.loading } && !list.isSearch) list.reload()
        if (facets.state.value.let { it.value != null || it.loading }) facets.load()
        if (brief.state.value.let { it.value != null || it.loading }) brief.load()
        if (isLocal) session.subscriptions?.count()
    }

    private var refreshing: Job? = null
    private var again = false

    /** Many pages may arrive one after the other. The lists follow at once, and then every few seconds. */
    internal fun refreshSoon() {
        again = true
        if (refreshing?.isActive == true) return
        refreshing = session.scope.launch {
            while (again) {
                again = false
                refreshLists()
                delay(3000)
            }
        }
    }

    /** Whether an article of this phone was moved to the trash or deleted. */
    suspend fun isGone(key: ShelfItem.Key): Boolean = if (key.isAway) guests?.row(key) == null else library != null && key.kind == ResourceKind.DOC &&
        try { library.item(key.id) == null } catch (_: LocalLibrary.Problem) { false }

    /** The article that this phone read last and did not finish. */
    suspend fun resumed(): ShelfItem? {
        // Some of them may lie in the trash, or were read on the other side.
        for (key in latest { it.read?.value != true }) find(key)?.takeIf { merged(it).read != true }?.let { return it }
        return null
    }

    /** The articles left in the middle, the one read last first. */
    suspend fun begun(limit: Int = 3): List<ShelfItem> {
        val found = mutableListOf<ShelfItem>()
        for (key in latest { it.read?.value != true && (it.part ?: 0f) > 0f }) {
            find(key)?.takeIf { merged(it).read != true }?.let { if (found.none { one -> one.key == it.key }) found += it }
            if (found.size == limit) break
        }
        return found
    }

    /** What folded sources and groups of this phone gather. */
    internal fun folding(): (ShelfItem) -> String? = { item -> folded?.group(item) }

    /** What was read last, here or on the service, with the latest first. */
    private fun latest(counts: (ReadingRecord) -> Boolean = { true }): List<ShelfItem.Key> =
        (store.all.entries.map { it.key to it.value } + guests?.service?.store?.all?.entries?.map { it.key.copy(isAway = true) to it.value }.orEmpty())
            .filter { it.second.moved != null && counts(it.second) }.sortedByDescending { it.second.moved }.take(20).map { it.first }

    /** An article as the lists show it now. */
    private suspend fun find(key: ShelfItem.Key): ShelfItem? = try { if (library == null) known(key) else library.listed(key, store.freshStates(), guests?.snapshot()) } catch (_: LocalLibrary.Problem) { null }

    /** How much of an article lies above the screen, from 0 to 1, where it was read last. */
    fun part(item: ShelfItem): Float = (listOf(item.key) + guests?.others(item.key).orEmpty()).mapNotNull { key -> host(key)?.store?.record(key.there) }.maxByOrNull { it.moved ?: 0 }?.part ?: 0f

    /** 「新到」 as it was read last, so that the page does not first show the rows one by one. */
    var lately: List<Arrival>? = null
        internal set
    private val _picks = MutableStateFlow<List<Pick>?>(null)
    /** Three articles to begin with. They stay until the person wants others, so nothing moves while they are read. */
    val picks: StateFlow<List<Pick>?> = _picks.asStateFlow()
    /** Those that were shown and passed over. */
    private val passed = mutableSetOf<ShelfItem.Key>()

    /** With [others] the present ones go back to the rest, still unread. */
    suspend fun pick(others: Boolean = false) {
        val library = library ?: return
        val guests = guests
        val now = _picks.value.orEmpty()
        val open = now.filter { merged(it.item).read != true }
        if (others) passed += now.map { it.item.key } else if (now.size == 3 && open.isNotEmpty()) return renewPicks()
        val resumed = setOfNotNull(resumed()?.key)
        suspend fun choose() = try { library.picks(store.freshStates(), passed + resumed, guests?.snapshot()) } catch (_: LocalLibrary.Problem) { emptyList() }
        var new = choose()
        // With so few articles there may be room for one that came since.
        if (!others && open.isNotEmpty()) new = (open + new.filter { one -> open.none { it.item.key == one.item.key } }).take(3)
        // After the last ones it begins anew.
        if (others && new.size < 3 && passed.isNotEmpty()) {
            passed.clear()
            if (new.isEmpty()) new = choose()
        }
        // Others were asked for meanwhile, or one of these went to the trash.
        if (others || _picks.value.orEmpty() == now) _picks.value = if (this.guests === guests) new else new.filter { it.item.away == null }
    }

    /** The articles of the choice may have other words by now. One that is gone leaves it, and the others stay where they are. */
    private suspend fun renewPicks() {
        val now = _picks.value ?: return
        val library = library ?: return
        val states = store.freshStates()
        val there = guests?.snapshot()
        val new = now.mapNotNull { pick -> (try { library.listed(pick.item.key, states, there) } catch (_: LocalLibrary.Problem) { pick.item })?.let { pick.copy(item = it) } }.distinctBy { it.item.key }
        if (_picks.value === now) _picks.value = new
    }

    /** What was opened last, with the newest first. */
    suspend fun opened(most: Int = 3): List<ShelfItem> {
        val found = mutableListOf<ShelfItem>()
        for (key in latest()) {
            if (found.size == most) break
            find(key)?.takeIf { item -> found.none { it.key == item.key } }?.let { found += merged(it) }
        }
        return found
    }

    // Changing the library of this phone

    /** The own copy that this service has of an article on the screen. Null when there is none, or it belongs to somebody else. */
    internal fun copy(page: ReaderPage): ShelfItem.Key? {
        if (ended) return null
        val host = page.connection
        if (host === this) return page.item.key.there.takeIf { page.state.value.document?.owner == info.member }
        if (!host.isLocal) return null
        val guests = host.guests?.takeIf { it.service === this } ?: return null
        return guests.others(page.key).firstOrNull { key -> guests.row(key)?.away in listOf(ShelfItem.Away.OWN, ShelfItem.Away.VERSION) }?.there
    }

    /** A change that has begun is finished, also when its screen closes meanwhile. */
    internal suspend fun <T> whole(run: suspend CoroutineScope.() -> T): T = withContext(NonCancellable, run)

    suspend fun focusExcerpt(item: ShelfItem): String {
        item.summary?.takeIf { it.isNotBlank() }?.let { return it }
        if (item.key.isAway || item.kind != ResourceKind.DOC || library == null) return ""
        return try {
            LocalLibrary.excerpt(library.content(item.id).body)
        } catch (_: LocalLibrary.Problem) { "" }
    }

    /** An item with the choices made on this phone since the list was read. */
    fun merged(item: ShelfItem): ShelfItem {
        val guests = guests
        if (guests != null) {
            val all = (listOf(item.key) + guests.others(item.key)).mapNotNull { key -> host(key)?.alone(ShelfItem(key.kind, key.id, "", 0, 0)) }
            return item.copy(read = all.any { it.read == true }, starred = all.any { it.starred == true }, later = all.any { it.later == true })
        }
        return if (item.away != null) item else alone(item)
    }

    /** The last one, for a page that is shown again. */
    var looked: LookBack? = null
        internal set

    /** What this phone and the service keep about one article. */
    internal fun records(key: ShelfItem.Key): List<ReadingRecord> = (listOf(key) + guests?.others(key).orEmpty()).mapNotNull { host(it)?.store?.record(it.there) }

    /** The same without the other side. */
    private fun alone(item: ShelfItem): ShelfItem {
        val listed = listed(item)
        val record = store.record(item.key)
        // The library itself got these from the record, so a missing one means no.
        fun chosen(flag: ReadingFlag) = record[flag]?.value ?: if (isLocal) false else listed[flag]
        return listed.copy(read = chosen(ReadingFlag.READ), starred = chosen(ReadingFlag.STARRED), later = chosen(ReadingFlag.LATER))
    }

    fun set(flag: ReadingFlag, on: Boolean, key: ShelfItem.Key) {
        // What was chosen on the other side would still show otherwise.
        for (other in guests?.others(key).orEmpty()) host(other)?.let { host ->
            if (host.alone(ShelfItem(other.kind, other.id, "", 0, 0))[flag] != on) host.setAlone(flag, on, other.there)
        }
        host(key)?.setAlone(flag, on, key.there)
    }

    private fun setAlone(flag: ReadingFlag, on: Boolean, key: ShelfItem.Key) {
        if (!canChoose || ended) return
        store.set(flag, on, listed(ShelfItem(key.kind, key.id, "", 0, 0)))
        pages[key]?.refresh()
    }

    /** Whether the person may mark something as read, starred or for later here. */
    val canChoose get() = isLocal || sync.isPossible

    fun canChoose(item: ShelfItem) = if (item.away == null) item.kind == ResourceKind.DOC && canChoose else guests?.service?.canChoose == true

    /** Stores something and starts to read its page. Returns the new article. */
    suspend fun collect(clip: Clip, later: Boolean = false): String = whole {
        val library = library ?: throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        val id = library.collect(clip, keepBody = false, protectLink = true)
        if (later) set(ReadingFlag.LATER, true, ShelfItem.Key(ResourceKind.DOC, id))
        refreshLists()
        clipper?.run()
        id
    }

    suspend fun known(address: String): ShelfItem? = try { library?.known(address) } catch (_: LocalLibrary.Problem) { null }

    fun editor(id: String): DocumentEditor? = library?.let { DocumentEditor(id, this, it) }
    fun serviceDraftEditor(id: String): DocumentEditor? = session.library?.takeIf {
        !ended && !isLocal && info.mayWrite && session.connection.value === this
    }?.let { DocumentEditor(id, this, it, remote = true) }


    /** Returns what went wrong. */
    suspend fun setArchived(id: String, archived: Boolean): String? = whole {
        try { library?.setArchived(id, archived) } catch (problem: LocalLibrary.Problem) { return@whole problem.words }
        val key = ShelfItem.Key(ResourceKind.DOC, id)
        if (archived) {
            forget(key)
            pages.remove(key)
        }
        refreshLists()
        null
    }

    /** Looks for what takes room without any use. Null when the library cannot be read. */
    suspend fun unused(): Unused? = try { library?.unused() } catch (_: LocalLibrary.Problem) { null }

    /** Takes that away for good. Returns what to say about it. */
    suspend fun clean(chosen: List<Unused.Picture>, remains: Boolean): Pair<Long, String?> = whole {
        val (freed, kept) = try { library?.clean(chosen, remains) ?: (0L to 0) } catch (problem: LocalLibrary.Problem) { return@whole 0L to problem.words }
        for (id in chosen.map { it.article }.toSet()) changed(id)
        refreshLists()
        freed to if (kept > 0) "${kept}张图片刚刚又被用到，没有删除。" else null
    }

    /** One of these pictures, to look at. */
    suspend fun picture(of: Unused.Picture): ByteArray? = try { library?.file(of.article, of.name) } catch (_: LocalLibrary.Problem) { null }

    sealed interface Shared {
        class Page(val address: String) : Shared
        class Text(val title: String, val text: String) : Shared
        class Problem(val words: String) : Shared
    }

    /** What another app gets. The page of the article where there is one, as in Spark 1.0. Without one only the person's own text goes out. */
    suspend fun share(item: ShelfItem): Shared {
        if (item.away != null) return guests?.service?.share(item.copy(away = null)) ?: Shared.Problem(MobileSession.ENDED)
        item.link?.let { ArticleBlock.webAddress(it) }?.let { return Shared.Page(it) }
        return try {
            val document = client.reader(item.key)
            ReaderPage.original(document.body)?.let { return Shared.Page(it) }
            // The words of a publisher are not the person's own either.
            if (library == null || library.isPublished(item.id)) return Shared.Problem("这篇没有原网页，不能分享。")
            val text = document.body.trim()
            Shared.Text(document.title, if (text.length > 20_000) text.firstPoints(20_000) + "…" else text)
        } catch (problem: ReadingProblem) {
            session.check(problem, this)
            Shared.Problem(MobileSession.message(problem))
        } catch (problem: LocalLibrary.Problem) { Shared.Problem(problem.words) }
    }

    suspend fun trash(): List<LocalLibrary.Trashed> = library?.trash().orEmpty()

    /** Takes an article out of the trash for good, with its notes. */
    suspend fun deleteForever(id: String): String? = whole {
        val library = library ?: return@whole "这里不能彻底删除。"
        try { if (!library.delete(id)) return@whole "这篇已经不在废纸篓里，没有删除。" } catch (problem: LocalLibrary.Problem) { return@whole problem.words }
        store.change(ShelfItem.Key(ResourceKind.DOC, id)) { ReadingRecord() }
        store.flush()
        null
    }

    suspend fun size(): LocalLibrary.Size? = try { library?.size() } catch (_: LocalLibrary.Problem) { null }

    /** An article got new words here. */
    internal suspend fun changed(id: String) {
        pages[ShelfItem.Key(ResourceKind.DOC, id)]?.renew()
        refreshSoon()
    }

    fun expiresSoon(now: Long = System.currentTimeMillis() / 1000) = !isLocal && expires - now < 7 * 86_400
}

/** What the phone needs to be useful without any service. */
class Standalone internal constructor(val library: LocalLibrary, val reader: PageReader, val loader: WebLoader, val fitter: PictureFitter, internal val feeds: FeedSource.Load,
                                      internal val keys: ModelKeys = NoKeys, internal val models: ModelClient.Load = ModelClient.Load { throw PageReader.Offline() },
                                      /** Null when this device cannot write down what is said. */ internal val listener: Listener? = null,
                                      internal val tools: SiteTools = SiteTools.None) {
    /** [isOffline] tells a missing network from a site that does not answer. */
    constructor(library: LocalLibrary, reader: PageReader, fitter: PictureFitter, keys: ModelKeys, listener: Listener?, tools: SiteTools, feedReader: WebLoader? = null, isOffline: () -> Boolean) :
        this(library, reader, WebLoader.network, fitter, feedReader?.let { reader -> FeedSource.Load { url, _, _ -> WebLoader.Answer(reader.load(url, null), url) } } ?: Web(isOffline), keys, ModelClient.network(isOffline), listener, tools)

    private class Web(private val isOffline: () -> Boolean) : FeedSource.Load {
        override suspend fun load(address: String, body: String?, mark: String?) = load(address, body, mark, emptyMap())
        override suspend fun load(address: String, body: String?, mark: String?, headers: Map<String, String>) =
            try { WebLoader.ask(address, body, mark = mark, headers = headers) } catch (problem: java.io.IOException) { throw if (problem !is WebLoader.Refused && isOffline()) PageReader.Offline() else problem }
    }

    private object NoKeys : ModelKeys {
        override fun key(name: String): String? = null
        override fun set(name: String, key: String) = false
    }
}

/** Pairing and the connection that comes out of it. Use it from the main thread only; [scope] has to run there. */
class MobileSession(
    private val store: DeviceStore,
    private val transport: Transport,
    /** Lives as long as the app, so that a withdrawal still reaches the service after its page has closed. */
    internal val scope: CoroutineScope,
    internal val background: CoroutineContext = Dispatchers.Default,
    /** Where the reading state of paired services lies. */
    private val notes: File? = null,
    internal val standalone: Standalone? = null,
    /** Where the credential of the person's own Mac lies. Without it there is no sync with a Mac. */
    macStore: DeviceStore? = null,
    private val personalTransport: Transport = transport,
    internal val now: () -> Long = { System.currentTimeMillis() / 1000 },
) {
    val offline = OfflineShelf(notes, now)

    sealed interface Pairing {
        /** The person still has to agree. Nothing was sent. */
        class Confirm(val link: PairingLink) : Pairing
        class Sending(val link: PairingLink) : Pairing
        /** The request may have arrived. Trying again uses the same credential. */
        class Uncertain(val link: PairingLink) : Pairing
        data class Waiting(val status: PairingStatus) : Pairing
        data class Failed(val message: String) : Pairing

        val isBusy get() = this is Sending || this is Uncertain || this is Waiting
    }

    private val _connection = MutableStateFlow<Connection?>(null)
    private val _pairing = MutableStateFlow<Pairing?>(null)
    private val _current = MutableStateFlow<Connection?>(null)
    private val _restoring = MutableStateFlow(false)
    private val _restoreProblem = MutableStateFlow<String?>(null)
    private val _notice = MutableStateFlow<String?>(null)
    private val _remembers = MutableStateFlow(false)

    val connection: StateFlow<Connection?> = _connection.asStateFlow()
    /** What the screens show: the library of this phone, the connected service, or neither. */
    val current: StateFlow<Connection?> = _current.asStateFlow()
    val pairing: StateFlow<Pairing?> = _pairing.asStateFlow()
    /** True until a saved credential has been checked. */
    val restoring: StateFlow<Boolean> = _restoring.asStateFlow()
    val restoreProblem: StateFlow<String?> = _restoreProblem.asStateFlow()
    val notice: StateFlow<String?> = _notice.asStateFlow()
    /** Whether this device keeps the credential after the app ends. */
    val remembers: StateFlow<Boolean> = _remembers.asStateFlow()

    private class Waiter(val client: ReadingClient, val token: String)

    private var work: Job? = null
    private var waiting: Waiter? = null
    private var credential = ""
    /** The saved device that a pairing in progress would replace. */
    private var replaced: SavedDevice? = null

    private val busy get() = _pairing.value?.isBusy == true

    // The library of this phone

    var batchDevice = BatchLimit.Device.phone
    val serviceBatches = ServiceBatches(notes)
    suspend fun runServiceBatches() { connection.value?.let { serviceBatches.run(it) } }

    val library: LocalLibrary? get() = standalone?.library
    val inbox: Inbox? by lazy { library?.let { Inbox(this, File(it.root, "Inbox")) } }

    private var local: Connection? = null
    /** The subscriptions of this phone. */
    val subscriptions: Subscriptions? = standalone?.let { Subscriptions(it.library, it.feeds, this) }
    /** The summaries that this phone writes, and the model that the person chose for them. */
    val episodes: Episodes? = standalone?.let { Episodes(it.library, Assistant(it.library.root, it.keys, it.models), it.feeds, it.listener, this) }
    private var showsLocal = false
    /** 「最近关注」, 「机构观点」 and what they may spend. */
    val recentFocus = RecentFocus(scope)
    val orgViews = OrgViews(scope) { now() }
    val spending = Spending { now() }
    /** Behind [research]. It is there even where there is nothing to show. */
    internal val studies = Research(this)
    /** Research projects: those of this phone, and those of a service that opens them to phones. */
    val research: Research? get() = studies.takeIf { library != null || it.service != null }

    fun cloudResearch(isPhone: Boolean): CloudResearch? = connection.value?.cloudResearch(isPhone)

    /** Keeps the library of this phone and that of the person's own Mac alike. */
    val mac: MacSync? = if (standalone == null || macStore == null) null else MacSync(this, standalone.library, macStore, personalTransport)

    private val _librarySync = MutableStateFlow<LibrarySync?>(null)
    /** Keeps the library of this phone and the connected service alike. */
    val librarySync: StateFlow<LibrarySync?> = _librarySync.asStateFlow()

    private fun startLibrarySync(connection: Connection) {
        val library = library ?: return
        val local = openLibrary() ?: return
        val sync = LibrarySync(library, connection, local)
        _librarySync.value = sync
        if (!sync.isPossible) return
        local.store.changed = { sync.soon() }
        library.changed = { scope.launch { sync.soon() } }
        scope.launch { sync.resume() }
    }

    private fun stopLibrarySync() {
        _librarySync.value?.stop()
        _librarySync.value = null
        local?.store?.changed = null
        library?.changed = null
    }

    /** The lists of this phone show what the service has too. */
    private fun welcome(connection: Connection) {
        val library = library ?: return
        val local = openLibrary() ?: return
        local.welcome(Guests(connection, local, library))
        showLibrary()
    }

    /** Somebody reads an article of the service. */
    internal fun opened(page: ReaderPage, document: ReaderDocument, isReport: Boolean) {
        val connection = page.connection
        if (isReport || page.item.kind != ResourceKind.DOC || document.owner != connection.info.member || _connection.value !== connection) return
        local?.guests?.row(page.key)?.takeIf { it.away == ShelfItem.Away.OWN }?.let { _librarySync.value?.want(it.copy(away = null)) }
    }

    private fun choose() { _current.value = if (showsLocal) local else _connection.value }

    /** An article of this phone to be opened once its lists are on the screen. */
    var wanted: ShelfItem.Key? = null

    /** The library of this phone, also while a service is on the screen. */
    fun openLibrary(): Connection? {
        val parts = standalone ?: return null
        local?.let { return it }
        val info = LocalLibrary.INFO
        val store = ReadingStore(parts.library.notes, ReadingStore.Identity("local", info.workspace, info.member), scope, background)
        val new = Connection(ReadingClient(LocalLibrary.ROUTE, "local", parts.library.transport(store::states) { local?.guests?.snapshot() }, background), "local", info, ServiceMode.TEAM, Long.MAX_VALUE,
                             this, store, parts.library)
        new.clipper = Clipper(parts.library, parts.reader, parts.loader, parts.fitter, parts.tools, scope, background) { new.changed(it.id) }
        local = new
        return new
    }

    fun showLibrary() {
        val local = openLibrary() ?: return
        showsLocal = true
        library?.wasOpen = true
        choose()
        local.clipper?.run()
        begin()
    }

    private fun begin() {
        work { subscriptions?.checkIfDue() }
        work { episodes?.resume() }
    }

    /** Whether this phone belongs to a service, also before that has answered. */
    val isPaired get() = _connection.value != null || store.load() != null

    /** Something was stored from another app. Whoever has no service finds it when Spark opens. */
    fun stored() {
        if (_connection.value == null && store.load() == null) library?.wasOpen = true
    }

    /** The app comes to the front again. */
    fun resume() {
        if (!showsLocal && library != null && (library!!.wasOpen || isPaired)) showLibrary() else if (showsLocal) {
            local?.clipper?.run()
            begin()
        }
        mac?.resume()
        reconnect()
    }

    /** The network or the person came back. What waited for the service goes on. */
    fun reconnect() {
        mac?.let { scope.launch { it.run() } }
        val connection = _connection.value
        if (connection == null) {
            if (_restoreProblem.value != null && !_restoring.value) restore()
            return
        }
        scope.launch { connection.sync.resume() }
        _librarySync.value?.let { scope.launch { it.resume() } }
        local?.guests?.let { scope.launch { it.refresh(always = false) } }
    }

    /** What the reader did last goes to the service before the app sleeps. */
    suspend fun leave() {
        mac?.rest()
        flush()
        local?.clipper?.leave()
        val connection = _connection.value ?: return
        for (page in connection.pages.values.toList()) if (page.isOpen && page.state.value.document != null) page.leave()
        connection.sync.drain()
        flush()
    }

    /** Work that must not stop when its screen closes. */
    fun work(run: suspend () -> Unit) { scope.launch { run() } }

    /** The app is put away, and may be ended without another word. */
    fun flush() {
        local?.store?.flush()
        _connection.value?.store?.flush()
        subscriptions?.leave()
    }

    // Opening a link

    /** Shows what the link asks for. Opening a link never contacts anyone. */
    fun open(text: String) = confirm { PairingLink.parse(text) }

    /** Only for a service with a public certificate, because nobody can compare a fingerprint by hand. */
    fun open(service: ServiceMode, address: String, code: String) =
        confirm("请核对服务地址和配对码。地址以 https:// 开头，配对码共43个字符。") {
            PairingLink(service, ServiceRoute(listOf(address.trim())), code.trim())
        }

    private fun confirm(problem: String? = null, link: () -> PairingLink) {
        // A link that arrives during a pairing must not throw away its one-time code.
        if (busy) return
        _pairing.value = try {
            Pairing.Confirm(link())
        } catch (failure: LinkProblem) {
            Pairing.Failed(problem ?: failure.kind.words)
        }
    }

    // Pairing

    fun confirmPairing(label: String, remember: Boolean) {
        val link = when (val now = _pairing.value) {
            is Pairing.Confirm -> now.link.also { credential = DeviceCredential.make() }
            is Pairing.Uncertain -> now.link
            else -> return
        }
        _pairing.value = Pairing.Sending(link)
        val name = label.trim().let { it.substring(0, it.offsetByCodePoints(0, minOf(60, it.codePointCount(0, it.length)))) }
        val chosen = credential
        work?.cancel()
        if (link.service == ServiceMode.PERSONAL) {
            // The service keeps its credential, whatever becomes of this.
            waiting = null
            replaced = null
        }
        work = scope.launch {
            try {
                val channel = if (link.service == ServiceMode.PERSONAL) personalTransport else transport
                val paired = ReadingClient.pair(link, name.ifEmpty { "手机" }, chosen, channel, background)
                if (link.service == ServiceMode.PERSONAL) waitForMac(paired.client, paired.token, paired.status)
                else wait(paired.client, paired.token, link.service, paired.status, remember)
            } catch (problem: ReadingProblem) {
                if (problem.kind == Kind.LOST) _pairing.value = Pairing.Uncertain(link) else endPairing(pairingMessage(problem, link))
            }
        }
    }

    /** The person allows this phone on the Mac. Nothing of a connected service changes. */
    private suspend fun waitForMac(client: ReadingClient, token: String, first: PairingStatus) {
        waiting = Waiter(client, token)
        var status = first
        while (true) {
            when (status.state) {
                PairingStatus.State.ALLOWED -> {
                    if (mac?.adopt(SavedDevice(ServiceMode.PERSONAL, client.route, token)) != true) {
                        try { client.leave() } catch (_: ReadingProblem) {}
                        return endPairing(if (mac == null) "这部手机上没有资料库，不能与 Mac 同步。" else NOT_KEPT_MAC)
                    }
                    waiting = null
                    _pairing.value = null
                    credential = ""
                    work = null
                    showLibrary()
                    mac?.resume()
                    // The check of a saved service gave way to this pairing.
                    if (_connection.value == null) restore()
                    return
                }
                PairingStatus.State.DENIED -> return endPairing("配对被拒绝。请核对数字，在 Mac 上重新生成二维码再试。")
                PairingStatus.State.WAITING -> {
                    if (status.digits == null) return endPairing(message(ReadingProblem(Kind.UNREADABLE)))
                    _pairing.value = Pairing.Waiting(status)
                }
            }
            delay(2000)
            try {
                status = client.status()
            } catch (problem: ReadingProblem) {
                val late = status.state == PairingStatus.State.WAITING && status.expires <= now()
                if (!late && !problem.endsSession) continue
                return endPairing(if (late) "等待确认已超过五分钟。请在 Mac 上重新生成二维码。" else "配对请求已失效。请在 Mac 上重新生成二维码。")
            }
        }
    }

    private suspend fun wait(client: ReadingClient, token: String, service: ServiceMode, first: PairingStatus, remember: Boolean) {
        waiting = Waiter(client, token)
        replaced = store.load()?.let { if (it.token == token) it.earlier else it }
        // Keep it now, so that an answer given while the app is closed is not lost.
        if (remember) _remembers.value = store.save(SavedDevice(service, client.route, token, replaced?.copy(earlier = null)))
        var status = first
        while (true) {
            when (status.state) {
                PairingStatus.State.ALLOWED -> try {
                    return finish(client, token, service, status, remember)
                } catch (problem: ReadingProblem) {
                    // Allowed, but the first reading call may not have got through. Then keep trying.
                    if (problem.kind != Kind.UNREACHABLE && problem.kind != Kind.LOST) {
                        try { client.leave() } catch (_: ReadingProblem) {}
                        return endPairing(message(problem))
                    }
                }
                PairingStatus.State.DENIED -> return endPairing("配对被拒绝。请核对数字，重新生成二维码再试。")
                PairingStatus.State.WAITING -> {
                    if (status.digits == null) return endPairing(message(ReadingProblem(Kind.UNREADABLE)))
                    _pairing.value = Pairing.Waiting(status)
                }
            }
            delay(2000)
            try {
                status = client.status()
            } catch (problem: ReadingProblem) {
                // Without an answer from the service nobody knows whether the page allowed it.
                if (!problem.endsSession) continue
                // The clock only chooses the words. The answer may have been given while this phone was locked.
                val late = status.state == PairingStatus.State.WAITING && status.expires < now()
                return endPairing(if (late) "等待确认已超过五分钟。请重新生成二维码。" else "配对请求已失效。请重新生成二维码。")
            }
        }
    }

    private suspend fun finish(client: ReadingClient, token: String, service: ServiceMode, status: PairingStatus, remember: Boolean) {
        val info = client.capabilities()
        if (info.service != service.key || !info.paired) throw ReadingProblem(Kind.WRONG_SERVICE)
        val old = _connection.value
        if (remember) {
            _remembers.value = store.save(SavedDevice(service, client.route, token))
            // What is still there belongs to the device that is given back now.
            if (!_remembers.value && store.load()?.let { it.token != token } == true) store.clear()
        } else {
            _remembers.value = !store.clear()
        }
        // This phone reads one space at a time, so it gives the earlier one back.
        withdraw(old?.client ?: replaced?.let { ReadingClient(it.route, it.token, transport, background) })
        stopLibrarySync()
        local?.dismiss()
        val identity = ReadingStore.Identity(service.key, info.workspace, info.member)
        old?.end(keepsQuotes = old.store.identity == identity)
        ReadingStore.dropQuotes(notes, scope, except = identity)
        val new = Connection(client, token, info, service, status.expires, this, ReadingStore(notes, identity, scope, background))
        new.store.meet(client.route.place)
        offline.attach(new, remember && _remembers.value)
        _connection.value = new
        choose()
        waiting = null
        replaced = null
        // A link opened while a saved connection was being checked still waits for its answer.
        if (busy) _pairing.value = null
        credential = ""
        _restoring.value = false
        _restoreProblem.value = null
        _notice.value = if (remember && !_remembers.value) NOT_KEPT else null
        new.sync.start()
        startLibrarySync(new)
        welcome(new)
    }

    /** Words of the person's own material stay when only the thirty days are over. */
    private fun Connection.end(keepsQuotes: Boolean) {
        sync.stop()
        if (!keepsQuotes) store.dropQuotes()
        store.flush()
        ended = true
        // What the projects of this service said goes too. Those of the phone are no part of it.
        if (!isLocal) session.studies.dropService()
        pages.values.forEach { it.end() }
        pages.clear()
    }

    private fun withdraw(client: ReadingClient?, after: Job? = null) {
        if (client == null) return
        scope.launch {
            // Leaving before the request has gone out would withdraw nothing.
            after?.join()
            try { client.leave() } catch (_: ReadingProblem) {}
        }
    }

    private fun endPairing(message: String) {
        credential = ""
        _pairing.value = Pairing.Failed(message)
        keepEarlierDevice()
    }

    /** A pairing that did not work out leaves the earlier device as it was. */
    private fun keepEarlierDevice() {
        val asked = waiting
        if (asked != null && store.load()?.token == asked.token) store.clear()
        replaced?.let(store::save)
        waiting = null
        replaced = null
        _remembers.value = store.load() != null
        work = null
        // The check of a saved device gave way to this pairing.
        if (_connection.value == null) restore()
    }

    /** Closes the pairing page. A request that is waiting is withdrawn. */
    fun cancelPairing() {
        val page = _pairing.value
        _pairing.value = null
        // Closing a page that has sent nothing leaves the check of a saved device alone.
        if (page?.isBusy != true) return
        val stopped = work
        stopped?.cancel()
        work = null
        val client = when (page) {
            // It may have been registered, so withdraw it with the credential it would have.
            is Pairing.Sending -> ReadingClient(page.link.route, credential, transport, background)
            is Pairing.Uncertain -> ReadingClient(page.link.route, credential, transport, background)
            else -> waiting?.client
        }
        withdraw(client, after = stopped)
        credential = ""
        keepEarlierDevice()
    }

    // Restarting, leaving and losing access

    fun restore() {
        if (_connection.value != null || work != null) return
        val saved = store.load() ?: return offline.clear()
        _restoring.value = true
        _restoreProblem.value = null
        _remembers.value = true
        replaced = saved.earlier
        val client = ReadingClient(saved.route, saved.token, transport, background)
        work = scope.launch {
            try {
                val status = client.status()
                if (status.state == PairingStatus.State.ALLOWED) {
                    finish(client, saved.token, saved.service, status, remember = true)
                } else {
                    _restoring.value = false
                    wait(client, saved.token, saved.service, status, remember = true)
                    // A refusal may have started the check of the earlier device, which is the current work now.
                    return@launch
                }
            } catch (problem: ReadingProblem) {
                _restoring.value = false
                val earlier = replaced
                if (problem.endsSession && earlier != null) {
                    // The app was closed during a pairing that came to nothing.
                    replaced = null
                    store.save(earlier)
                    work = null
                    return@launch restore()
                } else if (problem.isExpiry) {
                    offline.clear()
                    // Kept, so that a new pairing gives this device back.
                    _remembers.value = false
                    _notice.value = EXPIRED
                } else if (problem.endsSession) {
                    store.clear()
                    offline.clear()
                    ReadingStore.dropQuotes(notes, scope)
                    _remembers.value = false
                    _notice.value = ENDED
                } else {
                    val cached = if (problem.kind == ReadingProblem.Kind.UNREACHABLE || problem.isLost) offline.resume(saved) else null
                    if (cached != null && (cached.entries.isNotEmpty() || withContext(background) {
                            DocumentEditor.hasDraft(library, saved, cached.info)
                        }) &&
                        cached.expires > now() && offline.on.value && store.load() == saved && _connection.value == null) {
                        val info = cached.info
                        val identity = ReadingStore.Identity(saved.service.key, info.workspace, info.member)
                        val offlineConnection = Connection(client, saved.token, info, saved.service, cached.expires, this@MobileSession,
                            ReadingStore(notes, identity, scope, background))
                        offlineConnection.store.meet(saved.route.place)
                        _connection.value = offlineConnection
                        choose()
                        offlineConnection.sync.start()
                        startLibrarySync(offlineConnection)
                        welcome(offlineConnection)
                        _notice.value = if (cached.entries.isEmpty()) "当前离线，可在「我的」里继续写服务草稿。" else "当前离线，可在「我的」里打开已保存的文章。"
                    } else _restoreProblem.value = message(problem)
                }
            }
            work = null
        }
    }

    fun setRemember(on: Boolean) {
        if (!on) offline.clear()
        val connection = _connection.value ?: return
        if (on) {
            _remembers.value = store.save(SavedDevice(connection.service, connection.route, connection.token))
            _notice.value = if (_remembers.value) null else NOT_KEPT
        } else {
            _remembers.value = !store.clear()
        }
    }

    /** Removes this device from the service and forgets everything it showed. */
    fun disconnect(): Job {
        val connection = _connection.value
        val saved = store.load()
        val client = connection?.client ?: saved?.let { ReadingClient(it.route, it.token, transport, background) }
        // Given up as well, or a pairing that fails later would bring it back.
        val earlier = (saved?.earlier ?: replaced)?.takeIf { !busy }
        if (!busy) replaced = null
        forget(connection?.token ?: saved?.token, null)
        return scope.launch {
            // Its service may not answer for a long time.
            earlier?.let { launch { try { ReadingClient(it.route, it.token, transport, background).leave() } catch (_: ReadingProblem) {} } }
            try {
                client?.leave()
            } catch (problem: ReadingProblem) {
                if (!problem.endsSession) _notice.value = "已在这台设备上断开，但服务没有答复。请到电脑上的设备列表里解除这台设备。"
            }
        }
    }

    private fun forget(token: String?, message: String?, isExpired: Boolean = false) {
        // A new pairing in progress does not depend on the connection that ended.
        if (!busy) {
            work?.cancel()
            work = null
        }
        stopLibrarySync()
        local?.dismiss()
        offline.clear()
        _connection.value?.end(keepsQuotes = isExpired)
        if (!isExpired) ReadingStore.dropQuotes(notes, scope)
        _connection.value = null
        choose()
        _restoring.value = false
        _restoreProblem.value = null
        if (replaced?.token == token) replaced = null
        if (store.load()?.token == token && !isExpired) store.clear()
        _remembers.value = false
        _notice.value = message
    }

    /** Asks whether this device may still read, without reading anything. */
    suspend fun recheck() {
        val connection = _connection.value ?: return
        try {
            connection.client.status()
        } catch (problem: ReadingProblem) {
            check(problem, connection)
        }
    }

    /** A refused reading call may concern one item only, so ask about the credential itself before clearing. */
    internal suspend fun check(problem: ReadingProblem, failed: Connection) {
        if (!problem.endsSession || _connection.value !== failed) return
        // Not in the scope of the page that asked: closing the page must not stop the check.
        scope.launch {
            var isExpired = false
            try {
                if (failed.client.status().state == PairingStatus.State.ALLOWED) return@launch
            } catch (again: ReadingProblem) {
                if (!again.endsSession) return@launch
                isExpired = again.isExpiry
            }
            if (_connection.value === failed) forget(failed.token, if (isExpired) EXPIRED else ENDED, isExpired)
        }.join()
    }

    internal companion object {
        const val NOT_KEPT = "无法在这台设备上安全保存凭据，退出 App 后需要重新配对。"
        const val NOT_KEPT_MAC = "无法在这部手机上安全保存凭据，没有配对。"
        const val EXPIRED = "这台设备的授权满30天，已经到期。重新配对同一个账号后，这里的划线、笔记和阅读位置都还在。"
        const val ENDED = "这台设备的授权已结束，可能已过期或被解除。请重新配对。"

        fun pairingMessage(problem: ReadingProblem, link: PairingLink): String = when {
            link.service == ServiceMode.PERSONAL && problem.kind == Kind.UNREACHABLE -> "连不上 Mac。请确认手机和 Mac 在同一个局域网，Mac 上的 Spark 开着，「与手机和平板同步」已打开。"
            link.service == ServiceMode.PERSONAL && problem.kind == Kind.CERTIFICATE -> "Mac 的证书与二维码不一致，已停止连接，没有发出配对码。请在 Mac 上重新生成二维码。"
            problem.reason == "pairing_used" -> "配对码已被使用。如果不是你操作的，请在电脑上拒绝那个请求，再重新生成二维码。"
            problem.reason == "invalid_pairing" || problem.reason == "invalid_credential" -> "配对码已过期或已作废。请重新生成二维码。"
            problem.reason == "access_denied" -> "这个账号不能配对设备，或已经失去访问权限。"
            problem.kind == Kind.CERTIFICATE && link.route.certificate == null -> "服务的证书不受信任，已停止连接。"
            problem.kind == Kind.CERTIFICATE -> "服务的证书与二维码不一致，已停止连接，没有发出配对码。请回到电脑上重新生成二维码。"
            problem.kind == Kind.WRONG_SERVICE -> "连到的服务与二维码写明的不一致，已撤销这次配对。"
            problem.kind == Kind.UNREACHABLE && link.route.certificate != null ->
                "连不上电脑上的 Spark Team。请确认手机和电脑在同一个局域网，并且 Spark Team 正在运行。"
            else -> message(problem)
        }

        fun message(problem: ReadingProblem): String = when (problem.kind) {
            Kind.LIBRARY -> problem.reason.orEmpty()
            Kind.UNREACHABLE -> "连不上服务，请检查网络后重试。"
            Kind.LOST -> "没有收到完整答复，请重试。"
            Kind.CERTIFICATE -> "服务的证书与配对时不一致，已停止连接。如果电脑更换过证书，请重新配对。"
            Kind.WRONG_SERVICE -> "服务的类型与配对时不一致。"
            Kind.UNREADABLE -> UNREADABLE
            Kind.REFUSED -> when (problem.status) {
                413 -> if (problem.reason == "storage_limit") "你的存储空间已满，请联系管理员提高上限。" else UNREADABLE
                404 -> "找不到这份资料，它可能已被移除，或不再与你共享。"
                409 -> "资料刚刚更新过，请重新打开。"
                429 -> "请求太频繁，请稍后再试。"
                401, 403 -> "没有权限读取。"
                in 500..599 -> "服务暂时出错，请稍后重试。"
                else -> UNREADABLE
            }
        }

        private const val UNREADABLE = "服务的答复无法读取，请更新 Spark 后重试。"
    }
}
