package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import java.nio.file.Files
import java.util.Base64
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** A Mac that answers from memory. Everything in it is made up. */
private inline fun <reified T> reply(value: T) = Transport.Reply(200, MacShare.format.encodeToString(value))

internal class FakeMac : Transport {
    class Article(var body: String, var title: String = "合成文章", val files: MutableMap<String, ByteArray> = linkedMapOf(), val link: String? = null, var role: String? = null)

    var dropped: List<String>? = null
    var downloadOnly = false
    var library = "one"
    val gone = mutableListOf<String>()
    val articles = linkedMapOf<String, Article>()
    val states = mutableMapOf<String, MacShare.State>()
    val known = mutableMapOf<String, MacShare.Known>()
    var preparingOnChange = false
    var missingState: String? = null
    var loseNextChangeReply = false
    var episodeReply: MacShare.Done? = null
    var onNote: (suspend (MacShare.Note) -> MacShare.Noted)? = null
    var down = false
    var awaitingApproval = false
    var ended = false
    var preparing = 0
    var supportsReading = false
    /** What came from the phone, by article. */
    val readings = mutableMapOf<String, MacShare.Reading>()
    /** As the real one: a change of another text than the present one is laid beside it. */
    var keepsBoth = false
    val beside = mutableListOf<String>()
    val asked = mutableListOf<String>()
    val changes = mutableListOf<MacShare.Change>()
    val notes = mutableListOf<MacShare.Note>()
    val received = mutableMapOf<String, ByteArray>()
    /** The subscriptions. Null for a Spark that does not know them yet. */
    var feeds: MutableList<MacShare.Feed>? = null
    val feedsGone = mutableListOf<String>()
    /** As with a source that the Mac cannot read. */
    var refusesFeeds = false
    val feedChanges = mutableListOf<MacShare.FeedChange>()
    /** The logs of the research projects. Null for a Spark that does not know them yet. */
    var studies: MutableMap<String, MutableList<String>>? = null
    val texts = mutableMapOf<String, MutableMap<String, ByteArray>>()

    private fun made(id: String): MacShare.Article? = articles[id]?.let { one ->
        val files = one.files.map { MacShare.File(it.key, fingerprint(it.value), it.value.size.toLong()) }
        val new = MacShare.Article(id, "", one.title, "剪藏", "", one.body.take(20), one.body, files, created = 1_790_000_000, updated = 1_790_000_000)
        MacShare.Article(id, fingerprint((new.known.content + new.known.files + one.role.orEmpty()).toByteArray()).take(32), one.title, "剪藏", "", new.summary, one.body, files, created = new.created, updated = new.updated, published = one.link?.let { new.created }, link = one.link, role = one.role)
    }

    private fun token(state: MacShare.State?) = if (state == null) "" else fingerprint(MacShare.format.encodeToString(state).toByteArray()).take(32)

    override suspend fun send(message: Transport.Message): Transport.Reply {
        if (down) throw ReadingProblem(Kind.UNREACHABLE)
        val operation = message.url.substringAfterLast('/')
        val input = json.parseToJsonElement(message.body).jsonObject
        fun text(name: String) = input.getValue(name).jsonPrimitive.content
        fun maybe(name: String) = (input[name] as? JsonPrimitive)?.content
        fun plain(value: String, status: Int = 200) = Transport.Reply(status, value)
        fun refuse(status: Int, reason: String) = plain("""{"error":"$reason"}""", status)
        asked += operation
        if (ended) return refuse(403, "access_denied")
        return when (operation) {
            "redeem" -> plain("""{"id":"phone","token":"${text("next")}","expires":4000000000,"state":"waiting","digits":"4821","service":"personal"}""")
            "pair_status" -> if (awaitingApproval)
                plain("""{"id":"phone","state":"waiting","digits":"4821","expires":4000000000,"service":"personal"}""")
            else plain("""{"id":"phone","state":"allowed","expires":4000000000,"service":"personal"}""")
            "pair_leave" -> plain("""{"revoked":true}""")
            "download_done" -> plain("{}")
            "library" -> {
                if (preparing > 0) { preparing -= 1; return refuse(503, "preparing") }
                val rows = articles.keys.sorted().map { MacShare.Row(it, made(it)!!.text, token(states[it]), known[it]) }
                val stamp = fingerprint((rows.joinToString { it.id + it.text + it.state } + library + gone).toByteArray())
                reply(MacShare.Library(library, "合成 Mac", stamp, rows.takeIf { maybe("since") != stamp }, gone.toList().takeIf { maybe("since") != stamp }, downloadOnly, supportsReading, dropped))
            }
            "states" -> reply(MacShare.States(input.getValue("ids").jsonArray.map { it.jsonPrimitive.content }.filterNot { it == missingState }.associateWith { id -> MacShare.One(token(states[id]), states[id] ?: MacShare.State()) }))
            "article" -> made(text("id"))?.let { reply(it) } ?: refuse(404, "not_found")
            "file" -> {
                val data = articles.getValue(text("id")).files.values.first { fingerprint(it) == text("digest") }
                val from = text("offset").toInt()
                // Smaller parts than the real ones.
                Transport.Reply(200, "", data.copyOfRange(from, minOf(from + 4, data.size)))
            }
            "put" -> {
                val data = Base64.getDecoder().decode(text("data"))
                val all = received.getOrDefault(text("digest"), ByteArray(0)) + data
                received[text("digest")] = all
                plain("""{"size":${all.size}}""")
            }
            "change" -> {
                if (preparingOnChange) return refuse(503, "preparing")
                (input["reading"] as? JsonObject)?.let { reading ->
                    if (input.keys != setOf("id", "request", "base", "reading") || text("base") != made(text("id"))?.text) return refuse(409, "conflict")
                    val new = MacShare.format.decodeFromString<MacShare.Reading>(reading.toString())
                    readings[text("id")] = new
                    states[text("id")] = (states[text("id")] ?: MacShare.State()).copy(reading = new)
                    return plain("""{"outcome":"written"}""")
                }
                val change = MacShare.format.decodeFromString<MacShare.Change>(message.body)
                changes += change
                if (!change.isTrash) episodeReply?.let { return reply(it) }
                val present = made(change.id)
                if (keepsBoth && present != null && present.text != change.base) {
                    if (!change.isTrash) beside += change.body
                    return plain("""{"outcome":"${if (change.isTrash) "passed" else "copied"}"}""")
                }
                if (keepsBoth && !change.isTrash) gone -= change.id
                if (change.isTrash) articles.remove(change.id) else articles[change.id] = Article(change.body, change.title)
                if (loseNextChangeReply) {
                    loseNextChangeReply = false
                    throw ReadingProblem(Kind.LOST)
                }
                plain("""{"outcome":"written"}""")
            }
            "note" -> {
                val note = MacShare.format.decodeFromString<MacShare.Note>(message.body)
                notes += note
                reply(onNote?.invoke(note) ?: MacShare.Noted())
            }
            "feeds" -> feeds?.let { all ->
                val change = MacShare.format.decodeFromString<MacShare.FeedChange>(message.body)
                if (change != MacShare.FeedChange()) feedChanges += change
                for (addresses in change.remove) {
                    val keys = addresses.map(FeedKey::of).toSet()
                    feedsGone += addresses
                    all.removeAll { one -> one.addresses.any { FeedKey.of(it) in keys } }
                }
                for (choice in change.shorts.orEmpty()) {
                    val keys = choice.addresses.map(FeedKey::of).toSet()
                    for ((index, row) in all.withIndex()) if (row.addresses.any { FeedKey.of(it) in keys })
                        all[index] = row.copy(skipsShorts = choice.skips, shortsChosen = true)
                }
                if (!refusesFeeds) all += change.add
                reply(MacShare.Feeds(all.toList(), feedsGone.toList(), 1))
            } ?: refuse(404, "unknown_operation")
            "research" -> studies?.let { all ->
                reply(MacShare.Studies(all.map { (id, lines) ->
                    MacShare.Study(id, ResearchLog.lines(lines.joinToString("\n").toByteArray()).associate { it.id to ResearchLog.mark(it.data) }, texts[id]?.keys?.sorted().orEmpty())
                }))
            } ?: refuse(404, "unknown_operation")
            "research_get" -> {
                val id = text("id")
                maybe("text")?.let { digest -> return reply(MacShare.StudyPart(text = texts[id]?.get(digest)?.let { Base64.getEncoder().encodeToString(it) })) }
                val wanted = input.getValue("lines").jsonArray.map { it.jsonPrimitive.content }.toSet()
                reply(MacShare.StudyPart(studies!![id].orEmpty().filter { ResearchLog.id(it.toByteArray()) in wanted }))
            }
            "research_put" -> {
                val id = text("id")
                val words = maybe("text")
                if (words != null) Base64.getDecoder().decode(words).let { texts.getOrPut(id) { mutableMapOf() }[fingerprint(it)] = it }
                else {
                    val lines = studies!!.getOrPut(id) { mutableListOf() }
                    val had = lines.mapTo(HashSet()) { ResearchLog.id(it.toByteArray()) }
                    lines += input.getValue("lines").jsonArray.map { it.jsonPrimitive.content }.filter { ResearchLog.id(it.toByteArray()) !in had }
                }
                reply(MacShare.StudyPart())
            }
            else -> refuse(404, "unknown_operation")
        }
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class MacSyncTest {
    private val root = Files.createTempDirectory("mac-sync").toFile()
    private val mac = FakeMac()
    private var time = NOW

    @After fun clean() { root.deleteRecursively() }

    private fun TestScope.phone(paired: Boolean = true, service: MemoryStore = MemoryStore()): MobileSession {
        val here = StandardTestDispatcher(testScheduler)
        val saved = SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "phone")
        val session = MobileSession(service, mac, backgroundScope, here, File(root, "Reading"),
                                    Standalone(LocalLibrary(File(root, "Local"), here) { time }, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() }),
                                    MemoryStore(saved.takeIf { paired })) { time }
        session.openLibrary()
        return session
    }

    private fun TestScope.sync(session: MobileSession) {
        var done = false
        launch { session.mac!!.run(); done = true }
        until("synced") { done }
    }

    private val MobileSession.store get() = openLibrary()!!.store
    private fun key(id: String) = ShelfItem.Key(ResourceKind.DOC, id)

    @Test fun droppedReplacesOnlyTheMacListEvenWithoutNewRows() = runTest {
        val session = phone()
        val library = session.library!!
        val own = fingerprint("本机图".toByteArray())
        val data = "合成图".toByteArray()
        val digest = fingerprint(data)
        library.removedPictures.add(own)
        mac.articles["mac-a"] = FakeMac.Article("![[a.png]]").also { it.files["a.png"] = data }
        mac.dropped = listOf(digest)
        sync(session)
        assertEquals(setOf(own, digest), library.removedPictures.known())
        assertTrue(data.contentEquals(library.file("mac-a", "a.png")))
        mac.dropped = null
        sync(session)
        assertEquals(setOf(own, digest), library.removedPictures.known())
        val other = fingerprint("另一张".toByteArray())
        mac.dropped = listOf(other)
        sync(session)
        assertEquals(setOf(own, other), library.removedPictures.known())
        mac.dropped = emptyList()
        sync(session)
        assertEquals(setOf(own), library.removedPictures.known())
    }

    @Test fun downloadOnlySkipsUploadsDeletionsAndResearch() = runTest {
        val session = phone()
        mac.articles["mac-a"] = FakeMac.Article("keep")
        sync(session)
        mac.downloadOnly = true
        session.mac!!.setSyncsFeeds(true)
        mac.articles.clear()
        mac.gone += "mac-a"
        mac.articles["mac-b"] = FakeMac.Article("receive")
        session.library!!.collect(Clip("phone", text = "local only"))
        mac.asked.clear()
        repeat(2) { sync(session) }
        assertTrue(session.library!!.entry("mac-a")?.archived == false)
        assertTrue(session.library!!.entry("mac-b") != null)
        assertEquals(2, mac.asked.count { it == "download_done" })
        assertTrue(mac.asked.none { it in listOf("research", "change", "put", "note", "feeds") })
    }

    @Test fun aLibraryArrivesWithItsMarksAndIsAskedForOnlyOnce() = runTest {
        val picture = "一张合成的图片".toByteArray()
        mac.articles["mac-a"] = FakeMac.Article("一段重要的话。\n\n又一次提到。").also { it.files["图.png"] = picture }
        mac.articles["mac-b"] = FakeMac.Article("另一篇。")
        mac.states["mac-a"] = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true)
        mac.preparing = 2
        val session = phone()
        sync(session)
        val state = session.mac!!.state.value
        assertEquals(null, state.problem)
        assertEquals("合成 Mac", state.name)
        val library = session.library!!
        assertEquals("mac", library.entry("mac-a")!!.origin)
        assertEquals("一段重要的话。\n\n又一次提到。", library.whole("mac-a")!!.body)
        assertTrue(library.file("mac-a", "图.png")!!.contentEquals(picture))
        val record = session.store.record(key("mac-a"))
        assertEquals(listOf("重要"), record.highlights.map { it.quote })
        assertEquals(listOf("批注"), record.highlights.map { it.note })
        assertEquals("想法", record.reflection)
        assertEquals(listOf("标签"), record.tags)
        assertEquals(true, record.starred?.value)
        mac.asked.clear()
        sync(session)
        assertEquals(listOf("pair_status", "library", "research"), mac.asked)
        assertTrue(mac.changes.isEmpty() && mac.notes.isEmpty())
    }

    @Test fun clearingThisPhoneOnlyPreservesMacNotesAndFlagsAcrossRestart() = runTest {
        val session = phone()
        for (id in listOf("mac-a", "mac-b")) {
            mac.articles[id] = FakeMac.Article("这里很重要。", id)
            mac.states[id] = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true, later = true)
        }
        sync(session)
        val local = session.openLibrary()!!
        val text = local.exportNotes()
        assertTrue(text.contains("# mac-a") && text.contains("# mac-b") && text.contains("批注"))
        assertEquals(null, local.clearLocalReading())
        assertEquals(0, local.store.noted)
        val after = phone()
        assertEquals(0, after.store.noted)
        assertEquals(true, after.store.record(key("mac-a")).starred?.value)
        repeat(2) { sync(after) }
        assertTrue(mac.notes.isEmpty())
        assertEquals(2, after.store.noted)
    }

    @Test fun failedClearPreservesNotesOnDiskAndInMemory() = runTest {
        val session = phone()
        val local = session.openLibrary()!!
        val key = key("mac-x")
        local.store.change(key) { it.copy(reflection = "保留") }
        local.store.flush()
        val blocked = File(session.library!!.notes, "." + local.store.identity.file + ".new")
        assertTrue(blocked.mkdirs())
        File(blocked, "keep").writeText("busy")
        assertTrue(local.clearLocalReading() != null)
        assertEquals("保留", local.store.record(key).reflection)
        assertEquals("保留", phone().store.record(key).reflection)
    }

    @Test fun damagedLedgerIsKeptAndNeverInterpretedAsAnEmptyLibrary() = runTest {
        val file = File(root, "Local/Mac/pairs.json")
        file.parentFile.mkdirs()
        file.writeText("{")
        val session = phone()
        sync(session)
        assertEquals("{", file.readText())
        assertTrue(mac.asked.isEmpty())
        assertTrue(session.mac!!.state.value.problem != null)
        assertEquals(null, session.mac!!.state.value.last)
    }

    @Test fun pairingAgainLaysADamagedLedgerAsideAndNothingIsLost() = runTest {
        for (id in listOf("mac-a", "mac-b")) {
            mac.articles[id] = FakeMac.Article("这里很重要。", id)
            mac.states[id] = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true)
        }
        sync(phone())
        val file = File(root, "Local/Mac/pairs.json")
        file.writeText("{")
        val session = phone()
        val transfer = session.mac!!
        sync(session)
        assertTrue("重新扫码" in transfer.state.value.problem!!)
        assertTrue(transfer.adopt(SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "again")))
        mac.changes.clear(); mac.notes.clear()
        repeat(2) { sync(session) }
        assertEquals(null, transfer.state.value.problem)
        assertTrue(transfer.state.value.last != null)
        assertEquals(listOf("{"), file.parentFile.listFiles()!!.filter { it.name.startsWith("pairs-damaged") }.map { it.readText() })
        // Neither side threw anything away, and no mark was taken back on the Mac.
        assertTrue(mac.changes.isEmpty())
        for (id in listOf("mac-a", "mac-b")) {
            assertEquals(false, session.library!!.entry(id)!!.archived)
            assertEquals(listOf("重要"), session.store.record(key(id)).highlights.map { it.quote })
        }
        assertTrue(mac.notes.none { it.toString().contains("remove") && it.toString().contains("t:1") })
    }

    @Test fun anotherKindReachesThePhoneAlsoWhenTheTextIsTheSame() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("正文。")
        val session = phone()
        sync(session)
        val before = session.library!!.entry("mac-a")!!
        mac.articles.getValue("mac-a").role = "overview"
        sync(session)
        assertEquals(before.copy(role = "overview"), session.library!!.entry("mac-a"))
        assertTrue(mac.changes.isEmpty())
    }

    @Test fun pairingAgainKeepsTheRoomForLargeFiles() = runTest {
        val file = File(root, "Local/Mac/pairs.json")
        file.parentFile.mkdirs()
        file.writeText("{")
        val transfer = phone().mac!!
        transfer.takesLarge = true
        assertTrue(transfer.adopt(SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "again")))
        assertTrue(transfer.takesLarge)
    }

    @Test fun pairingAgainLeavesTheLedgerOfANewerSpark() = runTest {
        val file = File(root, "Local/Mac/pairs.json")
        file.parentFile.mkdirs()
        file.writeText("""{"version":2,"pairs":[]}""")
        val session = phone()
        assertTrue(session.mac!!.adopt(SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32)), "again")))
        sync(session)
        assertEquals("""{"version":2,"pairs":[]}""", file.readText())
        assertTrue(mac.asked.none { it == "library" })
    }

    @Test fun anOldTextWithoutItsRecordNeverTakesThePlaceOfTheNewOneOnTheMac() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("旧的正文。")
        sync(phone())
        File(root, "Local/Mac/pairs.json").delete()
        // Another device got the new text meanwhile, so the Mac knows it as the present one.
        mac.articles["mac-a"] = FakeMac.Article("新的正文。")
        mac.known["mac-a"] = MacShare.Known(LocalLibrary.digest("合成文章", "新的正文。"), LocalLibrary.fileDigest(emptyList()), true)
        val session = phone()
        repeat(2) { sync(session) }
        assertTrue(mac.changes.isEmpty())
        assertEquals("新的正文。", mac.articles.getValue("mac-a").body)
        assertEquals("旧的正文。", session.library!!.whole("mac-a")!!.body)
        assertEquals(listOf("mac-a"), session.mac!!.state.value.held.map { it.id })
    }

    @Test fun leavingWhileTheMacPreparesClearsProgressAndAllowsAnImmediateRetry() = runTest {
        mac.preparing = 1
        val session = phone()
        val transfer = session.mac!!
        transfer.resume()
        until("waiting") { transfer.state.value.isWaiting }
        transfer.rest()
        until("stopped") { !transfer.state.value.isWorking && !transfer.state.value.isWaiting }
        assertEquals(null, transfer.state.value.last)
        sync(session)
        assertEquals(time, transfer.state.value.last)
    }

    @Test fun localMarkMustBeSavedBeforeItIsAcknowledgedOnTheMac() = runTest {
        val session = phone()
        val id = "mac-out"
        mac.articles[id] = FakeMac.Article("正文。")
        sync(session)
        val first = session.mac!!.state.value.last
        time += 60
        val store = session.store
        val blocked = File(session.library!!.notes, "." + store.identity.file + ".new")
        assertTrue(blocked.mkdirs())
        File(blocked, "keep").writeText("busy")
        store.change(key(id)) { it.copy(starred = LocalFlag(true), later = LocalFlag(true), reflection = "不能丢") }
        sync(session)
        assertTrue(mac.notes.isEmpty())
        assertTrue(session.mac!!.state.value.problem != null)
        assertEquals(first, session.mac!!.state.value.last)
        assertTrue(blocked.deleteRecursively())
        sync(session)
        assertEquals("不能丢", mac.notes.single().reflection!!.new)
        val after = phone()
        sync(after)
        assertEquals(1, mac.notes.size)
        assertEquals("不能丢", after.store.record(key(id)).reflection)
    }

    @Test fun aMacPreparingDuringUploadDoesNotCountAsACompletedRound() = runTest {
        val session = phone()
        val id = session.library!!.collect(Clip("手机文章", text = "还没传到 Mac。"))
        mac.preparingOnChange = true
        sync(session)
        assertEquals(null, session.mac!!.state.value.last)
        assertTrue(session.mac!!.state.value.problem != null)
        assertTrue(mac.changes.isEmpty())
        mac.preparingOnChange = false
        val after = phone()
        repeat(2) { sync(after) }
        assertEquals(id, mac.changes.single().id)
        assertEquals(null, after.mac!!.state.value.problem)
        assertEquals(time, after.mac!!.state.value.last)
    }

    @Test fun missingStateDelaysOnlyItsOwnChangesUntilTheNextRound() = runTest {
        val session = phone()
        val id = "mac-late"
        mac.articles[id] = FakeMac.Article("一段正文。")
        mac.articles["mac-ready"] = FakeMac.Article("另一篇正文。")
        sync(session)
        val last = session.mac!!.state.value.last
        time += 60
        mac.states[id] = MacShare.State(starred = true)
        mac.missingState = id
        for (article in mac.articles.keys) session.store.change(key(article)) { it.copy(reflection = "想法") }
        sync(session)
        assertEquals(listOf("mac-ready"), mac.notes.map { it.id })
        assertEquals(last, session.mac!!.state.value.last)
        assertTrue(session.mac!!.state.value.problem != null)
        mac.missingState = null
        sync(session)
        assertEquals(listOf("mac-ready", id), mac.notes.map { it.id })
        assertEquals(true, session.store.record(key(id)).starred?.value)
        assertEquals(time, session.mac!!.state.value.last)
    }

    @Test fun failedReadingWriteDoesNotTurnMissingNotesIntoMacDeletions() = runTest {
        val session = phone()
        val id = "mac-disk"
        val store = session.store
        mac.articles[id] = FakeMac.Article("一段重要的话。")
        mac.states[id] = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true, later = true)
        // Prevent the atomic rename without disturbing the library or the Mac ledger.
        assertTrue(store.isReadable())
        val blocked = File(session.library!!.notes, store.identity.file)
        assertTrue(blocked.mkdirs())
        sync(session)
        assertTrue(store.problem.value != null)
        assertTrue(session.mac!!.state.value.problem != null)
        assertEquals(null, session.mac!!.state.value.last)
        assertTrue(blocked.delete())
        val after = phone()
        repeat(2) { sync(after) }
        val kept = after.store.record(key(id))
        assertTrue(mac.notes.isEmpty())
        assertEquals("批注", kept.highlights.single().note)
        assertEquals("想法", kept.reflection)
        assertEquals(listOf("标签"), kept.tags)
        assertEquals(listOf(true, true), listOf(kept.starred?.value, kept.later?.value))
    }

    @Test fun nonemptyPhoneRetriesAnUnacknowledgedUploadWithTheSameRequest() = runTest {
        val session = phone()
        val own = session.library!!.collect(Clip("本机", text = "手机原文。"))
        mac.articles["mac-a"] = FakeMac.Article("另一篇。")
        mac.states["mac-a"] = MacShare.State(starred = true, later = true)
        mac.loseNextChangeReply = true
        sync(session)
        assertTrue(session.mac!!.state.value.isAway)
        assertEquals(null, session.mac!!.state.value.last)
        val after = phone()
        repeat(3) { sync(after) }
        assertEquals(2, mac.changes.size)
        assertEquals(1, mac.changes.map { it.request }.distinct().size)
        assertEquals(setOf(own, "mac-a"), mac.articles.keys)
        assertEquals(listOf(own, "mac-a").sorted(), after.library!!.all().map { it.id }.sorted())
        assertTrue(mac.notes.isEmpty())
        assertEquals(true, after.store.record(key("mac-a")).later?.value)
        assertEquals(true, after.store.record(key("mac-a")).starred?.value)
    }

    /** An empty phone, with a Mac that once filled another one by cable. Spark ends before it noted what had arrived. */
    @Test fun aSuddenEndOfTheFirstSyncTakesNothingFromTheMac() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("一段重要的话。")
        val state = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true, later = true)
        mac.states["mac-a"] = state.copy(first = MacShare.First(mapOf("t:1" to "批注"), "想法", listOf("标签"), starred = true, later = true))
        val whole = phone().let { first -> sync(first); first.library!!.digests("mac-a")!! }
        for (known in listOf(null, whole)) {
            // As it was on the disk between the article and the next note about it, before its marks were there.
            val before = phone()
            assertTrue(before.mac!!.contents.beganEmpty)
            before.mac!!.contents.pairs.clear()
            before.mac!!.contents.stamp = null
            before.mac!!.save()
            before.store.change(key("mac-a")) { it.copy(highlights = emptyList(), reflection = "", starred = null, later = null).tagging { with(emptyList()) } }
            before.store.flush()
            if (known != null) mac.known["mac-a"] = known
            val after = phone()
            assertTrue(after.store.record(key("mac-a")).highlights.isEmpty())
            sync(after)
            sync(after)
            assertTrue(mac.changes.isEmpty() && mac.notes.isEmpty())
            val record = after.store.record(key("mac-a"))
            assertEquals(listOf("重要" to "批注"), record.highlights.map { it.quote to it.note })
            assertEquals("想法", record.reflection)
            assertEquals(listOf("标签"), record.tags)
            assertEquals(listOf(true, true), listOf(record.starred?.value, record.later?.value))
        }
    }

    @Test fun whatAModelMadeOfTheMacsArticlesStaysMarkedAsTheMacs() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("Mac 上的合成文章。")
        val session = phone()
        sync(session)
        val library = session.library!!
        assertEquals("mac", library.report("r-1", "合成报告", "正文", "", "m", listOf("mac-a"), emptySet()).origin)
        assertEquals("several", library.report("r-2", "合成报告", "正文", "", "m", listOf("mac-a"), setOf("team")).origin)
        assertEquals("several", library.append(listOf(DiscussPrompt.Turn("问", "答")), "mac-a", setOf("team"))!!.origin)
    }

    @Test fun anArticleTooLargeForTheMacDoesNotHoldBackTheOthers() = runTest {
        val session = phone()
        val library = session.library!!
        val large = library.collect(Clip("很长的合成文章", text = "长".repeat(1_100_000)))
        time += 1
        val small = library.collect(Clip("短的", text = "短。"))
        sync(session)
        assertEquals(listOf(small), mac.changes.map { it.id })
        assertEquals(listOf(large), session.mac!!.state.value.unsent.map { it.id })
        assertEquals(null, session.mac!!.state.value.problem)
    }

    @Test fun whatAServiceHasStaysAwayFromTheMacAlsoWhenTheServiceIsNotThere() = runTest {
        val session = phone()
        val library = session.library!!
        val there = library.collect(Clip("服务上有的", text = "甲。"))
        time += 1
        val new = library.collect(Clip("新收的", text = "乙。"))
        File(root, "Local/Sync").mkdirs()
        File(root, "Local/Sync/someone.json").writeText("""{"pairs":{"$there":{}}}""")
        sync(session)
        assertEquals(listOf(new), mac.changes.map { it.id })
    }

    @Test fun anArticleRestoredAfterTheMacDeletedItGoesBackAndCanBeDeletedAgain() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("合成的一篇。")
        val session = phone()
        sync(session)
        val library = session.library!!
        val kept = mac.articles.remove("mac-a")!!
        mac.gone += "mac-a"
        sync(session)
        assertEquals(true, library.entry("mac-a")!!.archived)
        mac.gone.clear()
        library.setArchived("mac-a", false)
        sync(session)
        assertEquals(listOf("mac-a"), mac.changes.map { it.id })
        assertEquals(kept.body, mac.articles["mac-a"]!!.body)
        sync(session)
        library.setArchived("mac-a", true)
        sync(session)
        assertEquals(true, mac.changes.last().isTrash)
    }

    @Test fun marksStayOnAnArticleThatIsRestoredAfterTheMacDeletedIt() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("合成的一段重要的话。")
        mac.states["mac-a"] = MacShare.State(listOf(MacShare.Mark("t:1", "重要", 0, 1, "批注")), "想法", listOf("标签"), starred = true)
        val session = phone()
        sync(session)
        val library = session.library!!
        val kept = mac.articles.remove("mac-a")!!
        mac.states.remove("mac-a")
        mac.gone += "mac-a"
        sync(session)
        mac.gone.clear()
        library.setArchived("mac-a", false)
        sync(session)
        sync(session)
        val record = session.store.record(key("mac-a"))
        assertEquals(listOf("批注"), record.highlights.map { it.note })
        assertEquals("想法", record.reflection)
        assertEquals(listOf("标签"), record.tags)
        assertEquals(true, record.starred?.value)
        assertEquals(listOf("重要"), mac.notes.last().added.map { it.quote })
    }

    @Test fun aLinkToAMacWithoutACertificateIsRefused() {
        fun link(more: String) = "spark2://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(
            """{"spark":1,"service":"personal","at":["https://synthetic.example:443"],"code":"${"a".repeat(43)}"$more}""".toByteArray())
        assertEquals(ServiceMode.PERSONAL, PairingLink.parse(link(""","cert":"${"0f".repeat(32)}"""")).service)
        assertThrows(LinkProblem::class.java) { PairingLink.parse(link("")) }
    }

    @Test fun pictureUndoDelaysBothChangesAndNewArticlesForTheMac() = runTest {
        val body = "前文。\n\n[![](attachments/a.png)](next)\n\n后文。\n\n![](attachments/b.png)"
        val kept = byteArrayOf(3, 4)
        mac.articles["mac-a"] = FakeMac.Article(body, files = linkedMapOf("a.png" to byteArrayOf(1), "b.png" to kept))
        mac.keepsBoth = true
        val session = phone()
        sync(session)
        val library = session.library!!
        val own = library.collect(Clip("合成新文章", text = "一段。\n\n![](c.png)"))
        library.removePicture("mac-a", "attachments/a.png")!!
        library.removePicture(own, "c.png")!!
        sync(session)
        assertTrue(mac.changes.isEmpty())
        library.letGo("mac-a")
        library.letGo(own)
        sync(session)
        val change = mac.changes.single { it.id == "mac-a" }
        assertTrue(change.base.isNotEmpty() && mac.beside.isEmpty())
        assertEquals("合成文章", change.title)
        assertEquals("前文。\n\n后文。\n\n![](attachments/b.png)", change.body)
        assertEquals(body.take(20), change.summary)
        val file = change.files.single()
        assertEquals("b.png", file.name)
        assertEquals(fingerprint(kept), file.digest)
        assertTrue(kept.contentEquals(mac.received.getValue(file.digest)))
        val created = mac.changes.single { it.id == own }
        assertEquals("", created.base)
        assertEquals("一段。\n", created.body)
    }

    private suspend fun MobileSession.markedEpisode(): String {
        val feed = Feed("F", "合成节目", "播客", address = "https://feed.invalid/list", added = time, start = 0)
        val item = FeedItem("手机标题", text = "这是一段可以划线的话。", video = "aaaaaaaaaaa", audio = "https://audio.invalid/one")
        val id = library!!.take(item, feed, time)!!
        val mark = Highlight("11111111-aaaa-bbbb-cccc-222222222222", ReadingSection.BODY, 0, 0, 2,
                             PassageSeal.of(item.text.points(), 2, 6), "一段可以", "记下", time, time)
        openLibrary()!!.store.change(key(id)) { it.copy(starred = LocalFlag(true), highlights = listOf(mark), read = LocalFlag(true)) }
        this@MacSyncTest.mac.articles["mac-a"] = FakeMac.Article(item.text)
        return id
    }

    @Test fun anEpisodeWaitsForItsMarksAcrossRestartAndOnlyTrashesThePhoneCopy() = runTest {
        val first = phone()
        val id = first.markedEpisode()
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        mac.onNote = { throw ReadingProblem(Kind.LOST) }
        sync(first)
        assertEquals(false, first.library!!.entry(id)!!.archived)
        val change = mac.changes.single()
        assertEquals("aaaaaaaaaaa", change.video)
        assertEquals("https://audio.invalid/one", change.audio)
        val sent = mac.notes.single()
        assertEquals(id, sent.id)
        assertEquals(true, sent.starred)
        assertEquals("记下", sent.added.single().note)

        mac.onNote = null
        val after = phone()
        sync(after)
        assertEquals(listOf(sent.request, sent.request), mac.notes.map { it.request })
        val library = after.library!!
        assertEquals(id, library.trash().single().id)
        assertEquals(true, after.store.record(key("mac-a")).read?.value)
        sync(after)
        library.setArchived(id, false)
        sync(after)
        assertEquals(false, library.entry(id)!!.archived)
        assertEquals("记下", after.store.record(key(id)).highlights.single().note)
        assertEquals(1, mac.changes.size)
        assertEquals(setOf("mac-a"), mac.articles.keys)
    }

    @Test fun aMissedMarkKeepsTheEpisode() = runTest {
        val session = phone()
        val id = session.markedEpisode()
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        mac.onNote = { MacShare.Noted(listOf(it.added.single().key)) }
        repeat(2) { sync(session) }
        assertEquals(false, session.library!!.entry(id)!!.archived)
        assertEquals(1, mac.notes.size)
        assertEquals(1, mac.changes.size)
        assertEquals(id, session.mac!!.state.value.unsent.single().id)
    }

    @Test fun aShorterEpisodeOnTheMacKeepsThePhoneCopy() = runTest {
        val session = phone()
        val id = session.markedEpisode()
        mac.episodeReply = MacShare.Done("passed", "mac-a", false)
        repeat(2) { sync(session) }
        assertEquals(false, session.library!!.entry(id)!!.archived)
        assertTrue(mac.notes.isEmpty())
        assertEquals(1, mac.changes.size)
    }

    @Test fun anEpisodeSavedAsANewArticleStaysOnThePhone() = runTest {
        val session = phone()
        val original = session.markedEpisode()
        val library = session.library!!
        val copy = library.duplicate(original, "另存的节目", "自己写的正文")
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        repeat(2) { sync(session) }
        assertTrue(mac.changes.any { it.id == copy })
        assertEquals(false, library.entry(copy)!!.archived)
        assertEquals(true, library.entry(original)!!.archived)
    }

    @Test fun aSharedEpisodeKeepsRemarksAndSharedTextButHandsOverABareLink() = runTest {
        val session = phone()
        val library = session.library!!
        val remark = library.collect(Clip("附言", "https://example.invalid/a", remark = "自己的附言"))
        val shared = library.collect(Clip("分享", "https://example.invalid/b", text = "分享时写的话"))
        val bare = library.collect(Clip("链接", "https://example.invalid/c"))
        library.missed(remark, "离线")
        library.missed(bare, "离线")
        library.finish(bare, "整理摘要", "摘要", "合成模型")
        mac.articles["mac-a"] = FakeMac.Article("节目正文")
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        repeat(2) { sync(session) }
        assertEquals(setOf(remark, shared, bare), mac.changes.map { it.id }.toSet())
        assertEquals(false, library.entry(remark)!!.archived)
        assertEquals(false, library.entry(shared)!!.archived)
        assertEquals(true, library.entry(bare)!!.archived)
    }

    @Test fun handoffKeepsMacProgressAndNewerReadingTimes() = runTest {
        val session = phone()
        val id = session.markedEpisode()
        val same = key("mac-a")
        session.store.change(same) {
            it.copy(read = LocalFlag(true), moved = time, part = 0.8f, stayed = time,
                    personalReading = MacShare.Reading(0.2, (time - 2) * 1000))
        }
        val reading = MacShare.Reading(0.5, (time - 1) * 1000)
        session.store.change(key(id)) { it.copy(read = null, moved = time - 1, part = 0.5f, personalReading = reading) }
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        sync(session)
        val merged = session.store.record(same)
        assertEquals(true, merged.read?.value)
        assertEquals(time, merged.moved)
        assertEquals(time, merged.stayed)
        assertEquals(0.8f, merged.part)
        assertEquals(MacShare.Reading(0.2, (time - 2) * 1000), merged.personalReading)
        assertEquals(false, merged.pendingReading)
    }

    @Test fun anInterruptedHandoffRetriesWithTheCurrentReadingRecord() = runTest {
        val first = phone()
        val id = first.markedEpisode()
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        mac.onNote = { throw ReadingProblem(Kind.LOST) }
        sync(first)
        first.store.change(key(id)) { it.copy(moved = time, part = 0.4f) }
        first.store.flush()
        val after = phone()
        mac.onNote = {
            after.store.change(key(id)) { it.copy(reflection = "发送时新写的想法") }
            MacShare.Noted()
        }
        sync(after)
        val library = after.library!!
        assertEquals(false, library.entry(id)!!.archived)
        assertEquals(2, mac.notes.size)
        val macPart = after.store.record(key("mac-a")).part
        mac.onNote = null
        sync(after)
        assertEquals("发送时新写的想法", mac.notes.last().reflection?.new)
        assertTrue(mac.notes.last().added.isEmpty())
        assertEquals(time, after.store.record(key("mac-a")).moved)
        assertEquals(macPart, after.store.record(key("mac-a")).part)
        assertEquals(true, library.entry(id)!!.archived)
        assertEquals(1, mac.changes.size)
    }

    @Test fun anOlderMacPassingOnAnEpisodeDoesNotStartAHandoff() = runTest {
        val session = phone()
        val id = session.markedEpisode()
        mac.episodeReply = MacShare.Done("passed")
        sync(session)
        assertEquals(id, session.mac!!.state.value.unsent.single().id)
        sync(session)
        assertEquals(false, session.library!!.entry(id)!!.archived)
        assertTrue(mac.notes.isEmpty())
        assertEquals(1, mac.changes.size)
    }

    @Test fun anEditDuringTheNoteKeepsThePhoneCopy() = runTest {
        val session = phone()
        val id = session.markedEpisode()
        val library = session.library!!
        mac.episodeReply = MacShare.Done("passed", "mac-a", true)
        mac.onNote = {
            library.save(id, 1, "改过的标题", "新写的内容")
            MacShare.Noted()
        }
        sync(session)
        assertEquals("改过的标题", library.entry(id)!!.title)
        assertEquals(false, library.entry(id)!!.archived)
    }

    @Test fun whatIsDoneOnThePhoneGoesToTheMac() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("这是一段可以划线的话。")
        val session = phone()
        sync(session)
        val library = session.library!!
        val own = library.collect(Clip("手机上收的", text = "手机上的正文。", files = listOf(NamedFile("a.txt", "附件".toByteArray()))))
        session.store.change(key("mac-a")) {
            val words = "这是一段可以划线的话。".points()
            it.copy(highlights = listOf(Highlight("11111111-aaaa-bbbb-cccc-222222222222", ReadingSection.BODY, 0, 0, 2, PassageSeal.of(words, 2, 6), "一段可以", "记下", time, time)), reflection = "手机的想法")
        }
        sync(session)
        val created = mac.changes.single { it.id == own }
        assertEquals("", created.base)
        assertTrue(created.body.startsWith("手机上的正文。"))
        assertEquals("附件", mac.received.values.single().decodeToString())
        assertEquals("mac", library.entry(own)!!.origin)
        val note = mac.notes.single { it.id == "mac-a" }
        assertEquals("m:phone-11111111-AAAA-BBBB-CCCC-222222222222", note.added.single().key)
        assertEquals("这是", note.added.single().before)
        assertEquals("划线的话。", note.added.single().after)
        assertEquals("手机的想法", note.reflection!!.new)

        // An edit goes with the token of the text that it was made from, and throwing away says so.
        sync(session)
        val entry = library.entry("mac-a")!!
        library.save("mac-a", entry.rev, entry.title, "手机上改过的话。")
        sync(session)
        assertTrue(mac.changes.last().let { it.id == "mac-a" && it.base.isNotEmpty() && it.body == "手机上改过的话。" })
        sync(session)
        library.setArchived(own, true)
        sync(session)
        assertTrue(mac.changes.last().let { it.id == own && it.isTrash })
    }

    @Test fun howFarAPersonReadGoesBothWays() = runTest {
        mac.supportsReading = true
        mac.articles["mac-a"] = FakeMac.Article("一。\n\n二。\n\n三。\n\n四。")
        mac.states["mac-a"] = MacShare.State(reading = MacShare.Reading(0.75, 1000))
        val session = phone()
        sync(session)
        fun page() = session.openLibrary()!!.page(ShelfItem(ResourceKind.DOC, "mac-a", "", 0, 0))
        val page = page()
        launch { page.open() }
        until("open") { page.state.value.document != null }
        assertEquals(2, page.place(ReadingSection.BODY))
        // Only the place of this phone counts once somebody read on here.
        page.keepPlace(ReadingSection.BODY, 1)
        val own = session.store.record(key("mac-a")).personalReading!!
        assertEquals(0.5, own.fraction, 0.0)
        repeat(2) { sync(session) }
        assertEquals(own, mac.readings["mac-a"])
        assertEquals(false, session.store.record(key("mac-a")).pendingReading)
        mac.states["mac-a"] = MacShare.State(reading = MacShare.Reading(0.25, own.updated + 100))
        sync(session)
        assertEquals(0.25f, session.store.record(key("mac-a")).part)
    }

    @Test fun bothSidesChangedTheTextAndThePhoneKeepsIts() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("原来的。")
        val session = phone()
        sync(session)
        val library = session.library!!
        mac.down = true
        library.save("mac-a", library.entry("mac-a")!!.rev, "合成文章", "手机改的。")
        mac.down = false
        mac.articles["mac-a"]!!.body = "Mac 改的。"
        sync(session)
        assertEquals("手机改的。", library.whole("mac-a")!!.body)
    }

    @Test fun anAwayMacIsNoProblemAndARemovedPhoneKeepsItsArticles() = runTest {
        mac.articles["mac-a"] = FakeMac.Article("正文。")
        val session = phone()
        sync(session)
        mac.down = true
        sync(session)
        assertTrue(session.mac!!.state.value.let { it.isAway && it.problem == null && it.isPaired })
        mac.down = false
        mac.ended = true
        sync(session)
        assertTrue(session.mac!!.state.value.let { !it.isPaired && it.problem != null })
        assertEquals("正文。", session.library!!.whole("mac-a")!!.body)
    }

    @Test fun pairingWithTheMacLeavesTheServiceAlone() = runTest {
        val service = MemoryStore()
        val session = phone(paired = false, service = service)
        val link = jsonOf(mapOf("spark" to 1, "service" to "personal", "at" to listOf("https://synthetic.local:18764"), "cert" to "0f".repeat(32), "code" to "c".repeat(43))).toString()
        mac.articles["mac-a"] = FakeMac.Article("正文。")
        session.open("spark2://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(link.toByteArray()))
        session.confirmPairing("合成手机", false)
        until("synced") { session.mac!!.state.value.last != null }
        assertEquals(null, service.device)
        assertEquals(null, session.connection.value)
        assertEquals("正文。", session.library!!.whole("mac-a")!!.body)
    }

    @Test fun unreachableMacStopsWaitingWhenPairingExpires() = runTest {
        mac.awaitingApproval = true
        val session = phone(paired = false)
        val route = ServiceRoute(listOf("https://synthetic.local:18764"), "0f".repeat(32))
        val link = jsonOf(mapOf("spark" to 1, "service" to "personal", "at" to route.addresses,
            "cert" to route.certificate, "code" to "c".repeat(43))).toString()
        session.open("spark2://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(link.toByteArray()))
        session.confirmPairing("合成手机", false)
        until("waiting for Mac approval") { session.pairing.value is MobileSession.Pairing.Waiting }
        mac.down = true
        time = 4_000_000_000L
        until("pairing expires") { session.pairing.value is MobileSession.Pairing.Failed }
        assertTrue((session.pairing.value as MobileSession.Pairing.Failed).message.contains("超过五分钟"))
        assertTrue(!session.mac!!.isPaired)
    }

    // Research

    /** A project as a Mac has it, made by the same rules. */
    private suspend fun macProject(): Triple<PhoneResearch, String, MutableList<String>> {
        val there = PhoneResearch(File(root, "MacSide")) { time }
        fun fields(value: Map<String, Any?>) = jsonOf(value) as JsonObject
        val made = there.answer("investment_create", fields(mapOf("request" to "r-1", "kind" to "security", "data" to mapOf("name" to "合成项目", "timezone" to "Asia/Shanghai"))))
        val id = json.parseToJsonElement(made.body).jsonObject.getValue("id").jsonPrimitive.content
        val wrote = there.answer("investment_write", fields(mapOf("id" to id, "request" to "r-2", "changes" to listOf(mapOf("type" to "thesis", "id" to "t1", "base" to 0,
            "data" to mapOf("statement" to "合成判断", "status" to "pending", "owner" to "local"))))))
        assertEquals(wrote.body, 200, wrote.status)
        return Triple(there, id, File(File(File(root, "MacSide"), id), "项目.jsonl").readLines().filter { it.isNotBlank() }.toMutableList())
    }

    private suspend fun revise(there: PhoneResearch, id: String, request: String, base: Int, status: String) {
        val answer = there.answer("investment_write", jsonOf(mapOf("id" to id, "request" to request, "changes" to listOf(mapOf("type" to "thesis", "id" to "t1", "base" to base,
            "data" to mapOf("statement" to "合成判断", "status" to status, "owner" to "local", "reason" to "理由"))))) as JsonObject)
        assertEquals(answer.body, 200, answer.status)
    }

    @Test fun projectsOfBothSidesAreKeptAlikeAndAChangeOfBothIsChosen() = runTest {
        val (there, id, lines) = macProject()
        mac.studies = mutableMapOf(id to lines)
        val session = phone()
        sync(session)
        val research = session.research!!
        val here = PhoneResearch.nameOfMac(id)
        val file = research.file(here)
        file.load()
        assertEquals("合成判断", file.state.value.record("thesis", "t1")!!.text("statement"))
        // Each side reviews it once, and neither knows of the other.
        assertEquals(null, file.review(file.state.value.record("thesis", "t1")!!, "supported", null, "手机的理由"))
        revise(there, id, "r-3", 1, "challenged")
        mac.studies!![id] = File(File(File(root, "MacSide"), id), "项目.jsonl").readLines().filter { it.isNotBlank() }.toMutableList()
        sync(session)
        assertEquals(4, mac.studies!![id]!!.size)
        file.load()
        val clash = file.state.value.clashes.single()
        assertEquals(2, clash.versions.size)
        assertEquals(null, file.settle(clash.versions[1], clash))
        assertTrue(file.state.value.clashes.isEmpty())
        sync(session)
        assertEquals(5, mac.studies!![id]!!.size)
        // A project made on the phone goes to the Mac under its own name.
        val made = research.create("手机项目", "security").id!!
        sync(session)
        assertTrue(made in mac.studies!!)
    }
}
