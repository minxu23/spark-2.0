package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.Base64
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.coroutines.CoroutineContext
import kotlin.math.abs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.longOrNull

/** Something the person collected: a web page, words of their own, or files. */
class Clip(
    val title: String,
    val address: String? = null,
    /** The words that were shared, or a note written in Spark. */
    val text: String = "",
    val remark: String = "",
    val files: List<NamedFile> = emptyList(),
    /** The same one again is stored once. */
    val id: String = UUID.randomUUID().toString(),
    /** The title is only what stood beside the link, so the one of the page is better. */
    val isGuess: Boolean = false,
    /** Explicit manual episode capture, independent of subscription status. */
    val podcast: String? = null,
    val selection: Boolean = false,
    val studyPlaylist: Boolean = false,
    /** Already in the page text, unlike files shared by the person. */
    val placedPictures: Set<String> = emptySet(),
) {
    val linkOnly get() = !selection && address != null && text.isEmpty() && files.isEmpty() && podcast == null
    /** The text of the document. A page that was not read says so, so its link is never taken for the whole article. */
    internal val body: String
        get() {
            val parts = mutableListOf<String>()
            if (remark.isNotEmpty()) parts += remark
            if (text.isNotEmpty()) parts += if (address == null || !selection && text.length > 200) text else text.split("\n").joinToString("\n") { "> $it" }
            if (address != null) {
                parts += "原网页：$address"
                if (text.isEmpty() && files.isEmpty()) parts += LocalLibrary.PLACEHOLDER
            }
            parts += files.filterNot { it.name in placedPictures }.map { "![[${it.name}]]" }
            return parts.joinToString("\n\n")
        }
}

class NamedFile(val name: String, val data: ByteArray) {
    val isPdf get() = name.endsWith(".pdf", true) && Paper.isPdf(data)
}

/**
 * 「本机资料库」: the person's own materials on this phone, for which no service is needed.
 *
 * It answers the same requests as a service, so every screen that reads a service also reads this library.
 * Each document has a folder of its own. A change writes the new text beside the old one and then replaces
 * the entry, so a document is there in its old or in its new form and never in between.
 * The folders and the rules follow `LocalLibrary.swift`.
 */
class LocalLibrary(val root: File, private val context: CoroutineContext = Dispatchers.IO, private val relatedBoundaries: (String) -> Set<Int> = Related::boundaries, private val clock: () -> Long = { System.currentTimeMillis() / 1000 }) {
    class Problem(val kind: Kind) : Exception(kind.words) {
        enum class Kind(val words: String) {
            DUPLICATE("这个网页已收录，请打开已存文章。"),
            CLOSED("本机资料库暂时读不出来，内容仍在这台设备上。请稍后再试。"),
            DISK("没有存进本机资料库。请检查剩余空间后重试。"),
            MISSING("这一篇在这台设备上的文件不完整。"),
            CHANGED("这篇刚刚改过。请看过最新内容再试。"),
            GONE("这篇已经不在资料库里。"),
            TOO_LARGE("文件合计超过10 MB，没有存下。"),
            TOO_MANY("一次最多收录32个文件。"),
            EMPTY("没有可以收录的内容。"),
        }

        val words get() = kind.words
    }

    /** What the person did with an article. It lives in the reading state of this phone and not in the library. */
    class State internal constructor(val read: Boolean = false, val starred: Boolean = false, val later: Boolean = false, internal val marks: List<Mark> = emptyList(), internal val reflection: String = "",
                                     /** When somebody last read it here, in Unix seconds. */ internal val opened: Long? = null,
                                     /** The accounts that some of the notes came from. */ internal val accounts: Set<String> = emptySet(),
                                     /** Notes that only the service knows. */ internal val more: Int = 0, internal val tags: List<String> = emptyList()) {
        internal class Mark(val id: String, val quote: String, val note: String)
        val notes get() = marks.size + more + if (reflection.isEmpty()) 0 else 1

        /** Whatever was done on one side counts for both. The words of the notes are those of this phone. */
        internal fun with(other: State) = State(read || other.read, starred || other.starred, later || other.later, marks, reflection,
                                                listOfNotNull(opened, other.opened).maxOrNull(), accounts, maxOf(notes, other.notes) - marks.size - if (reflection.isEmpty()) 0 else 1, tags)
    }

    /** How much there is from one source. */
    data class Tally(val count: Int, val unread: Int, /** When the newest one came. */ val latest: Long)

    @Serializable
    internal data class Entry(
        val version: Int = 1,
        val id: String,
        val title: String,
        val rev: Int,
        val created: Long,
        val updated: Long,
        val category: String = "",
        val source: String = "",
        val summary: String = "",
        val archived: Boolean = false,
        val files: List<Attached> = emptyList(),
        val page: Page? = null,
        val link: String? = null,
        val author: String? = null,
        val published: Long? = null,
        /** The digest of the collected item that it was made of. */
        val collected: String? = null,
        val excerptOnly: Boolean = false,
        /** The subscription that brought it, and what the source says about it. */
        val feed: String? = null,
        val singleEpisode: Boolean = false,
        val studyPlaylist: Boolean = false,
        val seconds: Int? = null,
        val audio: String? = null,
        val video: String? = null,
        val transcript: String? = null,
        /** The addresses of that subscription, as the person entered it and where the feed lay. */
        val from: List<String> = emptyList(),
        /** The feed itself gave more of the text than the entry shows. It lies beside the article, for a page that cannot be read. */
        val hasGiven: Boolean = false,
        /** The model that wrote the summary above the text. */
        val writer: String? = null,
        /** What was said lies beside the article. */
        val hasWords: Boolean = false,
        /** The person changed the text of something that a subscription brought, or had something added to it. */
        val isEdited: Boolean = false,
        /** The account of a service that it came from. It does not go on to another one. */
        val origin: String? = null,
        /** The articles that a report was made of. */
        val sources: List<String>? = null,
        /** Its text is that of a paper, whatever category it lies in. */
        val holdsPaper: Boolean = false,
        /** Of a talk at a meeting: the track it belongs to, and its number in the list of its meeting. */
        val track: String? = null,
        val number: Int? = null,
        /** What the Mac says it is, when it is none of the talks or episodes: `overview`, `index` or `theme`. */
        val role: String? = null,
    ) {
        val isPaper get() = holdsPaper || category == Paper.CATEGORY

        @Serializable
        data class Attached(val name: String, val digest: String, val size: Int)

        /** The text of the web page is still to be read, or could not be read for this reason. */
        @Serializable
        data class Page(/** Of the web, or `file:` and the name of the PDF that lies beside the article. */ val address: String, /** The title that was only guessed. */ val guess: String? = null, val reason: String? = null,
                        /** How often reading it began and never ended. */ val begun: Int = 0)
    }

    class Trashed(val id: String, val title: String, val rev: Int, val updated: Long)
    class Content(val title: String, val body: String, val rev: Int)

    internal val removedPictures = RemovedPictures(root)
    private val documents = File(root, "Documents")
    /** The research projects of this phone, which its pages ask for in the way of a service. */
    internal val studies = PhoneResearch(File(root, PhoneResearch.FOLDER), clock)
    val watch by lazy { PhoneWatch(this) }
    private val lock = Mutex()
    private var entries = mutableMapOf<String, Entry>()
    private var loaded = false
    /** Told after every change of an article, on any thread. */
    @Volatile internal var changed: (() -> Unit)? = null
    /** The lists as they were sorted last, until something changes. */
    private val ordered = mutableMapOf<ShelfOrder, List<Entry>>()
    private var joined: Joined? = null

    private fun changedLists() {
        ordered.clear()
        joined = null
    }
    /** Entries that a newer Spark wrote or that are broken. They stay as they are. */
    var damaged = 0
        private set

    /** The groups that the lists show as one row. */
    internal var rules: () -> List<FoldRule> = { emptyList() }

    /** Where the reading state of this library lies. Apart from that of the services, so nothing that clears theirs comes here. */
    internal val notes = File(root, "Reading")

    /** Whether the person was in the library when the app was left. */
    internal var wasOpen: Boolean
        get() = File(root, "open").exists()
        set(on) {
            val mark = File(root, "open")
            try { if (on) { root.makeFolder(); mark.createNewFile() } else mark.delete() } catch (_: IOException) {}
        }

    private suspend fun <T> work(run: () -> T): T = withContext(context) {
        lock.withLock {
            load()
            run()
        }
    }

    // Files

    /** Remembers what the person deleted for good. A folder that is merely missing or broken says nothing about that. */
    private fun grave(id: String) = File(File(root, "Deleted"), id)
    internal fun draft(id: String) = File(File(root, "Drafts"), "$id.json")
    private fun folder(id: String) = File(documents, id)
    private fun file(entry: Entry, rev: Int = entry.rev) = File(folder(entry.id), "body-$rev.md")

    private fun load() {
        if (loaded) return
        if (!documents.exists()) { loaded = true; return }
        val folders = documents.listFiles() ?: throw Problem(Problem.Kind.CLOSED)
        val found = mutableMapOf<String, Entry>()
        var broken = 0
        for (folder in folders) {
            // Left behind when the app was ended while it wrote a new one.
            if (folder.name.startsWith(".new-")) { folder.deleteRecursively(); continue }
            if (!NAME.matches(folder.name)) continue
            val data = try { File(folder, "entry.json").contents() } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) }
            val entry = data?.let { decodeOrNull<Entry>(String(it)) }
            if (entry == null || entry.version != 1 || entry.id != folder.name) broken += 1 else found[entry.id] = entry
        }
        entries = found
        changedLists()
        damaged = broken
        loaded = true
    }

    private fun givenFile(entry: Entry) = File(folder(entry.id), GIVEN)
    private fun given(entry: Entry): String? =
        if (!entry.hasGiven) null else try { givenFile(entry).contents()?.let { String(it) } } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) }

    private fun text(entry: Entry): String =
        try { file(entry).contents()?.let { String(it) } } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) } ?: throw Problem(Problem.Kind.MISSING)

    private inline fun <T> writing(run: () -> T): T = try { run() } catch (_: IOException) { throw Problem(Problem.Kind.DISK) }

    private fun save(entry: Entry): Entry {
        writing { File(folder(entry.id), "entry.json").replace(json.encodeToString(entry).toByteArray()) }
        entries[entry.id] = entry
        changedLists()
        changed?.invoke()
        return entry
    }

    /** Only for tests, which need articles of any age and origin. */
    internal suspend fun make(entry: Entry, body: String) = work { create(entry, body, emptyList()) }

    private fun create(entry: Entry, body: String, files: List<ByteArray>, beside: Map<String, ByteArray> = emptyMap()): Entry {
        val making = File(documents, ".new-" + UUID.randomUUID())
        try {
            File(making, "files").makeFolder()
            entry.files.zip(files).forEach { (file, data) -> File(File(making, "files"), file.digest).replace(data) }
            File(making, "body-${entry.rev}.md").replace(body.toByteArray())
            beside.forEach { (name, data) -> File(making, name).replace(data) }
            File(making, "entry.json").replace(json.encodeToString(entry).toByteArray())
            if (folder(entry.id).exists()) throw FileAlreadyExistsException(entry.id)
            Files.move(making.toPath(), folder(entry.id).toPath(), StandardCopyOption.ATOMIC_MOVE)
            // It is back, so an earlier deletion says nothing any more.
            grave(entry.id).delete()
        } catch (_: IOException) {
            making.deleteRecursively()
            throw Problem(Problem.Kind.DISK)
        }
        entries[entry.id] = entry
        changedLists()
        changed?.invoke()
        return entry
    }

    private fun replace(old: Entry, title: String, body: String, change: (Entry) -> Entry = { it }): Entry {
        val new = change(old.copy(title = title, rev = old.rev + 1, updated = clock(), summary = excerpt(body)))
        writing { file(new).replace(body.toByteArray()) }
        try { save(new) } catch (problem: Problem) {
            file(new).delete()
            throw problem
        }
        file(old).delete()
        return new
    }

    /** Lie beside the others before the entry names them. */
    private fun add(files: List<NamedFile>, id: String): List<Entry.Attached> = writing {
        val place = File(folder(id), "files")
        if (files.isNotEmpty()) place.makeFolder()
        files.map { file -> attached(file).also { File(place, it.digest).replace(file.data) } }
    }

    private fun attached(file: NamedFile) = Entry.Attached(file.name, fingerprint(file.data), file.data.size)

    private fun named(id: String, present: Boolean = false): Entry =
        entries[id]?.takeIf { !present || !it.archived } ?: throw Problem(Problem.Kind.GONE)

    // Collecting

    /** The article that came from the same page, unless it lies in the trash. */
    private fun matchingPaper(file: NamedFile): Entry? {
        val sum = fingerprint(file.data)
        return entries.values.firstOrNull { row ->
            !row.archived && row.isPaper && row.files.firstOrNull { it.name.endsWith(".pdf", true) }?.digest == sum &&
                File(File(folder(row.id), "files"), sum).isFile
        }
    }

    suspend fun existingPaper(file: NamedFile): ShelfItem? = work {
        if (!file.isPdf) null else matchingPaper(file)?.let { row(it, null) }
    }

    suspend fun known(address: String): ShelfItem? = work {
        val page = WebAddress.identity(address)
        entries.values.asSequence().filter { !it.archived && !it.excerptOnly && it.link != null && WebAddress.identity(it.link) == page }
            .maxWithOrNull(compareBy<Entry> { it.page == null }.thenBy { it.updated })?.let { row(it, null) }
    }

    internal suspend fun item(id: String, state: State? = null): ShelfItem? = work { entries[id]?.takeIf { !it.archived }?.let { row(it, state) } }

    /** Takes in something that was collected on this phone. The same item again is there already. */
    suspend fun collect(clip: Clip): String = collect(clip, keepBody = false)

    /** Restores a complete article whose body already describes its attachments. */
    internal data class Original(val id: String, val rev: Int, val address: String)

    internal suspend fun collect(clip: Clip, keepBody: Boolean, original: Original? = null, protectLink: Boolean = false): String {
        if (clip.selection && !SparkText.hasVisibleText(clip.text)) throw Problem(Problem.Kind.EMPTY)
        if (clip.files.size > MOST_FILES) throw Problem(Problem.Kind.TOO_MANY)
        if (clip.files.sumOf { it.data.size.toLong() } + clip.text.length > MOST_BYTES) throw Problem(Problem.Kind.TOO_LARGE)
        if (clip.address == null && clip.files.isEmpty() && !SparkText.hasVisibleText(clip.text)) throw Problem(Problem.Kind.EMPTY)
        val names = safeNames(clip.files.map { it.name })
        val named = Clip(clip.title, clip.address, clip.text, clip.remark, clip.files.zip(names) { file, name -> NamedFile(name, file.data) }, clip.id, clip.isGuess, selection = clip.selection, placedPictures = clip.placedPictures)
        return work {
            if (original != null) {
                val old = entries[original.id]
                if (old == null || old.archived || old.rev != original.rev || old.category != "剪藏" ||
                    old.link?.let(WebAddress::encrypted) != original.address || clip.address != original.address)
                    throw Problem(Problem.Kind.CHANGED)
            }
            if (protectLink && clip.address != null && clip.linkOnly) {
                val key = WebAddress.identity(clip.address)
                if (entries.values.any { !it.archived && !it.excerptOnly && it.link != null && WebAddress.identity(it.link) == key && it.id != clip.id })
                    throw Problem(Problem.Kind.DUPLICATE)
            }
            // A PDF alone is a paper, as in Spark 1.0. Beside words or other files it belongs to a note.
            val paper = names.singleOrNull()?.takeIf { clip.address == null && clip.text.isEmpty() && it.endsWith(".pdf", ignoreCase = true) }
            if (paper != null && named.files.single().isPdf) {
                matchingPaper(named.files.single())?.let {
                    if (clip.remark.isNotBlank()) throw Problem(Problem.Kind.DUPLICATE)
                    return@work it.id
                }
            }
            val podcast = clip.podcast?.trim()?.take(200)?.takeIf { it.isNotEmpty() && clip.address != null && clip.files.isEmpty() }
            if (podcast != null) entries.values.firstOrNull { !it.excerptOnly && !it.archived && it.link != null &&
                WebAddress.identity(it.link) == WebAddress.identity(clip.address!!) }?.let {
                if (it.singleEpisode && it.source == podcast && it.title == clip.title.trim()) return@work it.id
                throw Problem(Problem.Kind.DUPLICATE)
            }
            val title = clip.title.trim().firstPoints(TITLE_LIMIT)
            val words = if (keepBody && names == clip.files.map { it.name }) clip.text else named.body
            val mark = digest(title, words)
            var id = clip.id
            entries[id]?.let { known ->
                if (known.collected == mark) return@work id
                // The same name every time, because the item may come again.
                id = name(id + mark)
                if (id in entries) return@work id
            }
            val attachments = named.files.map(::attached)
            val unwanted = if (clip.placedPictures.isEmpty()) emptySet() else removedPictures.known()
            val dropped = attachments.filter { it.name in clip.placedPictures && it.digest in unwanted }.map { it.name }.toSet()
            val body = if (paper == null) PictureRemoval.without(dropped, words) else words + "\n\n" + UNREAD
            create(Entry(id = id, title = title, rev = 1, created = clock(), updated = clock(),
                         // The words of a video are not on its page.
                         category = if (podcast != null) "播客" else if (paper != null) Paper.CATEGORY else if (clip.address == null) "随手记" else "剪藏",
                         source = podcast ?: clip.address?.let(WebAddress::host).orEmpty().take(200), singleEpisode = podcast != null, studyPlaylist = podcast != null && clip.studyPlaylist,
                         summary = excerpt(body), files = attachments.filterNot { it.name in dropped }, page = (paper?.let { "file:$it" } ?: clip.address?.takeIf { clip.text.isEmpty() && clip.files.isEmpty() && WebAddress.video(it) == null })?.let { Entry.Page(it, guess = title.takeIf { clip.isGuess }) },
                         link = clip.address, collected = mark, excerptOnly = !keepBody && (clip.selection || clip.files.isNotEmpty() && clip.text.isEmpty())), body, named.files.filterNot { it.name in dropped }.map { it.data })
            id
        }
    }

    /** Stores other words of an article beside it, with all that lies beside the text. */
    internal suspend fun duplicate(id: String, title: String, body: String): String = work {
        val old = named(id)
        val files = old.files.map { file ->
            try { File(File(folder(id), "files"), file.digest).contents() } catch (_: IOException) { null } ?: throw Problem(Problem.Kind.MISSING)
        }
        create(old.copy(id = UUID.randomUUID().toString(), title = title.trim().firstPoints(TITLE_LIMIT), rev = 1, created = clock(), updated = clock(), summary = excerpt(body),
                        archived = false, page = null, collected = null, hasGiven = false, isEdited = true), body, files,
               // The summary is known by these words, and the copy speaks of the same episode.
               (listOf(WORDS) + MADE).mapNotNull { name -> try { File(folder(id), name).contents() } catch (_: IOException) { null }?.let { name to it } }.toMap()).id
    }

    internal suspend fun uncollected(items: List<FeedItem>, of: Feed): List<FeedItem> = work {
        items.filter { alreadyCollected(it, of) == null }
    }

    private fun alreadyCollected(item: FeedItem, of: Feed): String? {
        val id = "feed-" + FeedItem.stamp(of.id + "\n" + item.stamp)
        val link = item.link.ifEmpty { null }
        val title = item.title.firstPoints(TITLE_LIMIT)
        // A feed may name any address. It must not keep the article of that site out with words of its own.
        fun isFrom(old: Entry, site: String?) = old.feed == null || old.feed == of.id || old.from.isEmpty() || old.from.any { WebAddress.owner(it) == site }
        fun isTrue(old: Entry) = WebAddress.owner(link!!).let { WebAddress.owner(of.address) != it || isFrom(old, it) }
        // The person may have collected the page before, or had the same subscription. One that cannot be read is there too.
        if (id in entries || folder(id).exists()) return id
        return entries.values.firstOrNull {
            (item.uniqueEpisodePage && link != null && it.singleEpisode && it.link == link &&
                it.source.trim().equals(of.title.trim(), ignoreCase = true)) ||
            item.hasOwnLink && link != null && it.link == link && isTrue(it) || item.audio.isNotEmpty() && it.audio == item.audio && isFrom(it, WebAddress.owner(of.address)) ||
                // A show that moves gives its episodes new marks and new addresses.
                item.isEpisode && item.published != null && it.feed == of.id && it.published == item.published && it.title == title
        }?.id
    }

    internal class Receipt(val id: String, val created: Boolean)

    /** Automatic checks count only articles that were created. */
    internal suspend fun take(item: FeedItem, of: Feed, at: Long): String? =
        accept(item, of, at)?.takeIf { it.created }?.id

    /** A missing or archived article stays out of the library. */
    internal suspend fun accept(item: FeedItem, of: Feed, at: Long): Receipt? = work {
        alreadyCollected(item, of)?.let { old ->
            return@work if (entries[old]?.archived == false) Receipt(old, false) else null
        }
        val id = "feed-" + FeedItem.stamp(of.id + "\n" + item.stamp)
        val link = item.link.ifEmpty { null }
        val title = item.title.firstPoints(TITLE_LIMIT)
        val text = removedPictures.unwelcome(item.text)
        val page = link?.takeIf { !item.isWhole }
        // Many shows name themselves as the author.
        val facts = ArticleFacts(item.author.takeIf { it.isNotEmpty() && it != of.title }, item.published, item.seconds.takeIf { it > 0 })
        val begin = if (page == null) "" else excerpt(text)
        val given = text.takeIf { page != null && it.length > begin.length }
        val body = listOf(facts.line, if (begin.isEmpty()) "" else "> $begin", link?.let { "原网页：$it" }.orEmpty(), if (page == null) text else PLACEHOLDER)
            .filter { it.isNotEmpty() }.joinToString("\n\n")
        create(Entry(id = id, title = title, rev = 1, created = clock(), updated = at, category = of.kind, source = of.title, summary = excerpt(text),
                     page = page?.let { Entry.Page(it) }, link = link, author = facts.author, published = item.published, feed = of.id, seconds = facts.seconds,
                     audio = item.audio.ifEmpty { null }, video = item.video.ifEmpty { null }, transcript = item.transcript.ifEmpty { null },
                     from = of.places, hasGiven = given != null), body, emptyList(), listOfNotNull(given?.let { GIVEN to it.toByteArray() }).toMap())
        Receipt(id, true)
    }

    /**
     * Gives the articles the name of their subscription, and those of an earlier subscription to the same address to the new one.
     * Only some at a time, so that others get their turn at the library. True while there may be more.
     */
    internal suspend fun follow(feeds: List<Feed>): Boolean = work {
        val names = feeds.associateBy { it.id }
        val places = feeds.flatMap { feed -> feed.places.map { it to feed } }.toMap()
        val some = entries.values.asSequence().filter { it.feed != null }.mapNotNull { entry ->
            val feed = names[entry.feed] ?: entry.from.firstNotNullOfOrNull(places::get)
            if (feed == null || feed.id == entry.feed && feed.title == entry.source) null else entry.copy(feed = feed.id, source = feed.title)
        }.take(20).toList()
        some.forEach(::save)
        some.size == 20
    }

    /** Those of this phone. What was read on the service counts as read. */
    internal suspend fun unread(sources: Set<String>, own: Map<String, State>, guests: Guests.Snapshot?): List<String> = work {
        val (lists, states) = lists(own, guests)
        present().filter { it.source in sources && states[it.id]?.read != true && !isNoNews(lists.all.getValue(it.id)) }.map { it.id }
    }

    data class BrowsingOptions(val years: List<Int>, val sources: List<ShelfFacets.Count>, val count: Int, val limited: Boolean = false)

    private fun Entry.collectedOn(): java.time.LocalDate {
        val time = created.coerceIn(-62135596800L, 253402300799L)
        return java.time.Instant.ofEpochSecond(time).atZone(java.time.ZoneId.systemDefault()).toLocalDate()
    }

    private fun Entry.inScope(year: Int?, month: Int?, opened: Boolean?, state: State?): Boolean {
        if (opened != null && opened != (state?.opened != null)) return false
        if (year == null && month == null) return true
        val date = collectedOn()
        return (year == null || date.year == year) && (month == null || date.monthValue == month)
    }

    internal suspend fun browsingOptions(own: Map<String, State>, guests: Guests.Snapshot?, scope: ShelfFilter): BrowsingOptions = work {
        val (library, states) = lists(own, guests)
        val input = JsonObject(scope.copy(year = null, month = null, opened = null, source = "").payload.mapValues { JsonPrimitive(it.value) })
        val rows = chosen(input, library, states, ShelfOrder.NEWEST)
        val years = rows.map { it.collectedOn().year }.distinct().sortedDescending()
        val matching = rows.filter { it.inScope(scope.year, scope.month, scope.opened, states[it.id]) }
        val sources = matching.asSequence().filter { it.source.isNotBlank() }
            .groupingBy { it.source }.eachCount().map { ShelfFacets.Count(it.key, it.value) }
            .sortedWith(compareByDescending<ShelfFacets.Count> { it.count }.thenBy { it.name })
        BrowsingOptions(years, sources, matching.count { scope.source.isEmpty() || it.source == scope.source })
    }

    /** Count all papers and the PDF subset in the same snapshot, independent of pagination. */
    internal suspend fun paperCounts(scope: ShelfFilter, own: Map<String, State>, guests: Guests.Snapshot?): Pair<Int, Int> = work {
        val (library, states) = lists(own, guests)
        val input = scope.copy(category = "论文", paperFormat = null).payload.mapValues { JsonPrimitive(it.value) }
        val rows = chosen(JsonObject(input), library, states, ShelfOrder.NEWEST)
        rows.size to rows.count { library.hasPdf(it) }
    }

    internal suspend fun informationSources(own: Map<String, State>, guests: Guests.Snapshot?): List<ShelfFacets.Count> = work {
        val (library, states) = lists(own, guests)
        library.present().filter { it.category == "信息" && it.source.isNotBlank() }.groupBy { it.source }
            .map { (name, rows) -> ShelfFacets.Count(name, rows.size, rows.count { states[it.id]?.read != true }) }
    }

    internal suspend fun tallies(own: Map<String, State>, guests: Guests.Snapshot?): Map<String, Tally> = work {
        val (lists, states) = lists(own, guests)
        lists.present().groupBy { it.source }.mapValues { (_, all) -> Tally(all.size, all.count { states[it.id]?.read != true && !isNoNews(it) }, all.first().updated) }
    }

    /** Whether a publisher wrote it, and not the person. */
    internal suspend fun isPublished(id: String): Boolean = work {
        val entry = entries[id]
        entry == null || entry.feed != null || entry.audio != null || entry.video != null || entry.category in listOf("播客", "会议")
    }

    internal class Waiting(val id: String, val address: String, val isFed: Boolean)

    /** The pages that are still to be read, the latest first. */
    internal suspend fun waiting(): List<Waiting> = work {
        entries.values.filter { !it.archived && it.page != null && it.page.reason == null }
            .sortedWith(compareByDescending<Entry> { it.created }.thenBy { it.id }).map { Waiting(it.id, it.page!!.address, it.feed != null) }
    }

    internal suspend fun page(id: String): Entry.Page? = work { entries[id]?.page }
    internal suspend fun entry(id: String): Entry? = work { entries[id] }

    /** What lies beside an article under this name. */
    internal suspend fun file(id: String, name: String): ByteArray? = work {
        entries[id]?.files?.firstOrNull { it.name == name }?.let { file -> try { File(File(folder(id), "files"), file.digest).contents() } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) } }
    }

    /** Puts the text of the page where it belongs. Null when the person took that place out of the article meanwhile. */
    internal suspend fun arrived(id: String, title: String, text: String, facts: ArticleFacts = ArticleFacts(), files: List<NamedFile> = emptyList(), category: String? = null): Entry? = work {
        val entry = entries[id] ?: return@work null
        val page = entry.page ?: return@work null
        val old = text(entry)
        val missing = listOf(PLACEHOLDER, UNREAD).firstOrNull(old::contains) ?: given(entry) ?: PLACEHOLDER
        val place = old.lastIndexOf(missing)
        if (place < 0) {
            save(entry.copy(page = null, hasGiven = false))
            givenFile(entry).delete()
            return@work null
        }
        // A title that the person wrote stays.
        val isPlain = entry.title.isEmpty() || entry.title == page.address || entry.title == WebAddress.host(page.address) || entry.title == WebAddress.linkTitle(page.address) || entry.title == page.guess ||
            file(page.address)?.let { entry.title in listOf(it, Paper.titleOfFile(it), it.dropLast(4)) } == true
        val name = if (isPlain && SparkText.hasVisibleText(title)) title.trim().firstPoints(TITLE_LIMIT) else entry.title
        val unwanted = if (files.isEmpty()) null else removedPictures.known()
        val dropped = files.filter { !unwanted.isNullOrEmpty() && fingerprint(it.data) in unwanted }.map { it.name }.toSet()
        val more = add(files.filterNot { it.name in dropped }, id)
        val cleaned = removedPictures.unwelcome(PictureRemoval.without(dropped, text), unwanted)
        var body = old.replaceRange(place, place + missing.length, cleaned)
        // What is known already stands there.
        val line = ArticleFacts(facts.author.takeIf { entry.author == null }, facts.published.takeIf { entry.published == null }).line
        // What the person wrote beside the link is not lost with the title.
        val said = page.guess?.takeIf { it == entry.title && it !in name && name !in it && it !in old }.orEmpty()
        val head = listOf(said, line).filter { it.isNotEmpty() }.joinToString("\n\n")
        if (head.isNotEmpty()) {
            val origin = body.indexOf("原网页：" + page.address)
            body = if (origin in 0 until place) body.substring(0, origin) + head + "\n\n" + body.substring(origin) else head + "\n\n" + body
        }
        replace(entry, name, body) {
            it.copy(page = null, hasGiven = false, files = it.files + more, category = if (category != null && it.category == "剪藏") category else it.category,
                    holdsPaper = it.holdsPaper || category == Paper.CATEGORY, author = entry.author ?: facts.author, published = entry.published ?: facts.published,
                    // Reading its page does not make an article newer.
                    updated = if (entry.feed == null) it.updated else entry.updated)
        }.also { givenFile(entry).delete() }
    }

    /** The text that the feed gave takes the place of the page. */
    internal suspend fun missed(id: String, reason: String) = work {
        val entry = entries[id]
        if (entry?.page != null) {
            val page = entry.page.copy(reason = reason)
            val old = text(entry)
            val place = old.lastIndexOf(PLACEHOLDER)
            val given = given(entry)
            if (given == null || place < 0) save(entry.copy(page = page))
            else replace(entry, entry.title, old.replaceRange(place, place + PLACEHOLDER.length, given)) { it.copy(page = page, updated = entry.updated) }
        }
    }

    /** False when the app ended three times while it read this page. */
    internal suspend fun begin(id: String): Boolean = work {
        val entry = entries[id]
        val page = entry?.page ?: return@work true
        if (page.begun < 3) save(entry.copy(page = page.copy(begun = page.begun + 1)))
        page.begun < 3
    }

    internal suspend fun ended(id: String) = work {
        entries[id]?.let { entry -> if ((entry.page?.begun ?: 0) > 0) save(entry.copy(page = entry.page!!.copy(begun = 0))) }
        Unit
    }

    internal suspend fun tryAgain(id: String) = work {
        entries[id]?.let { entry -> if (entry.page?.reason != null) save(entry.copy(page = entry.page.copy(reason = null))) }
        Unit
    }

    /** Puts pictures into an article that named them on the web. Null when it was changed meanwhile. */
    internal suspend fun illustrate(id: String, over: Int, text: String, files: List<NamedFile>): Entry? = work {
        val entry = entries[id]?.takeIf { it.rev == over && !it.archived } ?: return@work null
        val more = add(files, id)
        // Neither the summary nor the date speaks of pictures.
        replace(entry, entry.title, text) { it.copy(files = it.files + more, summary = entry.summary, updated = entry.updated) }
    }

    // Changing

    suspend fun content(id: String): Content = work { named(id, present = true).let { Content(it.title, text(it), it.rev) } }

    /** Refuses when the article is no longer the one that was opened. */
    suspend fun save(id: String, base: Int, title: String, body: String): Int = work {
        val entry = named(id, present = true)
        // The service allows longer ones. Nobody shortened it here.
        val clean = title.trim().let { if (it == entry.title) it else it.firstPoints(TITLE_LIMIT) }
        val original = text(entry)
        val sameBody = SparkText.normalizeLineEndings(original) == SparkText.normalizeLineEndings(body)
        when {
            // The same again, after the app was ended before it heard of the first time.
            entry.title == clean && sameBody -> entry.rev
            entry.rev != base -> throw Problem(Problem.Kind.CHANGED)
            sameBody -> replace(entry, clean, original) {
                it.copy(updated = entry.updated, summary = entry.summary, isEdited = true)
            }.rev
            else -> replace(entry, clean, body) { it.copy(isEdited = true) }.rev
        }
    }

    internal class RemovedPicture(val id: String, val before: String, val after: String, val file: IndexedValue<Entry.Attached>?, val recorded: List<String>)

    private val heldBack = mutableMapOf<String, Long>()

    internal suspend fun isHeldBack(id: String) = lock.withLock { heldBack[id]?.let { it > System.nanoTime() } == true }

    internal suspend fun letGo(id: String) = lock.withLock { heldBack.remove(id) }

    internal suspend fun removePicture(id: String, source: String): RemovedPicture? = work {
        val entry = entries[id]?.takeUnless { it.archived } ?: return@work null
        val before = text(entry)
        val after = PictureRemoval.removing(source, before) ?: return@work null
        val name = ArticleBlock.attachment(source)
        val picture = entry.files.withIndex().firstOrNull { it.value.name == name }
        // A plain link can still open the attachment. Leave the bytes in place for undo.
        val gone = picture?.takeUnless { (_, file) ->
            // A literal percent sign elsewhere in the article is not part of an encoded name.
            val decoded = after.replace(Regex("(?:%[0-9A-Fa-f]{2})+")) { ArticleBlock.percentDecoded(it.value) }
            after.contains(file.name, ignoreCase = true) || decoded.contains(file.name, ignoreCase = true)
        }
        replace(entry, entry.title, after) {
            it.copy(updated = entry.updated, summary = entry.summary, isEdited = true,
                    files = if (gone == null) entry.files else entry.files - gone.value)
        }
        heldBack[id] = System.nanoTime() + TimeUnit.SECONDS.toNanos(35)
        val address = PictureRemoval.plain(source).takeIf { it.startsWith("http") }
        RemovedPicture(id, before, after, gone, removedPictures.add(picture?.value?.digest, address))
    }

    internal suspend fun restorePicture(removed: RemovedPicture): Boolean = work {
        heldBack.remove(removed.id)
        val entry = entries[removed.id]?.takeUnless { it.archived } ?: return@work false
        if (text(entry) != removed.after) return@work false
        val files = entry.files.toMutableList()
        removed.file?.let { (index, file) ->
            if (files.none { it.name == file.name }) files.add(index.coerceAtMost(files.size), file)
        }
        replace(entry, entry.title, removed.before) {
            it.copy(updated = entry.updated, summary = entry.summary, isEdited = true, files = files)
        }
        removedPictures.remove(removed.recorded)
        true
    }

    suspend fun setArchived(id: String, archived: Boolean) = work {
        val entry = named(id)
        if (entry.archived != archived) save(entry.copy(archived = archived))
        Unit
    }

    /** What lies in the trash, the latest first. */
    suspend fun trash(): List<Trashed> = work {
        entries.values.filter { it.archived }.sortedByDescending { it.updated }.map { Trashed(it.id, it.title, it.rev, it.updated) }
    }

    /** Only for what already lies in the trash. False when it does not. */
    suspend fun delete(id: String): Boolean = work {
        val entry = entries[id] ?: return@work true
        if (!entry.archived) return@work false
        // A full disk must not keep the person from making room.
        try {
            grave(id).parentFile.makeFolder()
            grave(id).replace(entry.title.toByteArray())
        } catch (_: IOException) {}
        // First out of sight in one step, because taking away many files can stop in the middle.
        val gone = File(documents, ".new-" + UUID.randomUUID())
        writing { Files.move(folder(id).toPath(), gone.toPath(), StandardCopyOption.ATOMIC_MOVE) }
        gone.deleteRecursively()
        // An edit that was never saved is part of it.
        draft(id).delete()
        desk(Desk.Questions(id)).deleteRecursively()
        entries.remove(id)
        changedLists()
        changed?.invoke()
        true
    }

    class Size(val count: Int, val bytes: Long, /** Articles that are here and cannot be read. */ val damaged: Int)

    suspend fun size(): Size = work { Size(entries.values.count { !it.archived }, documents.walkBottomUp().filter { it.isFile }.sumOf { it.length() }, damaged) }

    // Making room

    /** What nothing in the library uses any more. Looking changes nothing. */
    suspend fun unused(): Unused = work {
        val pictures = mutableListOf<Unused.Picture>()
        for (entry in entries.values) if (!entry.archived && entry.page == null && !draft(entry.id).exists()) {
            val spare = spare(entry) ?: continue
            pictures += spare.map { Unused.Picture(entry.id, entry.title, it.name, it.digest, it.size.toLong(), isRecent = clock() - entry.updated < 86_400) }
        }
        val remains = entries.values.flatMap(::remains)
        Unused(pictures.sortedByDescending { it.bytes }, remains.size, remains.sumOf { it.length() })
    }

    /** The pictures that the text does not name in any form. Null when the text cannot be read. Other files, such as the PDF of a paper, belong to the article without being named. */
    private fun spare(entry: Entry): List<Entry.Attached>? {
        val pictures = entry.files.filter { Unused.isPicture(it.name) }
        if (pictures.isEmpty()) return emptyList()
        val body = try { text(entry) + "\n" + given(entry).orEmpty() } catch (_: Problem) { return null }
        // The name alone is enough, also inside of a code block or of words that Spark does not understand.
        val words = SparkText.nfc(body + "\n" + ArticleBlock.percentDecoded(body) + "\n" + body.replace("\\", "").replace("&amp;", "&")).lowercase()
        return pictures.filter { SparkText.nfc(it.name.substringAfterLast('/')).lowercase() !in words }
    }

    /** Left when Spark was ended in the middle of a change. No text and no list names them. */
    private fun remains(entry: Entry): List<File> {
        val names = entry.files.map { it.digest }.toSet()
        return folder(entry.id).listFiles().orEmpty().filter { it.isFile && (BODY.matches(it.name) && it.name != file(entry).name || it.name.startsWith(".") && it.name.endsWith(".new")) } +
            File(folder(entry.id), "files").listFiles().orEmpty().filter { it.isFile && it.name !in names }
    }

    /** Takes away the pictures that the person chose, as long as they are still unused, and the remains. Returns how many bytes came free and how many pictures had to stay. */
    suspend fun clean(chosen: List<Unused.Picture>, remains: Boolean): Pair<Long, Int> = work {
        var freed = 0L
        var kept = 0
        for ((id, pictures) in chosen.groupBy { it.article }) {
            val entry = entries[id]?.takeIf { !it.archived && it.page == null && !draft(id).exists() }
            val gone = entry?.let(::spare).orEmpty().filter { file -> pictures.any { it.name == file.name && it.digest == file.digest } }
            kept += pictures.size - gone.size
            if (entry == null || gone.isEmpty()) continue
            // With a new version, so that a service hears of it.
            val new = replace(entry, entry.title, text(entry)) { it.copy(files = entry.files - gone.toSet(), updated = entry.updated, summary = entry.summary) }
            for (digest in gone.map { it.digest }.toSet()) if (new.files.none { it.digest == digest }) {
                val file = File(File(folder(id), "files"), digest)
                val size = file.length()
                if (file.delete()) freed += size
            }
        }
        if (remains) for (file in entries.values.flatMap(::remains)) { val size = file.length(); if (file.delete()) freed += size }
        freed to kept
    }

    // The other side of a synchronization

    /** One article as the service has it. */
    internal class Brought(val title: String, val body: String, val category: String, val source: String, val updated: Long?, val files: List<NamedFile>, val origin: String,
                           val track: String? = null, val number: Int? = null) {
        val link = LocalLibrary.link(body)
    }

    internal class Whole(val title: String, val body: String, val files: List<NamedFile>, val digest: String, val fileDigest: String)

    /** An article on its way to the Mac. Its files stay on disk until they are sent. */
    internal class Leaving(val title: String, val body: String, val files: List<Piece>, val digest: String, val fileDigest: String)

    internal class Piece(val name: String, val digest: String, val file: File)

    internal suspend fun leaving(id: String): Leaving? = work {
        val entry = entries[id] ?: return@work null
        val body = text(entry)
        val files = entry.files.map { Piece(it.name, it.digest, File(File(folder(id), "files"), it.digest)) }
        if (files.any { !it.file.isFile }) throw Problem(Problem.Kind.MISSING)
        Leaving(entry.title, body, files, digest(entry.title, body), fileDigest(entry.files.map { it.name to it.digest }))
    }

    internal suspend fun all(): List<Entry> = work { entries.values.sortedWith(compareBy({ it.created }, { it.id })) }

    internal suspend fun linked(link: String, known: Set<String>, origin: String): String? = work {
        entries.values.filter { it.link == link && !it.archived && it.id !in known && (it.origin == null || it.origin == origin) }.minOfOrNull { it.id }
    }

    /** The title of an article that the person deleted for good. */
    internal suspend fun deleted(id: String): String? = work {
        if (id in entries) null else try { grave(id).contents()?.let { String(it) } } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) }
    }

    /** It lies here, but this Spark cannot read it. */
    internal suspend fun isBroken(id: String): Boolean = work { id !in entries && isName(id) && folder(id).exists() }

    internal suspend fun whole(id: String): Whole? = work { entries[id]?.let(::whole) }

    // The other side of a synchronization with the person's own Mac

    /** The digests of the title with the text and of the files. Null when the article is not here. */
    internal suspend fun digests(id: String): MacShare.Known? = work {
        val entry = entries[id] ?: return@work null
        val body = try { text(entry) } catch (problem: Problem) { if (problem.kind == Problem.Kind.MISSING) return@work null else throw problem }
        MacShare.Known(digest(entry.title, body), fileDigest(entry.files.map { it.name to it.digest }), true)
    }

    /** The Mac has it now, so it goes to no service. False when it belongs to one already. */
    /**
     * The articles that a service has, or is being sent, by the records on this phone. They count also while the service cannot
     * be reached or is disconnected. Null when a record cannot be read.
     */
    internal class AtServices(val held: Set<String>, val sending: Set<String>)

    internal suspend fun heldByServices(): AtServices? = work {
        val held = HashSet<String>()
        val sending = HashSet<String>()
        val records = File(root, "Sync").listFiles().orEmpty().filter { it.isFile && (it.name.endsWith(".json") || it.name.endsWith(".sending")) }
        for (record in records) {
            val all = try { record.contents()?.let { decodeOrNull<JsonObject>(String(it)) } } catch (_: IOException) { null } ?: return@work null
            if (record.name.endsWith(".sending")) sending += all.keys else held += (all["pairs"] as? JsonObject)?.keys.orEmpty()
        }
        AtServices(held, sending)
    }

    internal suspend fun claim(id: String): Boolean = work {
        val entry = entries[id]?.takeIf { it.origin == null || it.origin == MAC } ?: return@work false
        save(entry.copy(origin = MAC))
        true
    }

    /**
     * The one article of a subscription here that an article of the Mac is the same as. Null when that is not certain.
     * Some feeds give all their articles one link, so the title and the date have to be the same as well, or the text where there is no date.
     */
    internal suspend fun twin(new: MacShare.Article): Entry? = work {
        if (new.link.isNullOrEmpty()) return@work null
        val one = entries.values.filter { it.id != new.id && it.link == new.link && !it.archived }.singleOrNull()
        one?.takeIf {
            it.feed != null && it.origin == null && it.title.isNotEmpty() && it.title == new.title &&
                if (it.published != null && new.published != null) it.published == new.published || isSameDay(it.published, new.published)
                // An issue without a date can have the title and the link of the one before.
                else new.body.isNotEmpty() && it.page == null && try { text(it) == new.body } catch (_: Problem) { false }
        }
    }

    /** The Mac knows some dates without a time and sends the beginning of the day, where the subscription has the minute. */
    private fun isSameDay(one: Long, other: Long) = listOf(ZoneId.systemDefault(), ZoneOffset.UTC).any { zone ->
        val times = listOf(one, other).map { Instant.ofEpochSecond(it).atZone(zone) }
        times[0].toLocalDate() == times[1].toLocalDate() && times.any { it == it.toLocalDate().atStartOfDay(zone) }
    }

    /** What kind of text it is, and its place in a meeting, can change on the Mac while the text stays. */
    internal suspend fun redescribe(new: MacShare.Article) = work {
        val old = entries[new.id]?.takeIf { it.origin == MAC } ?: return@work
        val entry = old.copy(category = new.category, source = new.source, track = new.track, number = new.number, role = new.role)
        if (entry != old) save(entry)
    }

    /**
     * Takes in an article of the person's own Mac. Its new files lie at [arrived], by their digests, and are moved from there.
     * Null when the article here is no longer the one it was compared with.
     */
    internal suspend fun receive(new: MacShare.Article, arrived: Map<String, File>, over: Int?): Int? = work {
        val old = entries[new.id]
        if (old?.rev != over || old?.archived == true) return@work null
        val files = new.files.map { Entry.Attached(it.name, it.digest, it.size.toInt()) }
        // Writing a new text makes a summary of its own, and the Mac cuts it off after some words.
        val kept = old?.summary.orEmpty()
        val summary = if (new.summary.isNotEmpty() && kept.startsWith(new.summary)) kept else new.summary
        fun describe(entry: Entry) = entry.copy(files = files, category = new.category, source = new.source, summary = summary, updated = new.updated, link = new.link, author = new.author,
                                                published = new.published, seconds = new.seconds, track = new.track, number = new.number, role = new.role, writer = entry.writer ?: new.writer, origin = MAC, page = null)
        fun fill(place: File) = writing {
            for (digest in files.map { it.digest }.toSet()) {
                val target = File(place, digest)
                if (target.exists()) continue
                val source = arrived[digest] ?: throw Problem(Problem.Kind.MISSING)
                Files.move(source.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE)
            }
        }
        if (old == null) {
            val entry = describe(Entry(id = new.id, title = new.title, rev = 1, created = new.created, updated = new.updated))
            val making = File(documents, ".new-" + UUID.randomUUID())
            try {
                writing {
                    File(making, "files").makeFolder()
                    fill(File(making, "files"))
                    File(making, "body-1.md").replace(new.body.toByteArray())
                    File(making, "entry.json").replace(json.encodeToString(entry).toByteArray())
                    if (folder(entry.id).exists()) throw IOException("there already")
                    Files.move(making.toPath(), folder(entry.id).toPath(), StandardCopyOption.ATOMIC_MOVE)
                }
            } finally {
                making.deleteRecursively()
            }
            grave(entry.id).delete()
            entries[entry.id] = entry
            changedLists()
            changed?.invoke()
            return@work 1
        }
        val place = File(folder(new.id), "files")
        writing { place.makeFolder() }
        fill(place)
        val entry = replace(old, new.title, new.body, ::describe)
        val left = files.map { it.digest }.toSet()
        old.files.filter { it.digest !in left }.forEach { File(place, it.digest).delete() }
        entry.rev
    }

    private fun whole(entry: Entry): Whole {
        val body = text(entry)
        val files = entry.files.map { file ->
            NamedFile(file.name, try { File(File(folder(entry.id), "files"), file.digest).contents() } catch (_: IOException) { throw Problem(Problem.Kind.CLOSED) } ?: throw Problem(Problem.Kind.MISSING))
        }
        return Whole(entry.title, body, files, digest(entry.title, body), fileDigest(entry.files.map { it.name to it.digest }))
    }

    /**
     * Takes in the text of the service. Null when the article here is no longer the one it was compared with.
     * With [copy], the present text stays beside it under that title.
     */
    internal suspend fun bring(new: Brought, id: String, over: Int?, copy: String? = null, wasArchived: Boolean? = null): Int? = work {
        val old = entries[id]
        // It may also have gone into the trash meanwhile.
        if (old?.rev != over || wasArchived != null && old?.archived != wasArchived) return@work null
        if (copy != null && old != null) keepCopy(old, copy)
        val category = new.category.takeIf { it in CATEGORIES }.orEmpty()
        val time = new.updated ?: clock()
        if (old == null) return@work create(Entry(id = id, title = new.title, rev = 1, created = clock(), updated = time, category = category, source = new.source, summary = excerpt(new.body),
                                                  files = new.files.map(::attached), link = new.link, origin = new.origin, track = new.track, number = new.number), new.body, new.files.map { it.data }).rev
        val files = add(new.files, id)
        val entry = replace(old, new.title, new.body) {
            // From now on it is a text of that account.
            it.copy(files = files, archived = false, page = null, hasGiven = false, updated = time, category = if (new.category.isEmpty()) it.category else category, source = new.source.ifEmpty { it.source },
                    link = it.link ?: new.link, origin = new.origin, track = new.track ?: it.track, number = if (new.track != null) new.number else it.number)
        }
        val left = files.map { it.digest }.toSet()
        old.files.filter { it.digest !in left }.forEach { File(File(folder(id), "files"), it.digest).delete() }
        entry.rev
    }

    /** Keeps the text of this phone beside the one that takes its place. The name comes from the text, so the same one is kept once. */
    private fun keepCopy(old: Entry, title: String) {
        val whole = whole(old)
        val name = "copy-" + fingerprint(listOf(old.id, whole.digest, whole.fileDigest).joinToString("\n").toByteArray()).take(40)
        entries[name]?.let { if (!it.archived && it.files == old.files && text(it) == whole.body) return }
        // Without the link, or it would count as the same page.
        create(Entry(id = if (folder(name).exists()) UUID.randomUUID().toString() else name, title = title, rev = 1, created = clock(), updated = clock(), category = old.category, source = old.source,
                     summary = old.summary, files = old.files, isEdited = true, origin = old.origin), whole.body, whole.files.map { it.data })
    }

    /** Follows the service into the trash. What was written here since [digest] stays outside, under the title of [copy]. */
    internal suspend fun bury(id: String, digest: String, copy: String) = work {
        val entry = entries[id]?.takeIf { !it.archived } ?: return@work
        if (digest(entry.title, text(entry)) != digest) keepCopy(entry, copy)
        save(entry.copy(archived = true))
        Unit
    }

    // Summaries

    /** What there is to work with. */
    internal class Material(
        val title: String, val source: String, val category: String, val video: String?, val audio: String?, val transcript: String?, val seconds: Int,
        /** The text without the facts above it and without an earlier summary. */
        val text: String,
        val writer: String?, val hasWords: Boolean, val isSubscribed: Boolean, val isWaiting: Boolean, val isPaper: Boolean,
    ) {
        val isEpisode get() = video != null || audio != null || category in listOf("播客", "会议")

        /** Notes on an episode are not what was said. People say at least this much in a second. */
        val isSpoken: Boolean get() {
            val isChinese = isEpisode && SpeechScript.chineseShare(text.take(5000)) > 0.3
            return isEpisode && text.length >= if (isChinese) maxOf(2000, seconds * 2) else maxOf(6000, seconds * 6)
        }

        /** Reports and briefs are summaries already. */
        val isWorkable get() = isEpisode || !isWaiting && category !in SUMMARIES && text.length >= 400
    }

    /** False for what is deleted or lies in the trash. */
    internal suspend fun isKept(id: String): Boolean = work { entries[id]?.archived == false }

    internal suspend fun material(id: String): Material? = work {
        val entry = entries[id]?.takeIf { !it.archived } ?: return@work null
        val video = video(entry)
        Material(entry.title, entry.source, entry.category, video, entry.audio, entry.transcript, entry.seconds ?: 0, FollowUp.before(parts(entry).rest).replace(PLACEHOLDER, "").replace(UNREAD, "").trim(),
                 entry.writer, entry.hasWords, entry.feed != null, video == null && entry.page != null && entry.page.reason == null, entry.isPaper)
    }

    private fun video(entry: Entry) = entry.video ?: entry.link?.let(WebAddress::video)

    private fun parts(entry: Entry) = parts(text(entry), folder(entry.id))

    /** Puts a summary between the facts and the text. A translation stands below its paragraph, as in the edited text of an episode. */
    internal suspend fun finish(id: String, made: String, tldr: String, writer: String, translations: Map<String, String> = emptyMap()): Entry? = work {
        val entry = entries[id]?.takeIf { !it.archived } ?: return@work null
        val old = parts(entry)
        val new = made.trim()
        var rest = old.rest
        if (translations.isNotEmpty()) {
            val paragraphs = SpeechScript.paragraphs(rest)
            rest = paragraphs.flatMapIndexed { place, paragraph ->
                val block = translations[paragraph]?.let { SpeechScript.translationBlock(paragraph, it) }.orEmpty()
                if (block.isEmpty() || paragraphs.getOrNull(place + 1) == block) listOf(paragraph) else listOf(paragraph, block)
            }.joinToString("\n\n")
        }
        if (rest == PLACEHOLDER && entry.page == null) rest = ""
        val heading = HEADINGS[if (video(entry) != null || entry.audio != null) 0 else 1]
        val body = listOf(old.head, new, if (rest.isEmpty()) "" else heading + "\n\n" + rest).filter { it.isNotEmpty() }.joinToString("\n\n")
        val (last, next) = MADE.map { File(folder(id), it) }
        writing { next.replace(new.toByteArray()) }
        replace(entry, entry.title, body) {
            // A summary does not make an article newer.
            it.copy(writer = writer, summary = tldr.firstPoints(160).ifEmpty { it.summary }, updated = entry.updated)
        }.also { try { Files.move(next.toPath(), last.toPath(), StandardCopyOption.ATOMIC_MOVE) } catch (_: IOException) {} }
    }

    /** Keeps what was said in an episode, so that nothing has to be asked or heard again. */
    internal suspend fun keep(words: Transcript, id: String): Entry? = work {
        val entry = entries[id] ?: return@work null
        writing { File(folder(id), WORDS).replace(json.encodeToString(words).toByteArray()) }
        note(words, entry)
    }

    private fun note(words: Transcript, entry: Entry): Entry {
        val isNamed = entry.title.isEmpty() || entry.title == entry.link || entry.title == entry.link?.let(WebAddress::host)
        return save(entry.copy(
            title = if (isNamed && SparkText.hasVisibleText(words.title)) words.title.firstPoints(TITLE_LIMIT) else entry.title,
            // A video that the person collected is an episode from now on.
            source = if (entry.feed == null && words.show.isNotEmpty()) words.show.firstPoints(200) else entry.source,
            category = if (entry.feed == null && entry.category == "剪藏" && video(entry) != null) "播客" else entry.category,
            seconds = entry.seconds ?: words.seconds.takeIf { it > 0 }, hasWords = true))
    }

    internal suspend fun words(id: String): Transcript? = work {
        val entry = entries[id] ?: return@work null
        val words = writing { File(folder(id), WORDS).contents() }?.let { decodeOrNull<Transcript>(String(it)) } ?: return@work null
        // Spark was ended after it stored them and before the article knew.
        if (!entry.hasWords) note(words, entry)
        words
    }

    /** Puts translations below the paragraphs that they belong to, named by marker and words. What changed in the article meanwhile,
     *  such as a picture that arrived, stays. Null when the article is gone, otherwise how many were placed and how many are still missing. */
    internal suspend fun translate(id: String, translations: Map<String, String>): Pair<Int, Int>? = work {
        val entry = entries[id]?.takeIf { !it.archived } ?: return@work null
        val body = text(entry)
        val old = FollowUp.before(parts(entry).rest)
        val start = if (old.isEmpty()) -1 else body.lastIndexOf(old)
        if (start < 0) return@work 0 to 0
        val pieces = ArticleTranslation.pieces(old)
        val placed = pieces.withIndex().filter { it.value.wants }.mapNotNull { (place, piece) -> translations[piece.marker + piece.source]?.let { place to it } }.toMap()
        if (placed.isNotEmpty()) {
            // A translation makes no article newer.
            replace(entry, entry.title, body.replaceRange(start, start + old.length, ArticleTranslation.joined(pieces, placed))) { it.copy(updated = entry.updated, summary = entry.summary, isEdited = true) }
        }
        placed.size to pieces.count { it.wants } - placed.size
    }

    /** The text below the summary, and the state of the article that it belongs to. */
    internal class Rest(val rev: Int, val text: String)

    /** Null for an article that is gone or has no text yet. */
    internal suspend fun rest(id: String): Rest? = work {
        entries[id]?.takeIf { !it.archived && it.page == null }?.let { entry -> Rest(entry.rev, text(entry).let { it.substring(below(entry, it)) }) }
    }

    /** Where the summary ends that a model wrote, or without one the line with the address. What stands above that place is never changed, or it would no longer be known for what it is. */
    private fun below(entry: Entry, body: String): Int = parts(body, folder(entry.id)).let { parts -> parts.made.ifEmpty { parts.head } }.let { if (it.isEmpty()) 0 else body.indexOf(it) + it.length }

    /** Changes an article for the person, who saw its state [base]. [text] takes the place of what [rest] gave. Null when it is another one by now. */
    internal suspend fun amend(id: String, base: Int, text: String?, change: (Entry) -> Entry): Int? = work {
        val entry = entries[id]?.takeIf { !it.archived && it.rev == base } ?: return@work null
        val body = text(entry)
        val new = change(entry)
        replace(entry, new.title, if (text == null) body else body.substring(0, below(entry, body)) + text) {
            // Tidying makes nothing newer.
            it.copy(source = new.source, author = new.author, published = new.published, updated = entry.updated, summary = if (entry.writer != null || text == null) entry.summary else it.summary, isEdited = true)
        }.rev
    }

    // Questions and reports

    /** Where the answers of a model lie until they are used. */
    internal sealed interface Desk {
        data class Article(val id: String) : Desk
        data class Report(val id: String) : Desk
        /** About one article, about those with a tag, or about the whole library. */
        data class Questions(val article: String?, val tag: String? = null) : Desk
        data object Organizer : Desk
    }

    private fun desk(desk: Desk) = when (desk) {
        is Desk.Article -> File(folder(desk.id), "Answers")
        is Desk.Report -> File(File(root, "Reports"), desk.id)
        // No article has a name with a dot.
        Desk.Organizer -> File(File(root, "Organizer"), "Answers")
        is Desk.Questions -> File(File(root, "Questions"), desk.article ?: desk.tag?.let { fingerprint(it.toByteArray()) + ".tag" } ?: "all.library")
    }

    /** Answers of a model, by the question. Work that was interrupted goes on without paying twice. */
    internal suspend fun answer(question: String, desk: Desk): String? = work {
        try { File(desk(desk), question).contents()?.let { String(it) } } catch (_: IOException) { null }
    }

    /** The work stops when there is no room, because every step costs money. */
    internal suspend fun keepAnswer(answer: String, question: String, desk: Desk) = work {
        if (desk is Desk.Article && desk.id !in entries) throw Episodes.Gone()
        try {
            desk(desk).makeFolder()
            File(desk(desk), question).replace(answer.toByteArray())
        } catch (_: IOException) { throw ModelClient.Interrupted("没有存下进度，请检查剩余空间", isStorage = true) }
    }

    internal suspend fun forgetAnswer(question: String, desk: Desk) = work { File(desk(desk), question).delete(); Unit }
    internal suspend fun forgetAnswers(desk: Desk) = work { desk(desk).deleteRecursively(); Unit }

    // Topics

    private val topics = File(root, "topics.json")

    internal suspend fun topicChoices(): TopicChoices = work { try { choices() } catch (_: IOException) { TopicChoices() } }
    private fun choices() = topics.contents()?.let { decodeOrNull<TopicChoices>(String(it)) } ?: TopicChoices()
    /** False when there is no room, or when the earlier choices cannot be read now, which this would lose. */
    internal suspend fun decide(change: (TopicChoices) -> TopicChoices): Boolean = work {
        try { topics.replace(json.encodeToString(change(choices())).toByteArray()); true } catch (_: IOException) { false }
    }

    /** Reports that nobody waits for any more. */
    internal suspend fun forgetReports(wanted: Set<String>) = work { File(root, "Reports").listFiles().orEmpty().filter { it.name !in wanted }.forEach { it.deleteRecursively() } }

    /** What 「推荐」 chooses from. */
    internal suspend fun picks(own: Map<String, State>, without: Set<ShelfItem.Key>, guests: Guests.Snapshot? = null): List<Pick> = work {
        val (lists, states) = lists(own, guests)
        val all = lists.present().filter { it.category !in SUMMARIES }
        val chosen = Picks(all.map {
            val away = lists.rows[it.id]
            // Without the service nobody could open it.
            val isReady = it.page == null && it.category != "随手记" && !isNoNews(it) && Guests.key(it.id) !in without && (away == null || away.key !in without && guests?.isReachable == true)
            Picks.Article(it.id, it.category, it.source, it.updated, isReady, states[it.id] ?: State(), away?.away == ShelfItem.Away.SHARED && guests != null && guests.now - it.updated < 7 * 86_400)
        }).choose()
        chosen.mapNotNull { (id, reason) -> all.firstOrNull { it.id == id }?.let { Pick(lists.row(it, states[id]), reason) } }
    }

    /**
     * What came lately, as 「新到」 of 「今天」 lists it, the newest first. What one meeting or programme brought since [since]
     * stands as one line. Summaries and other pages about them are no news. [group] names what a folded source belongs to.
     */
    internal suspend fun arrivals(since: Long, limit: Int, own: Map<String, State>, guests: Guests.Snapshot?, group: (ShelfItem) -> String? = { null }): List<Arrival> = work {
        val (lists, states) = lists(own, guests)
        val present = lists.present().filter { it.category != "简报" && !isNoNews(it) && !isLegacyRoundup(it) }
        fun batch(entry: Entry) = if (entry.category in GATHERED && entry.source.isNotEmpty() && entry.updated >= since) entry.category + "\n" + entry.source else null
        val counts = present.mapNotNull(::batch).groupingBy { it }.eachCount()
        val result = mutableListOf<Arrival>()
        val listed = mutableSetOf<String>()
        val folded = mutableSetOf<String>()
        for (entry in present) {
            if (result.size >= limit) break
            val name = batch(entry)
            if (name != null) {
                if (listed.add(name)) result += Arrival.Batch(entry.category, entry.source, counts.getValue(name), entry.updated)
            } else {
                val item = lists.row(entry, states[entry.id])
                if (group(item)?.let { !folded.add(it) } == true) continue
                result += Arrival.Article(item)
            }
        }
        result
    }

    /** A page about a meeting or a programme, which is no issue of it: its summary, and of a meeting also its list and theme pages. */
    private fun isAbout(entry: Entry, away: Boolean): Boolean {
        if (entry.category !in GATHERED) return false
        // A programme theme is not its overview, even if the title matches the old rule.
        MeetingRole.of(entry.role)?.let {
            if (it == MeetingRole.OVERVIEW || entry.category == "会议") return true
            if (it == MeetingRole.THEME) return false
        }
        if (entry.source.isEmpty()) return false
        val named = entry.title == entry.source
        val summarizes = entry.category == "播客" && programmeSummaryName(entry.title, entry.source)
        fun says(words: String): Boolean {
            // What lies only on a service cannot be read here, so its name decides.
            if (away) return if (entry.category == "播客") summarizes else named
            if (entry.page != null) return false
            return try { text(entry).lineSequence().any { it.startsWith("#") && it.trimStart('#').trim() == words } } catch (_: Problem) { false }
        }
        if (entry.category == "会议") return entry.title.startsWith("大会总结") || named && says("大会总结")
        return summarizes && says("节目总结")
    }

    private fun isNoNews(entry: Entry): Boolean =
        entry.category == "播客" && entry.role == MeetingRole.THEME.word || isAbout(entry, Guests.key(entry.id).isAway)

    /** What Spark 1.0 wrote about one theme of several episodes. It stays with its programme and is no episode of it. */
    private fun isLegacyRoundup(entry: Entry): Boolean {
        // An episode has something to be heard or seen, so its text need not be read.
        if (entry.category != "播客" || entry.page != null || entry.feed != null || entry.audio != null || video(entry) != null || Guests.key(entry.id).isAway) return false
        return try {
            text(entry).let { body -> "summit2md" in body && body.lineSequence().any { Gatherings.heading(it.trim()) == "主题综述" } }
        } catch (_: Problem) { false }
    }

    /** Validate before replacing the last good local file. No article or service data is edited. */
    suspend fun importIntroductions(open: () -> java.io.InputStream) {
        val bytes = withContext(context) { open().use(Introductions::bytes).also { Introductions.parse(it) } }
        work { File(root, Introductions.FILE).replace(bytes) }
    }

    /** The meetings or the programmes of one category, with those of a service. */
    internal suspend fun gathered(category: String, own: Map<String, State>, guests: Guests.Snapshot?): List<Gathering> = work {
        val (lists, states) = lists(own, guests)
        val pieces = lists.present().filter { it.category == category }.map { entry ->
            val away = Guests.key(entry.id).isAway
            val isSummary = isAbout(entry, away)
            val about = if (category == "会议" && !away && entry.page == null && (isSummary || entry.title.startsWith("大会总结"))) try { Gatherings.focus(text(entry)) } catch (_: Problem) { "" } else ""
            // What was synced before the track and the number were kept has them only in the row of the service.
            val twins = guests?.meld?.twins?.get(entry.id)?.rows.orEmpty()
            Gatherings.Piece(lists.row(entry, states[entry.id]), entry.link ?: entry.video, entry.seconds ?: 0, entry.published, entry.updated,
                             entry.track ?: twins.firstNotNullOfOrNull { it.track?.ifEmpty { null } }, entry.number ?: twins.firstNotNullOfOrNull { it.number },
                             isSummary, !isSummary && entry.role == null && isLegacyRoundup(entry), about, MeetingRole.of(entry.role))
        }
        Gatherings.make(pieces, category, Introductions.read(root))
    }

    /** The latest 随手记, with the first words of it. */
    internal suspend fun lastNote(): Pair<ShelfItem, String>? = work {
        val entry = present().firstOrNull { it.category == "随手记" && it.page == null } ?: return@work null
        val words = try { // As it reads, not as it is written. A line that is only a picture says nothing.
            text(entry).lineSequence().map { it.trim() }.filterNot { it.startsWith("![") }.map { ArticleText.plain(it.trimStart('#', '>').removePrefix("- ").removePrefix("* ").trim()).trim() }.firstOrNull { it.isNotEmpty() } } catch (_: Problem) { null }
        row(entry, null) to (words ?: entry.title)
    }

    /** The row of an article as the lists show it, whichever of its names is asked for. Null when it is gone. */
    internal suspend fun listed(key: ShelfItem.Key, own: Map<String, State>, guests: Guests.Snapshot?): ShelfItem? = work {
        val (lists, states) = lists(own, guests)
        val name = if (key.isAway) lists.names[Guests.name(key)] else key.id
        name?.let { lists.all[it] }?.let { lists.row(it, states[it.id]) }
    }

    // The articles of a connected service among those of this phone

    /** Which rows of the service are articles that this phone has too. [links] are those that were synced. */
    internal suspend fun meld(rows: Collection<ShelfItem>, links: Map<String, LibrarySync.Link>, member: String): Guests.Meld = work {
        // The same page, and for an episode also the same title, because a show may have one page for all of them.
        // What the person wrote only mentions pages.
        fun address(link: String?, category: String?, title: String): String? = link?.takeIf { it.isNotEmpty() && category !in SUMMARIES && category != "随手记" }?.let { own ->
            val identity = WebAddress.identity(own)
            // Some feeds name only their site, whatever the article.
            // Asked of the bare address, as many add marks of advertising or a place to the one of their site.
            if (WebAddress.video(own) == null && (category in listOf("播客", "会议") || WebAddress.isSite(identity))) identity + "\n" + title else identity
        }
        // An address that several articles have says nothing about any of them.
        val (trash, places) = entries.values.mapNotNull { entry -> address(entry.link, entry.category, entry.title)?.let { it to entry } }
            // An episode that was downloaded and thrown away here is still there.
            .filterNot { it.second.archived && it.second.origin == LibrarySync.EPISODE }
            .partition { it.second.archived }.toList().map { all -> all.groupBy({ it.first }, { it.second }) }
        val known = links.entries.associate { it.value.remote to it.key }
        val addresses = rows.associate { it.key to address(it.link, it.category, it.title) }
        val doubled = rows.filter { addresses[it.key] != null }.groupBy { it.owner to addresses[it.key] }.filterValues { it.size > 1 }.keys

        /** When an article went to the trash. Its entry was written then, and hardly ever since. */
        fun buried(id: String) = File(folder(id), "entry.json").lastModified() / 1000
        /** Whether the service has other words since the article went to the trash here. To share it there is no such change. */
        fun hasChanged(row: ShelfItem, id: String): Boolean {
            val link = links[id] ?: return row.updated > buried(id)
            // An older service does not say which revision brought the text. Only its time tells then.
            return row.rev > link.rev && (row.title != entries[id]?.title || row.textRev?.let { it > link.rev } ?: (row.updated > buried(id)))
        }
        fun isPart(row: ShelfItem, entry: Entry) = WebAddress.areParts(row.link, row.title, entry.link, entry.title)

        val twins = mutableMapOf<String, MutableList<ShelfItem>>()
        val guests = linkedMapOf<String, Pair<ShelfItem, MutableList<ShelfItem>>>()
        val leading = mutableMapOf<String, String>()
        for (row in rows.sortedWith(compareBy<ShelfItem> { it.owner != member }.thenByDescending { it.updated }.thenBy { it.id })) {
            val id = when {
                // This phone took it from there. Not every episode has an address that would tell.
                row.kind != ResourceKind.DOC -> LibrarySync.ofEpisode(row.id).takeIf { name -> entries[name]?.let { it.origin == LibrarySync.EPISODE && !it.archived } == true }
                row.owner == member -> known[row.id] ?: row.id.takeIf { it in entries }
                // Another account of this person may have brought it there.
                else -> row.id.takeIf { entries[it]?.archived == false }
            }
            if (id != null) {
                val entry = entries[id]
                if (entry != null && !entry.archived) twins.getOrPut(id) { mutableListOf() } += row
                // The person took it away here. It comes back when it changes there.
                else if (hasChanged(row, id)) guests[Guests.name(row.key)] = row to mutableListOf()
                continue
            }
            val address = addresses[row.key]?.takeIf { (row.owner to it) !in doubled }
            val same = address?.let(places::get)
            val twin = same?.singleOrNull()?.takeIf { !isPart(row, it) }?.id
            if (twin == null && same == null && row.owner == member) {
                val gone = address?.let(trash::get)?.filter { !isPart(row, it) }.orEmpty()
                if (gone.isNotEmpty() && row.updated <= gone.maxOf { buried(it.id) }) continue
            }
            val leader = address?.let(leading::get)?.takeIf { name -> guests.getValue(name).first.let { !WebAddress.areParts(row.link, row.title, it.link, it.title) } }
            if (twin != null) twins.getOrPut(twin) { mutableListOf() } += row
            else if (leader != null) guests.getValue(leader).second += row
            else {
                val name = Guests.name(row.key)
                guests[name] = row to mutableListOf()
                if (address != null) leading[address] = name
            }
        }
        Guests.Meld(twins.mapValues { (id, all) ->
            val entry = entries.getValue(id)
            val latest = all.sortedByDescending { it.updated }
            val link = links[id]?.takeIf { one -> all.any { it.id == one.remote } }
            val differing = latest.filter { row ->
                val isSame = row.title == entry.title && Guests.agree(row.summary.orEmpty(), entry.summary)
                if (link == null || row.id != link.remote || row.owner != member) !isSame
                // An older service does not say which revision brought the text.
                else !link.settles && (entry.rev > link.own || row.rev > link.rev && (row.title != entry.title || row.textRev?.let { it > link.rev } ?: !isSame))
            }
            Guests.Twin(latest, differing, 
                        // What another person shares under this address must not take the place of the own article.
                        differing.firstOrNull { it.updated > entry.updated && it.owner == member })
        }, guests.mapValues { (_, one) -> Guests.Alone(one.first, one.second) })
    }

    /** The articles of this phone together with those that only a service has. */
    private inner class Joined(val meld: Guests.Meld) {
        /** What the service has, for the rows that show that. */
        val rows: Map<String, ShelfItem> = meld.guests.mapValues { it.value.row } + meld.twins.mapNotNull { (id, twin) -> twin.later?.let { id to it.copy(away = ShelfItem.Away.VERSION) } }
        val all: Map<String, Entry> = entries.values.filter { !it.archived }.associate { own ->
            val later = rows[own.id]
            val role = own.role ?: meld.twins[own.id]?.rows?.firstNotNullOfOrNull { it.writtenRole?.word }
            own.id to if (later == null && role == own.role) own else own.copy(
                title = later?.title ?: own.title, updated = later?.updated ?: own.updated, role = role)
        } + meld.guests.mapValues { (name, one) ->
            one.row.run {
                Entry(id = name, title = title, rev = rev, created = updated, updated = updated, category = category.orEmpty(), source = source.orEmpty(),
                      summary = summary.orEmpty(), link = link, author = author, published = published, track = track, number = number, role = writtenRole?.word)
            }
        }
        /** From a name on the service to the one in [all]. */
        val names: Map<String, String> = (meld.twins.flatMap { (id, twin) -> twin.rows.map { Guests.name(it.key) to id } } + meld.guests.flatMap { (name, one) -> (one.others + one.row).map { Guests.name(it.key) to name } }).toMap()
        /** Articles that others shared, also when this phone has its own copy. */
        val shared: Set<String> = (meld.twins.filterValues { twin -> twin.rows.any { it.away == ShelfItem.Away.SHARED } }.keys + meld.guests.filterValues { one -> (one.others + one.row).any { it.away == ShelfItem.Away.SHARED } }.keys)
            .filterTo(HashSet()) { it in all }
        private val ordered = mutableMapOf<ShelfOrder, List<Entry>>()
        private var states: Triple<Map<String, State>, Map<String, State>, Map<String, State>>? = null

        fun present(order: ShelfOrder = ShelfOrder.NEWEST) = ordered.getOrPut(order) { all.values.sortedWith(sorting(order)) }

        fun states(own: Map<String, State>, there: Map<String, State>): Map<String, State> {
            states?.let { (one, other, both) -> if (one === own && other === there) return both }
            val both = HashMap(own)
            for ((id, twin) in meld.twins) for (row in twin.rows) there[Guests.name(row.key)]?.let { both[id] = (both[id] ?: State()).with(it) }
            for ((name, one) in meld.guests) both[name] = one.others.mapNotNull { there[Guests.name(it.key)] }.fold(there[name] ?: State()) { all, other -> all.with(other) }
            states = Triple(own, there, both)
            return both
        }

        fun row(entry: Entry, state: State?): ShelfItem =
            rows[entry.id]?.copy(read = state?.read == true, starred = state?.starred == true, later = state?.later == true, notes = state?.notes ?: 0)
                ?: this@LocalLibrary.row(entry, state).let { row ->
                    // A copy on this phone keeps what the service says of its page, also where its part alone does not.
                    if (meld.twins[entry.id]?.rows?.any { it.overview == true } == true) row.copy(overview = true) else row
                }
    }

    private fun lists(own: Map<String, State>, guests: Guests.Snapshot?): Pair<Joined, Map<String, State>> {
        val meld = guests?.meld ?: ALONE
        val lists = joined?.takeIf { it.meld === meld } ?: Joined(meld).also { joined = it }
        return lists to if (guests == null) own else lists.states(own, guests.states)
    }

    /** Whether the service has something that this phone did not bring there itself. */
    private fun isNew(name: String, row: ShelfItem, since: Long?) = since != null && row.updated > since && (entries[name]?.let { it.origin != null } ?: true)

    /** The row that the person's own article has on the service. Reports stay there, so they are none of these. */
    private fun Joined.own(name: String): ShelfItem? {
        meld.guests[name]?.let { one -> return (listOf(one.row) + one.others).firstOrNull { it.away == ShelfItem.Away.OWN } }
        return meld.twins[name]?.rows?.firstOrNull { it.away == ShelfItem.Away.OWN }
    }

    internal suspend fun cloudTally(meld: Guests.Meld, since: Long?): Guests.Tally = work {
        val lists = joined?.takeIf { it.meld === meld } ?: Joined(meld).also { joined = it }
        var all = 0
        var new = 0
        for (entry in lists.present()) {
            val row = lists.own(entry.id) ?: continue
            all += 1
            if (isNew(entry.id, row, since)) new += 1
        }
        Guests.Tally(all, new)
    }

    /** Everything that the person has on the service, in the rows of the page 「云端」. */
    internal suspend fun cloud(own: Map<String, State>, guests: Guests.Snapshot, since: Long?): CloudShelf = work {
        val (lists, states) = lists(own, guests)
        CloudShelf.of(lists.present().mapNotNull { entry ->
            val row = lists.own(entry.id) ?: return@mapNotNull null
            CloudShelf.Piece(lists.row(entry, states[entry.id]), row.updated, isNew(entry.id, row, since), entry.track, isNoNews(entry))
        })
    }

    /**
     * What the last briefs before this [day] said, the newest first. Those with words of an account that this one, made of [articles], has nothing of
     * are left out, or it would belong to that account too.
     */
    internal suspend fun earlierBriefs(day: Long, articles: Collection<String>, accounts: Set<String>): List<String> = work {
        val allowed = accounts + articles.mapNotNull { entries[it]?.origin }
        entries.values.filter { !it.archived && it.page == null && it.category == PhoneBrief.CATEGORY && it.source == PhoneBrief.SOURCE && it.created in day - 7 * 86_400 until day && (it.origin == null || it.origin in allowed) }
            // One that was written again counts once.
            .sortedByDescending { it.created }.distinctBy { it.title }.take(PhoneBrief.MOST_EARLIER).map { PhoneBrief.retelling(it.title, text(it)) }
    }

    /** Everything that came in after [since], on this phone and among the person's own articles on the service. What others share is left out. */
    internal suspend fun news(since: Long, own: Map<String, State>, guests: Guests.Snapshot?): List<PhoneBrief.News> = work {
        val (lists, states) = lists(own, guests)
        lists.present().mapNotNull { entry ->
            if (entry.category in SUMMARIES) return@mapNotNull null
            // What was written about a programme or a meeting is no news of it.
            if (isNoNews(entry) || isLegacyRoundup(entry)) return@mapNotNull null
            val state = states[entry.id]
            if (Guests.key(entry.id).isAway) {
                val row = lists.rows[entry.id]?.takeIf { it.away == ShelfItem.Away.OWN && it.updated > since } ?: return@mapNotNull null
                PhoneBrief.News(row.key, row.title, entry.category, entry.source, entry.summary, row.updated, entry.link, state?.read == true, state?.tags.orEmpty(), published = entry.published)
            } else {
                // The list may show the title and the time of another text. This is the one of the phone. What was moved here from elsewhere is not new.
                val mine = entries[entry.id]?.takeIf { it.page == null } ?: return@mapNotNull null
                val moment = minOf(mine.created, mine.updated)
                if (moment <= since) return@mapNotNull null
                PhoneBrief.News(ShelfItem.Key(ResourceKind.DOC, mine.id), mine.title, mine.category, mine.source, mine.summary, moment, mine.link, state?.read == true,
                                state?.tags.orEmpty(), LibraryText(mine, folder(mine.id)), mine.published)
            }
        }
    }

    /** What is read of an article of this phone: its summary or else its text. The line of the list alone says too little. */
    private fun beginning(entry: Entry): String {
        if (entry.page != null) return entry.summary
        val (summary, text) = try { LibraryText(entry, folder(entry.id)).parts() } catch (_: Problem) { null } ?: return entry.summary
        return summary.ifEmpty { text }.ifEmpty { entry.summary }
    }

    /**
     * What the person read or clipped since [since], newest first. Their own notes, reports and what others share are left out,
     * and what belongs to an account that is not among [here].
     */
    internal suspend fun seen(since: Long, own: Map<String, State>, guests: Guests.Snapshot?, here: Set<String>): List<Seen> = work {
        val (lists, states) = lists(own, guests)
        lists.present().mapNotNull { entry ->
            if (entry.category in UNSEEN) return@mapNotNull null
            val away = Guests.key(entry.id).isAway
            val row = if (away) lists.rows[entry.id] ?: return@mapNotNull null else null
            if (row?.away == ShelfItem.Away.SHARED) return@mapNotNull null
            val state = states[entry.id]
            // Nothing is sent of an account that is not connected.
            if (row == null && !(listOfNotNull(entries[entry.id]?.origin) + state?.accounts.orEmpty()).all { it in here || it == LibrarySync.EPISODE || it == MAC }) return@mapNotNull null
            val opened = state?.opened?.takeIf { it >= since }
            // What was moved here from elsewhere keeps the day on which it was collected.
            val clipped = minOf(entry.created, entry.updated).takeIf { entry.category == "剪藏" && it >= since }
            val moment = listOfNotNull(opened, clipped).maxOrNull() ?: return@mapNotNull null
            Seen(row?.key ?: ShelfItem.Key(ResourceKind.DOC, entry.id), entry.title, entry.source, if (row == null) beginning(entry) else entry.summary,
                 moment, clipped != null, !state?.marks.isNullOrEmpty())
        }.sortedWith(compareByDescending<Seen> { it.moment }.thenByDescending { it.key.name })
    }

    /** The person's own articles that name an institution in their source or title, since [since], newest first. */
    internal suspend fun naming(name: String, since: Long, own: Map<String, State>, guests: Guests.Snapshot?, here: Set<String>): List<Seen> = work {
        val (lists, states) = lists(own, guests)
        lists.present().mapNotNull { entry ->
            if (entry.category in UNSEEN) return@mapNotNull null
            val away = Guests.key(entry.id).isAway
            val row = if (away) lists.rows[entry.id] ?: return@mapNotNull null else null
            if (row?.away == ShelfItem.Away.SHARED) return@mapNotNull null
            val stored = if (away) null else entries[entry.id]
            if (row == null && !(listOfNotNull(stored?.origin) + states[entry.id]?.accounts.orEmpty()).all { it in here || it == LibrarySync.EPISODE || it == MAC }) return@mapNotNull null
            val moment = stored?.published ?: minOf(entry.created, entry.updated)
            if (moment < since || !(entry.source.contains(name, ignoreCase = true) || entry.title.contains(name, ignoreCase = true))) return@mapNotNull null
            Seen(row?.key ?: ShelfItem.Key(ResourceKind.DOC, entry.id), entry.title, entry.source, if (row == null) beginning(entry) else entry.summary, moment, false, false)
        }.sortedWith(compareByDescending<Seen> { it.moment }.thenByDescending { it.key.name }).take(24)
    }

    /** A brief that somebody else shared is theirs, and does not stand for the person's own. */
    private fun Joined.isOwn(entry: Entry) = !Guests.key(entry.id).isAway || rows[entry.id]?.away == ShelfItem.Away.OWN

    /** Whether another device wrote one already. */
    internal suspend fun hasBrief(since: Long, own: Map<String, State>, guests: Guests.Snapshot?): Boolean = work {
        val (lists) = lists(own, guests)
        lists.present().any { it.category == PhoneBrief.CATEGORY && it.source == PhoneBrief.SOURCE && it.updated >= since && lists.isOwn(it) }
    }

    /**
     * The brief of today and what its card says. One that a model wrote counts from [written] on and stands before one that the Mac put together,
     * which counts from [since].
     */
    internal suspend fun todaysBrief(since: Long, written: Long, own: Map<String, State>, guests: Guests.Snapshot?): Pair<ShelfItem, String>? = work {
        val (lists, states) = lists(own, guests)
        val all = lists.present().filter { it.category == PhoneBrief.CATEGORY && it.updated >= minOf(since, written) && lists.isOwn(it) }
        val entry = all.firstOrNull { it.source == PhoneBrief.SOURCE && it.updated >= written } ?: all.firstOrNull { it.source != PhoneBrief.SOURCE && it.updated >= since }
            ?: return@work null
        val isWritten = entry.source == PhoneBrief.SOURCE
        // Of one that lies only on the service the row has the first words.
        val body = if (Guests.key(entry.id).isAway) if (isWritten) entry.summary else "" else try { text(entry) } catch (_: Problem) { "" }
        lists.row(entry, states[entry.id]) to PhoneBrief.card(body, isWritten)
    }

    /** What reports and questions may use. Reports themselves are left out, or they would quote each other. */
    internal suspend fun texts(): List<LibraryText> = work { present().filter { it.page == null && it.category !in SUMMARIES }.map { LibraryText(it, folder(it.id)) } }

    /** Articles about the same thing, by their titles and the first words the lists have of them. */
    internal suspend fun related(id: String): List<Kin> {
        val all = work { present().filter { it.category !in SUMMARIES }.take(Related.COMPARED).filter { it.id != id }.map { it to Related.Text(it.id, it.title, if (it.page == null) it.summary else "") } }
        val focus = work { entries[id]?.let { Related.Text(it.id, it.title, if (it.page == null) it.summary else "") } } ?: return emptyList()
        val rows = all.associate { (entry) -> entry.id to entry }
        return withContext(context) { Related.find(focus, all.map { it.second }, wordBoundaries = relatedBoundaries) }.mapNotNull { (other, words) -> rows[other]?.let { Kin(row(it, null), words) } }
    }

    /** The accounts whose words a model saw: those of the articles, and those of the notes on them. */
    internal suspend fun accounts(articles: Collection<String>, states: Map<String, State>): Set<String> = work {
        // The person's own episodes belong to no account of a service.
        (articles.mapNotNull { entries[it]?.origin } + articles.flatMap { states[it]?.accounts.orEmpty() }).toSet() - LibrarySync.EPISODE - MAC
    }

    /** Stores a finished report. The same one again changes nothing. */
    internal suspend fun report(id: String, title: String, body: String, summary: String, writer: String, sources: List<String>, accounts: Set<String>,
                                category: String = "报告", source: String = "复盘"): Entry = work {
        val fromMac = sources.any { entries[it]?.origin == MAC }
        entries[id] ?: create(Entry(id = id, title = title.firstPoints(TITLE_LIMIT), rev = 1, created = clock(), updated = clock(), category = category, source = source, summary = summary.firstPoints(160),
                                    writer = writer.ifEmpty { null }, origin = origin(if (fromMac) accounts + MAC else accounts), sources = sources), body, emptyList())
    }

    /** Adds answers to the end of an article. Those made of the words of an account must not reach another one. Null when it is gone. */
    internal suspend fun append(turns: List<DiscussPrompt.Turn>, id: String, accounts: Set<String>): Entry? = work {
        val entry = entries[id]?.takeIf { !it.archived } ?: return@work null
        replace(entry, entry.title, FollowUp.appending(text(entry), turns)) {
            it.copy(updated = entry.updated, summary = entry.summary, isEdited = true, origin = origin(accounts + listOfNotNull(entry.origin) - LibrarySync.EPISODE) ?: entry.origin)
        }
    }

    /** An article that a report was made of. */
    class Source(val id: String, /** Null when it is not there any more. */ val title: String?)

    /** Empty for everything that is no report. */
    suspend fun sources(id: String): List<Source> = work { entries[id]?.sources.orEmpty().map { source -> Source(source, entries[source]?.takeIf { !it.archived }?.title) } }

    /** What a question about an article is answered from. */
    internal class Readable(val title: String, val text: String, val isPaper: Boolean, /** Not all of the originals of a report went in. */ val isShortened: Boolean, val accounts: Set<String>)

    /** All that the article says, every sentence once. For a report also the articles that it was made of. Null when it is gone. */
    internal suspend fun readable(id: String): Readable? {
        val (entry, originals) = work { entries[id]?.takeIf { !it.archived }?.let { entry -> entry to entry.sources.orEmpty().mapNotNull { entries[it]?.takeIf { source -> !source.archived } } } } ?: return null
        val ids = listOf(id) + entry.sources.orEmpty()
        val before = accounts(ids, emptyMap())
        val (text, isShortened) = withContext(context) {
            val own = LibraryText(entry, folder(id)).whole(Int.MAX_VALUE)?.let(ArticleTranslation::original).orEmpty().trim()
            val each = ReviewPrompt.share(entry.sources.orEmpty().size)
            var isShortened = false
            val parts = (if (own.isEmpty()) emptyList() else originals).mapNotNull { source ->
                val all = LibraryText(source, folder(source.id)).parts()?.toList()?.filter { it.isNotEmpty() }?.joinToString("\n\n") ?: return@mapNotNull null
                if (all.codePointCount(0, all.length) > each) isShortened = true
                "《${source.title}》\n" + DiscussPrompt.cut(all, each)
            }
            own + (if (parts.isEmpty()) "" else "\n\n===== 原文 =====\n" + parts.joinToString("\n\n")) to isShortened
        }
        // A sync may have replaced a text while it was read.
        return Readable(entry.title, text, entry.isPaper, isShortened, before + accounts(ids, emptyMap()))
    }

    // Answering like a service

    internal class Refused(val status: Int, val reason: String) : Exception(reason)

    /** Requests to [ROUTE] never leave the app. */
    internal fun transport(states: () -> Map<String, State>, guests: () -> Guests.Snapshot? = { null }) = Transport { message ->
        val operation = message.url.substringAfterLast('/')
        if (PhoneResearch.isOperation(operation)) return@Transport withContext(context) { studies.answer(operation, json.parseToJsonElement(message.body).jsonObject) }
        // Asked on the thread of the caller, to which the reading state belongs.
        val now = states()
        val there = guests()
        val input = json.parseToJsonElement(message.body).jsonObject
        withContext(context) {
            try {
                val words = SearchWords(input["query"]?.jsonPrimitive?.content.orEmpty())
                if (message.url.endsWith("/shelf") && !words.isEmpty) return@withContext Transport.Reply(200, json.encodeToString(search(words, input, now, there) { ensureActive() }))
                val active = { ensureActive() }
                Transport.Reply(200, lock.withLock {
                    load()
                    answer(operation, input, now, there, active)
                })
            } catch (refused: Refused) {
                Transport.Reply(refused.status, json.encodeToString(mapOf("error" to refused.reason)))
            } catch (problem: Problem) {
                throw ReadingProblem(ReadingProblem.Kind.LIBRARY, reason = problem.words)
            }
        }
    }

    private fun answer(operation: String, input: JsonObject, states: Map<String, State>, guests: Guests.Snapshot?, active: () -> Unit): String {
        fun word(name: String) = input[name]?.jsonPrimitive?.content.orEmpty()
        fun number(name: String) = input[name]?.jsonPrimitive?.longOrNull ?: 0
        fun present(id: String) = entries[id]?.takeIf { !it.archived && word("kind").let { kind -> kind.isEmpty() || kind == ResourceKind.DOC.key } }
            ?: throw Refused(404, "not_found")
        return when (operation) {
            "shelf" -> {
                active()
                json.encodeToString(lists(states, guests).let { (lists, all) -> shelf(input, lists, all) })
            }
            "shelf_facets" -> json.encodeToString(lists(states, guests).let { (lists, all) -> facets(lists, all) })
            "brief" -> json.encodeToString(brief(number("today"), states, lists(states, guests).first))
            "reader" -> present(word("id")).let {
                json.encodeToString(ReaderDocument(ResourceKind.DOC, it.id, it.title, it.rev, it.updated, text(it), "", ReadingSection.BODY, 0, it.author, it.published, it.seconds))
            }
            "read" -> present(word("id")).let { entry ->
                json.encodeToString(DocumentContent(entry.id, entry.rev, entry.archived, entry.files.map { file ->
                    // A file that is missing is reported by its digest, not hidden.
                    val data = try { File(File(folder(entry.id), "files"), file.digest).contents() } catch (_: IOException) { null }
                    DocumentContent.Attachment(file.name, Base64.getEncoder().encodeToString(data ?: ByteArray(0)), file.digest)
                }))
            }
            "pair_status" -> json.encodeToString(PairingStatus(MEMBER, PairingStatus.State.ALLOWED, null, Long.MAX_VALUE, "team"))
            else -> throw Refused(404, "not_found")
        }
    }

    // Lists

    private fun row(entry: Entry, state: State?) = ShelfItem(
        ResourceKind.DOC, entry.id, entry.title, entry.rev, entry.updated, entry.category, entry.source,
        // Seen in the list, or an empty article would only be found days later.
        summary = entry.page?.let { page -> page.reason?.let { "没有取到正文：$it" } ?: "正文还没有取到" } ?: entry.summary,
        read = state?.read == true, starred = state?.starred == true, later = state?.later == true, notes = state?.notes ?: 0,
        author = entry.author, published = entry.published, link = entry.link, track = entry.track, number = entry.number,
        overview = true.takeIf { entry.role == MeetingRole.OVERVIEW.word || entry.category == "播客" && entry.role == MeetingRole.THEME.word },
        singleEpisode = entry.singleEpisode, studyPlaylist = entry.singleEpisode && entry.studyPlaylist, pdfName = entry.files.firstOrNull { it.name.endsWith(".pdf", true) }?.name)

    private fun present(order: ShelfOrder = ShelfOrder.NEWEST): List<Entry> = ordered.getOrPut(order) { entries.values.filter { !it.archived }.sortedWith(sorting(order)) }

    private fun moment(entry: Entry, order: ShelfOrder) = if (order == ShelfOrder.PUBLISHED) entry.published ?: entry.updated else entry.updated

    private fun sorting(order: ShelfOrder): Comparator<Entry> = when (order) {
        ShelfOrder.NEWEST, ShelfOrder.PUBLISHED, ShelfOrder.UNREAD -> compareByDescending<Entry> { moment(it, order) }
        ShelfOrder.OLDEST -> compareBy { it.updated }
        ShelfOrder.NAME -> compareBy(NameOrder()) { it.title }
    }.thenBy { it.id }

    private fun JsonObject.word(name: String) = this[name]?.jsonPrimitive?.content.orEmpty()

    /** What the filters leave, in the order that was asked for. */
    private fun Joined.hasPdf(entry: Entry): Boolean =
        rows[entry.id]?.let { it.pdfName != null } ?: entry.files.any { it.name.endsWith(".pdf", true) }

    private fun chosen(input: JsonObject, lists: Joined, states: Map<String, State>, order: ShelfOrder): List<Entry> {
        val today = input["today"]?.jsonPrimitive?.longOrNull ?: 0
        val category = input.word("category")
        val source = input.word("source")
        val list = input.word("list")
        val tag = input.word("tag")
        val year = input.word("year").toIntOrNull()
        val month = input.word("month").toIntOrNull()
        val opened = input.word("opened").toBooleanStrictOrNull()
        val format = input.word("paperFormat")
        val fold = input.word("fold").takeIf { it.isNotEmpty() }?.let { decodeOrNull<Where>(it) }
        return lists.present(order).filter { entry ->
            val state = states[entry.id]
            entry.inScope(year, month, opened, state) && (format.isEmpty() || (lists.hasPdf(entry) == (format == "PDF"))) &&
                entry.updated >= today && (category.isEmpty() || entry.category == if (category == ShelfFilter.UNCATEGORIZED) "" else category) &&
                (source.isEmpty() || entry.source == source) && (fold == null || fold.matches(Organizer.subject(entry, null))) &&
                // As the topics count them.
                (tag.isEmpty() || tag in state?.tags.orEmpty() && entry.page == null && entry.category !in SUMMARIES && !Guests.key(entry.id).isAway) && when (list) {
                    "starred" -> state?.starred == true
                    "later" -> state?.later == true
                    "unread" -> state?.read != true && !isNoNews(entry)
                    "notes" -> (state?.notes ?: 0) > 0
                    "remarked" -> state != null && (state.reflection.isNotBlank() || state.marks.any { it.note.isNotBlank() })
                    "shared" -> entry.id in lists.shared
                    "cloud" -> lists.own(entry.id) != null
                    else -> true
                }
        }.let { rows -> if (order == ShelfOrder.UNREAD) rows.partition { states[it.id]?.read != true }.let { (unread, read) -> unread + read } else rows }
    }

    private fun isShelfOverview(entry: Entry): Boolean {
        if (entry.category !in GATHERED) return false
        when (MeetingRole.of(entry.role)) {
            MeetingRole.OVERVIEW -> return true
            // A local meeting theme remains a directory page. A role supplied only by the service marks a summary.
            MeetingRole.THEME -> return entry.category == "播客" || entries[entry.id]?.role == null
            MeetingRole.INDEX -> if (entry.category == "会议") return false
            null -> Unit
        }
        if (entry.number != null || entry.singleEpisode) return false
        if (entry.audio != null || entry.video != null || entry.feed != null || isMediaDetailPath(entry.id)) return false
        if (entry.source.isBlank()) return mediaOverviewTitle(entry.category, entry.title, null)
        return isAbout(entry, Guests.key(entry.id).isAway)
    }

    private fun shelf(input: JsonObject, lists: Joined, states: Map<String, State>): ShelfPage {
        val order = ShelfOrder.entries.firstOrNull { it.key == input.word("order") } ?: ShelfOrder.NEWEST
        var rows = chosen(input, lists, states, order)
        // The last row of the page before, which may be gone by now. A title may have spaces, an identifier has none.
        val after = input.word("after")
        val value = after.substringBeforeLast(' ', "")
        if (after.isNotEmpty()) {
            val number = if (order == ShelfOrder.NAME) 0 else value.toLongOrNull() ?: throw Refused(400, "bad_cursor")
            val last = Entry(id = after.substringAfterLast(' '), title = value, rev = 1, created = 0, updated = number, published = number)
            val sorting = sorting(order)
            // Those that were not read come first, each part from the newest on. The cursor of a read one begins with a minus.
            fun isRead(entry: Entry) = states[entry.id]?.read == true
            rows = if (order == ShelfOrder.UNREAD) rows.filter { if (isRead(it) != number < 0) isRead(it) else sorting.compare(it, last.copy(updated = abs(number))) > 0 }
                   else rows.dropWhile { sorting.compare(it, last) <= 0 }
        }
        // Resolve only enough visible rows for the page and its continuation.
        if (input.word("hideMediaSummaries") == "true") {
            rows = rows.asSequence().filterNot(::isShelfOverview)
                .take(PAGE + 1).toList()
        }
        val next = rows.getOrNull(PAGE - 1)?.takeIf { rows.size > PAGE }
        return ShelfPage(rows.take(PAGE).map { lists.row(it, states[it.id]) }, next?.let {
            val place = if (order == ShelfOrder.NAME) it.title else (moment(it, order) * if (order == ShelfOrder.UNREAD && states[it.id]?.read == true) -1 else 1).toString()
            place + " " + it.id
        })
    }

    /** Articles with the words in their titles come first. The rest keeps its order. The texts are read without holding up the library. */
    private suspend fun search(words: SearchWords, input: JsonObject, own: Map<String, State>, guests: Guests.Snapshot?, active: () -> Unit): ShelfPage {
        val (lists, states) = work { lists(own, guests) }
        // The service looked through its own texts.
        val also = (input["also"] as? JsonArray)?.mapNotNullTo(HashSet()) { lists.names[it.jsonPrimitive.content] }.orEmpty()
        // The best results come first, whatever the list was sorted by. Otherwise the newest could be cut off.
        val order = ShelfOrder.entries.firstOrNull { it.key == input.word("order") } ?: ShelfOrder.NEWEST
        val (named, rest) = work { chosen(input, lists, states, order) }.partition { words.stand(it.title) || words.stand(it.source) }
        val found = mutableListOf<Pair<Entry, ShelfHit?>>()
        fun look(entry: Entry, body: String?): ShelfHit? {
            val state = states[entry.id]
            return state?.written(words, entry.id) ?: body?.let(words::excerptOfArticle)?.let { ShelfHit(entry.id, ShelfHit.Place.BODY, it) } ?: state?.quote(words, entry.id)
                ?: (if (Guests.key(entry.id).isAway) words.excerpt(entry.summary)?.let { ShelfHit(entry.id, ShelfHit.Place.BODY, it) } else said(entry, words)) ?: state?.tagged(words, entry.id) ?: ShelfHit(entry.id, ShelfHit.Place.BODY, "").takeIf { entry.id in also }
        }
        // One text that cannot be read must not hide the others. It may have got a new one meanwhile, and the old one is gone.
        // What only the service has lies in no file here, and its name is not one of this phone.
        suspend fun body(entry: Entry): String? = if (Guests.key(entry.id).isAway) null else try { file(entry).contents()?.let { String(it) } } catch (_: IOException) { null }
            ?: work { try { entries[entry.id]?.let(::text) } catch (_: Problem) { null } }
        for (entry in named.take(MOST_FOUND)) {
            active()
            found += entry to look(entry, body(entry))
        }
        for (block in rest.chunked(256)) {
            if (found.size > MOST_FOUND) break
            active()
            // Several at a time, because a large library takes long otherwise. They keep their order.
            found += coroutineScope {
                block.chunked(64).map { part -> async(context) { part.mapNotNull { entry -> active(); look(entry, body(entry))?.let { entry to it } } } }.awaitAll().flatten()
            }
        }
        return ShelfPage(found.take(MOST_FOUND).map { (entry, _) -> lists.row(entry, states[entry.id]) }, null, found.mapNotNull { (entry, hit) -> hit?.takeIf { it.excerpt.isNotEmpty() }?.let { lists.rows[entry.id]?.let { row -> it.copy(id = Guests.name(row.key)) } ?: it } }, named.size > MOST_FOUND || found.size > MOST_FOUND)
    }

    private fun said(entry: Entry, words: SearchWords): ShelfHit? {
        if (!entry.hasWords) return null
        val data = try { File(folder(entry.id), WORDS).contents()?.let { String(it) } } catch (_: IOException) { null }
        if (data == null || !words.mayStandInFile(data)) return null
        decodeOrNull<Transcript>(data)?.parts?.forEachIndexed { place, part -> words.excerpt(part.text)?.let { return ShelfHit(entry.id, ShelfHit.Place.TRANSCRIPT, it, part = place) } }
        return null
    }

    private fun facets(lists: Joined, states: Map<String, State>): ShelfFacets {
        val all = lists.present()
        val quiet = all.filter(::isNoNews).mapTo(HashSet()) { it.id }
        fun isUnread(entry: Entry) = states[entry.id]?.read != true && entry.id !in quiet
        val categories = all.groupBy { it.category }
        val sources = all.filter { it.source.isNotEmpty() }.groupBy { it.source }
        fun count(matches: (State?) -> Boolean) = all.count { matches(states[it.id]) }
        return ShelfFacets(
            all.size, all.size,
            (CATEGORIES + "").mapNotNull { name -> categories[name]?.let { rows -> ShelfFacets.Count(name, rows.size, rows.count(::isUnread)) } },
            sources.entries.sortedWith(compareByDescending<Map.Entry<String, List<Entry>>> { it.value.size }.thenBy { it.key }).take(200).map { (name, rows) -> ShelfFacets.Count(name, rows.size, rows.count(::isUnread)) },
            ShelfFacets.Lists(count { it?.starred == true }, count { it?.later == true }, all.count(::isUnread), count { (it?.notes ?: 0) > 0 }, lists.shared.size),
            rules().let { rules -> if (rules.isEmpty()) emptyList() else all.map { it to Organizer.subject(it, null) }.let { subjects -> rules.map { rule -> subjects.filter { rule.where.matches(it.second) }.let { rows -> ShelfFacets.Count(rule.id, rows.size, rows.count { isUnread(it.first) }) } } } })
    }

    /** Three that were not read yet. The sources take turns, as on the service. */
    private fun brief(today: Long, states: Map<String, State>, lists: Joined): DailyBrief {
        val new = present().filter { it.updated >= today }
        val rest = new.filter { it.category !in SUMMARIES && !isNoNews(lists.all.getValue(it.id)) }
        val unread = rest.filter { states[it.id]?.read != true }
        val groups = unread.groupBy { it.category to it.source }.values
        val chosen = (0 until 3).flatMap { turn -> groups.mapNotNull { it.getOrNull(turn) } }.take(3)
        return DailyBrief(today, rest.size, unread.size, chosen.map { row(it, states[it.id]) },
                          new.firstOrNull { it.category == "简报" }?.let { row(it, states[it.id]) })
    }

    companion object {
        const val MEMBER = "me"
        private val ALONE = Guests.Meld()
        /** Stands where the text of a page belongs until it has been read. */
        const val PLACEHOLDER = "这里只存了链接，没有抓取正文。"
        /** The same for a PDF whose words have not been taken out yet. */
        const val UNREAD = "这里只存了 PDF，还没有取出文字。"
        /** The PDF beside an article that its page stands for. */
        internal fun file(address: String): String? = if (address.startsWith("file:")) address.substring(5) else null
        /** The limits of the service for one document. */
        const val MOST_BYTES = 10 * 1024 * 1024
        const val MOST_FILES = 32
        private const val GIVEN = "given.md"
        private val BODY = Regex("body-\\d+\\.md")
        private const val WORDS = "words.json"
        /** The second one is there when Spark was ended while it wrote. */
        private val MADE = listOf("made.md", "made-next.md")
        private val HEADINGS = listOf("## 节目简介", "## 原文")
        private val SUMMARIES = listOf("报告", "简报")

        internal class Parts(val head: String, val made: String, val rest: String)

        /**
         * The facts above the text, the summary that was made before, and the text without both.
         * A summary that the person changed is no longer found and stays as a part of the text.
         */
        internal fun parts(body: String, folder: File): Parts {
            val made = MADE.firstNotNullOfOrNull { name -> try { File(folder, name).contents() } catch (_: IOException) { throw Problem(Problem.Kind.DISK) }?.let { String(it) }?.takeIf { it.isNotEmpty() && it in body } }.orEmpty()
            val origin = body.lineSequence().take(40).firstOrNull { it.startsWith("原网页：") }.orEmpty()
            val head = if (made.isNotEmpty()) body.substringBefore(made) else if (origin.isEmpty()) "" else body.substringBefore(origin) + origin
            var rest = body.substring(head.length + made.length).trim()
            HEADINGS.forEach { if (rest.startsWith(it + "\n")) rest = rest.removePrefix(it).trim() }
            return Parts(head.trim(), made, rest)
        }

        /** What was said in an episode, from its folder. */
        internal fun said(folder: File): Transcript? = try { File(folder, WORDS).contents()?.let { decodeOrNull<Transcript>(String(it)) } } catch (_: IOException) { null }

        /** Words of one account must not reach another one. Those of two accounts stay on this phone. */
        internal fun origin(accounts: Set<String>): String? = if (accounts.size > 1) "several" else accounts.firstOrNull()

        internal const val TITLE_LIMIT = 300
        private const val PAGE = 100
        /** Nobody reads on after that many, and looking on would take long for a common word. */
        internal const val MOST_FOUND = 150
        /** The origin of what came from the person's own Mac, or has gone there. No account of a service gets it. */
        internal const val MAC = "mac"
        internal val CATEGORIES = ShelfFilter.CATEGORIES + "简报"
        private val NAME = Regex("[A-Za-z0-9][A-Za-z0-9_-]{0,127}")
        internal val ROUTE = ServiceRoute(listOf("https://library.invalid"))
        internal val INFO = Capabilities(1, "local", "team", MEMBER, "owner", true, Capabilities.Lists(1, labels = true, filters = true, lists = true, brief = true))

        /** The same name for the same text, also usable as the name of a folder. */
        internal fun name(text: String): String {
            val mark = fingerprint(text.toByteArray())
            return listOf(0..7, 8..11, 12..15, 16..19, 20..31).joinToString("-") { mark.substring(it) }
        }

        internal fun isName(id: String) = NAME.matches(id)

        /** The same for the same attachments in any order. */
        internal fun fileDigest(files: List<Pair<String, String>>) = fingerprint(files.map { it.first + "\n" + it.second }.sorted().joinToString("\n").toByteArray())

        private val LINK = Regex("""^(?:- )?(?:原网页|原文链接|链接|url|source_url|link)[:：]\s*["'<]?(https?://[^\s"'<>]+)""", RegexOption.IGNORE_CASE)

        /** The page that an article names as its origin. Only its beginning speaks of that. */
        internal fun link(body: String): String? = body.lineSequence().filter { it.isNotEmpty() }.take(20).firstNotNullOfOrNull { LINK.find(it)?.groupValues?.get(1) }

        /** Two texts with the same digest are the same article. */
        internal fun digest(title: String, body: String) = fingerprint((title + "\n" + body).toByteArray())

        private val SKIPPED = listOf("#", "![", "```")

        /** The beginning of the text without headings, pictures and addresses. */
        internal fun excerpt(body: String): String {
            var lines = body.lineSequence().filter { it.isNotEmpty() }.take(200).toList()
            if (lines.firstOrNull() == "---") {
                val end = lines.drop(1).indexOf("---")
                if (end >= 0) lines = lines.drop(end + 2)
            }
            val words = StringBuilder()
            for (line in lines) {
                if (words.length >= 160) break
                if (line == PLACEHOLDER || line == UNREAD || ArticleFacts.isFact(line) || SKIPPED.any(line::startsWith)) continue
                val plain = ArticleText.plain(line.take(600)).trim { it in ">-*| \t" }.trim()
                if (plain.isNotEmpty()) words.append(if (words.isEmpty()) "" else " ").append(plain)
            }
            return words.toString().firstPoints(160)
        }

        /** Names that differ and hold no path, because the service refuses paths and repeated names. */
        internal fun safeNames(wanted: List<String>): List<String> {
            val used = mutableSetOf<String>()
            return wanted.map { name ->
                val clean = Normalizer.normalize(name, Normalizer.Form.NFC)
                    .filter { it !in "/\\:[]|%" && Character.getType(it).toByte() !in listOf(Character.CONTROL, Character.FORMAT) }.trimStart('.', ' ')
                val dot = clean.lastIndexOf('.').let { if (it < 0) clean.length else it }
                val stem = clean.substring(0, dot).firstPoints(120).ifEmpty { "文件" }
                val end = clean.substring(dot).firstPoints(20)
                var result = stem + end
                var number = 2
                while (!used.add(result.lowercase())) {
                    result = SparkText.spaced(stem, "$number$end")
                    number += 1
                }
                result
            }
        }
    }
}
