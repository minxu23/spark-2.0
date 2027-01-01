package dev.sparkcloud.spark2.core

import java.io.File
import java.nio.file.Files
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.Serializable
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Test

/** The rules in `contracts/formats/sync-cases.json`, which the Apple app has to pass too. */
@OptIn(ExperimentalCoroutinesApi::class)
class SyncCasesTest {
    @Serializable class Cases(val about: String, val texts: List<Text>, val marks: List<Marks>, val reading: List<Reading>, val quotes: List<Quote>, val same: List<Same>)
    @Serializable class Known(val text: String, val isCurrent: Boolean)
    /** [ledger] is what became of the notes about earlier syncs: kept, lost or damaged. Without [held] either answer will do. */
    @Serializable class Text(val name: String, val start: String, val ledger: String = "kept", val onMac: String? = null, val onPhone: String? = null, val trashedOnMac: Boolean = false,
                             val trashedOnPhone: Boolean = false, val known: Known? = null, val phone: String, val archived: Boolean = false, val mac: String?, val beside: List<String> = emptyList(), val held: Boolean? = null)
    @Serializable data class Look(val tags: List<String> = emptyList(), val starred: Boolean = false, val reflection: String = "")
    @Serializable data class Sent(val tagged: List<String> = emptyList(), val untagged: List<String> = emptyList(), val starred: Boolean? = null, val reflection: String? = null)
    @Serializable class Marks(val name: String, val start: Look, val onMac: Look? = null, val onPhone: Look? = null, val phone: Look, val sent: Sent)
    @Serializable class At(val fraction: Double, val updated: Long, val pending: Boolean = false)
    @Serializable class Reading(val name: String, val supports: Boolean = true, val onMac: At? = null, val onPhone: At? = null, val phone: At? = null, val sent: At? = null)
    /** The mark finds its place only in the last of the [texts]. */
    @Serializable class Quote(val name: String, val quote: String, val nth: Int, val count: Int, val note: String, val texts: List<String>, val paragraph: Int)
    @Serializable class Item(val title: String, val link: String, val text: String, val published: Long? = null)
    @Serializable class There(val title: String, val link: String, val body: String, val published: Long? = null)
    @Serializable class Same(val name: String, val here: List<Item>, val there: There, val twin: Int? = null)

    private val cases = json.decodeFromString<Cases>(File(System.getProperty("spark.samples")!!).resolveSibling("sync-cases.json").readText())
    private val roots = mutableListOf<File>()

    @After fun clean() = roots.forEach { it.deleteRecursively() }

    private fun root() = Files.createTempDirectory("sync-cases").toFile().also { roots += it }

    private fun TestScope.phone(root: File, mac: FakeMac): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        val saved = SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "phone")
        val session = MobileSession(MemoryStore(), mac, backgroundScope, here, File(root, "Reading"),
                                    Standalone(LocalLibrary(File(root, "Local"), here) { NOW }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() }),
                                    MemoryStore(saved)) { NOW }
        session.openLibrary()
        return session
    }

    private fun TestScope.sync(session: MobileSession) {
        var done = false
        launch { session.mac!!.run(); done = true }
        until("synced") { done }
    }

    private val id = "mac-a"

    @Test fun texts() {
        for (case in cases.texts) runTest {
            val mac = FakeMac().apply { keepsBoth = true }
            val root = root()
            mac.articles[id] = FakeMac.Article(case.start)
            var session = phone(root, mac)
            sync(session)
            val library = session.library!!
            mac.down = true
            case.onPhone?.let { library.save(id, library.entry(id)!!.rev, "合成文章", it) }
            if (case.trashedOnPhone) library.setArchived(id, true)
            mac.down = false
            case.onMac?.let { mac.articles[id] = FakeMac.Article(it) }
            if (case.trashedOnMac) { mac.articles.remove(id); mac.gone += id }
            case.known?.let { mac.known[id] = MacShare.Known(LocalLibrary.digest("合成文章", it.text), LocalLibrary.fileDigest(emptyList()), it.isCurrent) }
            val ledger = File(root, "Local/Mac/pairs.json")
            when (case.ledger) {
                "lost" -> ledger.delete()
                "damaged" -> ledger.writeText("{")
            }
            if (case.ledger != "kept") session = phone(root, mac)
            repeat(3) { sync(session) }
            assertEquals(case.name, case.phone, session.library!!.whole(id)?.body)
            assertEquals(case.name, case.archived, session.library!!.entry(id)?.archived)
            assertEquals(case.name, case.mac, mac.articles[id]?.body)
            assertEquals(case.name, case.beside, mac.beside)
            case.held?.let { held -> assertEquals(case.name, if (held) listOf(id) else emptyList(), session.mac!!.state.value.held.map { it.id }) }
            // A phone may ask for pairing again when its notes are damaged, or compare everything anew.
            if (case.ledger != "damaged") assertEquals(case.name, null, session.mac!!.state.value.problem)
        }
    }

    @Test fun marks() {
        fun state(look: Look) = MacShare.State(reflection = look.reflection, tags = look.tags, starred = look.starred)
        for (case in cases.marks) runTest {
            val mac = FakeMac()
            mac.articles[id] = FakeMac.Article("正文。")
            mac.states[id] = state(case.start)
            val session = phone(root(), mac)
            sync(session)
            val store = session.openLibrary()!!.store
            val key = ShelfItem.Key(ResourceKind.DOC, id)
            mac.down = true
            case.onPhone?.let { look ->
                store.change(key) { it.copy(reflection = look.reflection, starred = if (look.starred == (it.starred?.value == true)) it.starred else LocalFlag(look.starred)).tagging { with(look.tags) } }
            }
            mac.down = false
            case.onMac?.let { mac.states[id] = state(it) }
            mac.notes.clear()
            sync(session)
            val record = store.record(key)
            assertEquals(case.name, case.phone.copy(tags = case.phone.tags.sorted()), Look(record.tags.sorted(), record.starred?.value == true, record.reflection))
            assertEquals(case.name, case.sent, Sent(mac.notes.flatMap { it.tagged }.sorted(), mac.notes.flatMap { it.untagged }.sorted(),
                                                    mac.notes.firstNotNullOfOrNull { it.starred }, mac.notes.firstNotNullOfOrNull { it.reflection }?.new))
        }
    }

    @Test fun reading() {
        fun At.plain() = MacShare.Reading(fraction, updated)
        for (case in cases.reading) runTest {
            val mac = FakeMac().apply { supportsReading = case.supports }
            mac.articles[id] = FakeMac.Article("一。\n\n二。")
            val session = phone(root(), mac)
            sync(session)
            val store = session.openLibrary()!!.store
            val key = ShelfItem.Key(ResourceKind.DOC, id)
            case.onPhone?.let { at -> store.change(key) { it.copy(personalReading = at.plain(), pendingReading = at.pending) } }
            case.onMac?.let { mac.states[id] = MacShare.State(reading = it.plain()) }
            repeat(2) { sync(session) }
            assertEquals(case.name, case.phone?.plain(), store.record(key).personalReading)
            assertEquals(case.name, case.sent?.plain() ?: case.onPhone?.takeIf { case.onMac == null && case.supports }?.plain(), mac.readings.values.firstOrNull())
        }
    }

    @Test fun quotes() {
        for (case in cases.quotes) runTest {
            val mac = FakeMac()
            mac.states[id] = MacShare.State(listOf(MacShare.Mark("t:1", case.quote, case.nth, case.count, case.note)))
            val session = phone(root(), mac)
            val key = ShelfItem.Key(ResourceKind.DOC, id)
            case.texts.forEachIndexed { index, text ->
                mac.articles[id] = FakeMac.Article(text)
                repeat(2) { sync(session) }
                assertEquals(case.name, if (index == case.texts.lastIndex) listOf(case.note to case.paragraph) else emptyList(),
                             session.openLibrary()!!.store.record(key).highlights.map { it.note to it.paragraph })
            }
            assertEquals(case.name, emptyList<MacShare.Note>(), mac.notes)
        }
    }

    @Test fun same() {
        for (case in cases.same) runTest {
            val library = phone(root(), FakeMac()).library!!
            val feed = Feed(id = "11111111-2222-3333-4444-555555555555", title = "合成订阅", kind = "信息", address = "https://a.example/feed", start = 0, added = NOW)
            val ids = case.here.map { library.take(FeedItem(it.title, it.link, it.text, published = it.published, key = it.title, hasOwnLink = false), feed, NOW)!! }
            val there = case.there
            val found = library.twin(MacShare.Article(id, "t", there.title, "信息", "", "", there.body, created = NOW, updated = NOW, published = there.published, link = there.link))
            assertEquals(case.name, case.twin?.let(ids::get), found?.id)
        }
    }
}
