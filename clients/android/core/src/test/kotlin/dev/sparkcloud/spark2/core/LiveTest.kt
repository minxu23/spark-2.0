package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.io.File
import java.net.HttpURLConnection
import java.net.URI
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
        paired.client.leave()
        expect(Kind.REFUSED, "access_denied") { paired.client.shelf() }
    }
}
