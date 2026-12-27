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
    class Article(var body: String, var title: String = "合成文章", val files: MutableMap<String, ByteArray> = linkedMapOf(), val link: String? = null)

    var library = "one"
    val gone = mutableListOf<String>()
    val articles = linkedMapOf<String, Article>()
    val states = mutableMapOf<String, MacShare.State>()
    val known = mutableMapOf<String, MacShare.Known>()
    var down = false
    var ended = false
    var preparing = 0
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
        MacShare.Article(id, fingerprint((new.known.content + new.known.files).toByteArray()).take(32), one.title, "剪藏", "", new.summary, one.body, files, created = new.created, updated = new.updated, published = one.link?.let { new.created }, link = one.link)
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
            "pair_status" -> plain("""{"id":"phone","state":"allowed","expires":4000000000,"service":"personal"}""")
            "pair_leave" -> plain("""{"revoked":true}""")
            "library" -> {
                if (preparing > 0) { preparing -= 1; return refuse(503, "preparing") }
                val rows = articles.keys.sorted().map { MacShare.Row(it, made(it)!!.text, token(states[it]), known[it]) }
                val stamp = fingerprint((rows.joinToString { it.id + it.text + it.state } + library + gone).toByteArray())
                reply(MacShare.Library(library, "合成 Mac", stamp, rows.takeIf { maybe("since") != stamp }, gone.toList().takeIf { maybe("since") != stamp }))
            }
            "states" -> reply(MacShare.States(input.getValue("ids").jsonArray.map { it.jsonPrimitive.content }.associateWith { id -> MacShare.One(token(states[id]), states[id] ?: MacShare.State()) }))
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
                val change = MacShare.format.decodeFromString<MacShare.Change>(message.body)
                changes += change
                if (change.isTrash) articles.remove(change.id) else articles[change.id] = Article(change.body, change.title)
                plain("""{"outcome":"written"}""")
            }
            "note" -> {
                val note = MacShare.format.decodeFromString<MacShare.Note>(message.body)
                notes += note
                reply(MacShare.Noted())
            }
            "feeds" -> feeds?.let { all ->
                val change = MacShare.format.decodeFromString<MacShare.FeedChange>(message.body)
                if (change != MacShare.FeedChange()) feedChanges += change
                for (addresses in change.remove) {
                    val keys = addresses.map(FeedKey::of).toSet()
                    feedsGone += addresses
                    all.removeAll { one -> one.addresses.any { FeedKey.of(it) in keys } }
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
