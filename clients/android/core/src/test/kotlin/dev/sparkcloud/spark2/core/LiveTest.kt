package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
import java.time.LocalDate
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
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
        val connection = Connection(paired.client, paired.token, paired.client.capabilities(), ServiceMode.TEAM, paired.status.expires, MobileSession(MemoryStore(), transport, this), ReadingStore(null, ReadingStore.Identity("team", "w", "m"), this))
        research(connection, article.key)
        paired.client.leave()
        expect(Kind.REFUSED, "access_denied") { paired.client.shelf() }
        val left = connection.research!!
        val file = left.file(left.state.value.projects!!.single().id)
        file.load()
        assertEquals(null, file.state.value.project)
    }

    /** The whole way of a judgement on a real service. */
    private suspend fun research(connection: Connection, article: ShelfItem.Key) {
        val research = connection.research!!
        val id = research.create("合成项目", "competition").let { assertEquals(null, it.problem); it.id!! }
        val file = research.file(id)
        file.load()
        assertEquals("竞争与行业分析", file.state.value.project!!.topic)
        val today = LocalDate.parse(file.state.value.today)
        assertEquals(null, file.addJudgement("配对只认一张证书", today))
        assertEquals("配对只认一张证书", research.state.value.reviews.single().second.label)
        // One selection inside a paragraph with signs of the format, one without, and one over two paragraphs.
        val reader = connection.client.reader(article)
        val paragraphs = SparkText.paragraphs(reader.body)
        val thesis = file.state.value.judgements.single()
        assertEquals(null, file.addEvidence(article, ReadingSection.BODY, listOf(paragraphs[1]), "手机第一次连接时", thesis, "supports"))
        assertEquals("这一处已经加入过。", file.addEvidence(article, ReadingSection.BODY, listOf(paragraphs[1]), "手机第一次连接时", thesis, "supports"))
        assertEquals(null, file.addEvidence(article, ReadingSection.BODY, listOf(paragraphs[1]), "只认二维码里写明的那一张证书", thesis, "context"))
        assertEquals(null, file.addEvidence(article, ReadingSection.BODY, listOf(paragraphs[1], paragraphs[2]), "", thesis, "opposes"))
        val now = file.state.value
        assertEquals(1, now.materials.size)
        val proofs = now.proofs("thesis", thesis.id)
        assertEquals(listOf("opposes", "context", "supports"), proofs.map { it.relation })
        assertEquals(listOf(paragraphs[1] + "\n\n" + paragraphs[2], paragraphs[1], "手机第一次连接时"), proofs.map { file.quote(it) })
        // A review keeps the rest, and one made from an old version is not stored.
        assertEquals("请写下理由。", file.review(thesis, "supported", null, " "))
        assertEquals(null, file.review(thesis, "supported", today.plusMonths(1), "证据足够"))
        assertTrue(research.state.value.reviews.isEmpty())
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
    }
}
