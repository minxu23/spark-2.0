package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.nio.file.Files
import java.time.LocalDate
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test

/** Runs against a throwaway Team started by tools/pairing-live.py, over its real certificate. */
class LiveTest {
    private suspend fun expect(kind: Kind, reason: String? = null, run: suspend () -> Unit) = try {
        run()
        fail("no problem")
    } catch (problem: ReadingProblem) {
        assertEquals(kind to reason, problem.kind to problem.reason)
    }

    @Test fun pairsAndReadsOverTheLocalNetworkEntry() = runBlocking {
        val path = System.getProperty("spark.live")
        assumeTrue("needs SPARK_PAIRING_LIVE", path != null)
        val live = json.parseToJsonElement(File(path).readText()).jsonObject.mapValues { it.value.jsonPrimitive.content }
        fun owner(operation: String, body: String): JsonObject {
            val call = URI(live.getValue("page") + "/v1/" + operation).toURL().openConnection() as HttpURLConnection
            call.setRequestProperty("Authorization", "Bearer " + live.getValue("owner"))
            call.setRequestProperty("Content-Type", "application/json")
            call.doOutput = true
            call.outputStream.use { it.write(body.toByteArray()) }
            return json.parseToJsonElement(call.inputStream.reader().readText()).jsonObject
        }
        val transport = HttpsTransport()
        val credential = DeviceCredential.make()
        expect(Kind.CERTIFICATE) { ReadingClient.pair(PairingLink.parse(live.getValue("wrong")), "指纹不符", credential, transport) }
        val link = PairingLink.parse(live.getValue("link"))
        val unpinned = PairingLink(link.service, ServiceRoute(link.route.addresses), link.code)
        expect(Kind.CERTIFICATE) { ReadingClient.pair(unpinned, "没有指纹", credential, transport) }
        // The first address does not exist, so the second has to be tried before long.
        val route = ServiceRoute(listOf("https://spark-does-not-exist.local:18763") + link.route.addresses.takeLast(1), link.route.certificate)
        // Leaves an idle connection that the service then closes. Redeeming a code cannot be repeated, so it must not use that one.
        expect(Kind.REFUSED, "access_denied") { ReadingClient(route, DeviceCredential.make(), transport).shelf() }
        delay(7_000)
        val paired = ReadingClient.pair(PairingLink(link.service, route, link.code), "测试手机", credential, transport)
        expect(Kind.REFUSED, "pairing_pending") { paired.client.shelf() }
        val waiting = owner("devices", "{}").getValue("requests").jsonArray.map { it.jsonObject }
        assertEquals(listOf(paired.status.digits), waiting.map { it.getValue("digits").jsonPrimitive.content })
        owner("pair_allow", """{"id":"${paired.status.id}"}""")
        assertEquals(PairingStatus.State.ALLOWED, paired.client.status().state)
        assertTrue(paired.client.capabilities().paired)
        val article = paired.client.shelf("怎样认出").items.single()
        assertTrue(paired.client.reader(article.key).body.isNotEmpty())
        assertEquals(setOf("图.png"), paired.client.attachments(article.id, article.rev).keys)
        // The session belongs to one thread, as in the app.
        val scope = CoroutineScope(Dispatchers.Default.limitedParallelism(1) + Job())
        val folder = Files.createTempDirectory("spark-live").toFile()
        try {
            val library = LocalLibrary(File(folder, "Local"))
            val session = MobileSession(MemoryStore(SavedDevice(ServiceMode.TEAM, paired.client.route, paired.token)), transport, scope, Dispatchers.IO, File(folder, "Reading"),
                                        Standalone(library, { throw PageReader.Offline() }, { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() }))
            withContext(scope.coroutineContext.minusKey(Job)) {
                session.restore()
                withTimeout(30_000) { session.connection.first { it != null } }
                val id = research(session, article.key)
                upload(session)
                paired.client.leave()
                expect(Kind.REFUSED, "access_denied") { paired.client.shelf() }
                val research = session.research!!
                val file = research.file(id)
                file.load()
                assertEquals(null, file.state.value.project)
                // Those of the phone are no part of the connection.
                research.load()
                assertEquals(listOf("手机上的项目"), research.state.value.projects!!.map { it.name })
            }
        } finally {
            scope.cancel()
            folder.deleteRecursively()
        }
    }

    // The commands go to stdin, so this test needs its own instance of the disposable Team.
    @Test fun cloudResearchWithTheStandInModel() = runBlocking {
        assumeTrue("needs SPARK_PAIRING_LIVE", System.getProperty("spark.live") != null)
        val root = File(System.getProperty("spark.samples")).canonicalFile.parentFile.parentFile.parentFile
        val folder = Files.createTempDirectory("spark-research").toFile()
        val file = File(folder, "pairing.json")
        val process = ProcessBuilder("python3", "-B", root.resolve("tools/pairing-live.py").path, file.path)
            .redirectError(ProcessBuilder.Redirect.INHERIT).start()
        val output = process.inputStream.bufferedReader()
        val input = process.outputStream.bufferedWriter()
        fun command(name: String) {
            input.write(name + "\n")
            input.flush()
            assertEquals(name, output.readLine()?.substringBefore(' '))
        }
        try {
            assertEquals("ready", output.readLine()?.substringBefore(' '))
            val link = json.parseToJsonElement(file.readText()).jsonObject.getValue("link").jsonPrimitive.content
            val transport = HttpsTransport()
            val paired = ReadingClient.pair(PairingLink.parse(link), "合成手机", DeviceCredential.make(), transport)
            command("allow")
            val reader = paired.client
            assertEquals(PairingStatus.State.ALLOWED, reader.status().state)
            val writer = WritingClient(reader.route, paired.token, transport, Dispatchers.IO)
            command("research")
            val info = reader.researchState()
            assertEquals(CloudResearchEntry.ready, CloudResearchEntry.from(info.research))
            val article = reader.researchShelf("怎样认出", after = "").items.single()
            val question = "怎样确认配对的设备？"
            val offer = reader.prepareResearch(listOf(article.materialName), question)
            assertTrue(offer.canStart)
            val task = ResearchTask(java.util.UUID.randomUUID().toString().uppercase(), ResearchTask.Kind.topic,
                question, ResearchTask.Place.team, ResearchTask.Scope(info.workspace, info.member, offer.usable),
                ResearchTask.Consent(true, offer.most, System.currentTimeMillis() / 1000 + 86_400))
            repeat(2) { assertEquals(task.id, writer.startResearch(task, offer.model).task) }
            assertEquals(task.id, reader.researchTasks().single().id)
            val report = withTimeout(60_000) {
                var row = reader.researchTasks().single()
                while (row.isOpen) {
                    delay(500)
                    row = reader.researchTasks().single()
                }
                assertEquals(ResearchProgress.State.finished, row.progress.state)
                requireNotNull(row.progress.result)
            }
            assertTrue(reader.reader(ShelfItem.Key(ResourceKind.DOC, report)).body.isNotEmpty())
            val other = task.copy(id = java.util.UUID.randomUUID().toString().uppercase())
            writer.startResearch(other, offer.model)
            assertEquals(ResearchProgress.State.finished, writer.stopResearch(other.id).state)
            assertEquals("已停止", reader.researchTasks().single { it.id == other.id }.words)
            command("research-off")
            assertEquals(CloudResearchEntry.off, CloudResearchEntry.from(reader.researchState().research))
        } finally {
            input.close()
            process.waitFor()
            folder.deleteRecursively()
        }
    }

    /** A project of the phone is put on the service with all it holds, and only once. */
    private suspend fun upload(session: MobileSession) {
        val research = session.research!!
        session.library!!.collect(Clip("手机上的文章", text = "开头。\n\n产能在去年翻了一倍。"))
        val local = session.openLibrary()!!
        val page = local.page(local.client.shelf().items.first { it.title == "手机上的文章" })
        val id = research.create("手机上的项目", "security").let { assertEquals(null, it.problem); it.id!! }
        assertTrue(Research.isOnPhone(id))
        val file = research.file(id)
        file.load()
        assertEquals(null, file.addJudgement("产能过剩", null))
        val thesis = file.state.value.judgements.single()
        assertEquals(null, file.addEvidence(research.source(page, id)!!, ReadingSection.BODY, listOf("产能在去年翻了一倍。"), "翻了一倍", thesis, "supports"))
        assertEquals(null, file.review(thesis, "supported", null, "有了数字"))
        assertEquals(null, file.addTask("核对产能", null))
        assertEquals(null, file.closeTask(file.state.value.tasks.single(), "对过"))
        assertEquals(null, file.addFigure(null, "产能", "万吨", "12.5", ResearchPeriod("year", 2025, 1), true, ""))
        assertEquals(null, file.addDiary("先看着", "follow"))
        assertEquals("Team", research.targetName)
        assertEquals(null, research.uploaded(id))
        assertEquals(null, research.upload(id))
        assertEquals(null, research.upload(id))
        assertTrue(research.uploaded(id) != null)
        val there = research.state.value.projects!!.single { it.name == "手机上的项目" && it.id != id }
        val copy = research.file(there.id)
        copy.load()
        val now = copy.state.value
        assertEquals("supported" to 2, now.judgements.single().let { it.text("status") to it.rev })
        assertEquals("翻了一倍", copy.quote(now.proofs("thesis", thesis.id).single()))
        assertEquals("对过", now.record("task", file.state.value.current("task").single().id)!!.text("closing"))
        assertEquals("12.5 万吨", now.value(now.figures.single().values.single()))
        assertEquals("先看着", now.diary.single().text("reason"))
        assertTrue(copy.mayReview(now.judgements.single()))
    }

    /** The whole way of a judgement on a real service. */
    private suspend fun research(session: MobileSession, article: ShelfItem.Key): String {
        val connection = session.connection.value!!
        val research = session.research!!
        val source = Research.Source(article)
        val id = research.create("合成项目", "competition", onService = true).let { assertEquals(null, it.problem); it.id!! }
        val file = research.file(id)
        file.load()
        assertEquals("竞争与行业分析", file.state.value.project!!.topic)
        val today = LocalDate.parse(file.state.value.today)
        assertEquals(null, file.addJudgement("配对只认一张证书", today))
        assertEquals("配对只认一张证书", research.state.value.reviews.single { it.first.id == id }.second.label)
        // One selection inside a paragraph with signs of the format, one without, and one over two paragraphs.
        val reader = connection.client.reader(article)
        val paragraphs = SparkText.paragraphs(reader.body)
        val thesis = file.state.value.judgements.single()
        assertEquals(null, file.addEvidence(source, ReadingSection.BODY, listOf(paragraphs[1]), "手机第一次连接时", thesis, "supports"))
        assertEquals("这一处已经加入过。", file.addEvidence(source, ReadingSection.BODY, listOf(paragraphs[1]), "手机第一次连接时", thesis, "supports"))
        assertEquals(null, file.addEvidence(source, ReadingSection.BODY, listOf(paragraphs[1]), "只认二维码里写明的那一张证书", thesis, "context"))
        assertEquals(null, file.addEvidence(source, ReadingSection.BODY, listOf(paragraphs[1], paragraphs[2]), "", thesis, "opposes"))
        val now = file.state.value
        assertEquals(1, now.materials.size)
        val proofs = now.proofs("thesis", thesis.id)
        assertEquals(listOf("opposes", "context", "supports"), proofs.map { it.relation })
        assertEquals(listOf(paragraphs[1] + "\n\n" + paragraphs[2], paragraphs[1], "手机第一次连接时"), proofs.map { file.quote(it) })
        // A review keeps the rest, and one made from an old version is not stored.
        assertEquals("请写下理由。", file.review(thesis, "supported", null, " "))
        assertEquals(null, file.review(thesis, "supported", today.plusMonths(1), "证据足够"))
        assertTrue(research.state.value.reviews.none { it.first.id == id })
        assertTrue(file.review(thesis, "refuted", null, "旧的一版")!!.contains("别处改过"))
        assertEquals("supported" to "配对只认一张证书", file.state.value.confirmed!!.let { it.text("status") to it.text("statement") })
        assertEquals(null, file.addTask("谁签发证书？", today))
        assertEquals(null, file.closeTask(file.state.value.tasks.single(), "自己签发"))
        assertTrue(file.state.value.tasks.isEmpty())
        assertEquals(null, file.addDiary("继续看", "track"))
        val quarter = ResearchPeriod.last("quarter", today)
        assertEquals(null, file.addFigure(null, "占比", "%", "12.5", quarter, false, ""))
        val metric = file.state.value.figures.single().metric
        assertTrue(file.addFigure(metric, "", "", "13", quarter, true, "")!!.contains("更正原因"))
        assertEquals(null, file.addFigure(metric, "", "", "1,300", quarter, true, "录错一位"))
        assertEquals("1300%", file.state.value.let { it.value(it.figures.single().values.single()) })
        assertEquals(null, file.addFigure(metric, "", "", "9", quarter.stepped(-1), true, ""))
        assertEquals(2, file.state.value.figures.single().values.size)
        return id
    }
}
