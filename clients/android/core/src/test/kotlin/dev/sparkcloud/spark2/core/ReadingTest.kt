package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.time.Instant
import java.time.ZoneId
import java.util.Base64
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.long
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ReadingTest {
    private val service = FakeService()

    private fun TestScope.connection() = connect(service).connection.value!!
    private val ShelfList.ids get() = state.value.items.map { it.id }

    @Test fun remoteShelfSkipsSummaryPagesAndStopsAtACycle() = runTest {
        val meeting = row("大会总结：论坛") + ("category" to "会议")
        val show = row("春天 节目总结") + mapOf("category" to "播客", "source" to "春天")
        service.shelfPages["|"] = page(meeting, next = "1")
        service.shelfPages["|1"] = page(show, next = "2")
        val path = "local:播客/春天/notes/春天.md"
        val episode = row(path) + mapOf("category" to "播客", "source" to "春天", "title" to "春天")
        service.shelfPages["|2"] = page(episode, episode + mapOf("id" to "ep2", "number" to 2))
        val list = connection().shelf
        list.reload()
        assertEquals(listOf(path, "ep2"), list.ids)
        service.shelfPages["|2"] = page(meeting, next = "1")
        list.reload()
        assertFalse(list.state.value.hasMore)
        assertTrue(list.ids.isEmpty())
        assertNull(list.state.value.problem)
    }

    @Test fun markedServicePagesAreNotListedAsNew() = runTest {
        val show = row("show") + mapOf("category" to "播客", "source" to "合成节目", "title" to "合成节目", "overview" to true)
        val theme = show + mapOf("id" to "theme", "title" to "合成节目 总结", "number" to 1)
        val meeting = row("meeting") + mapOf("category" to "会议", "source" to "合成论坛", "title" to "大会总结 合成论坛", "overview" to true)
        service.shelfPages["|"] = page(show, theme, meeting, next = "more")
        service.shelfPages["|more"] = page(row("episode") + mapOf("category" to "播客", "source" to "合成节目"))
        val host = connection()
        host.shelf.reload()
        host.today.reload()
        assertEquals(listOf("episode"), host.shelf.ids)
        assertEquals(listOf("episode"), host.today.ids)
    }

    @Test fun pagesJoinWithoutRepeatsAndStop() = runTest {
        service.shelfPages["|"] = page(row("a"), row("a", kind = "job"), next = "1")
        service.shelfPages["|1"] = page(row("a"), row("b"), next = "1")
        val list = connection().shelf
        list.reload()
        assertTrue(list.ids == listOf("a", "a") && list.state.value.hasMore)
        list.loadMore()
        assertTrue(list.ids == listOf("a", "a", "b") && !list.state.value.hasMore)
        list.loadMore()
        assertEquals(2, service.operations.count { it == "shelf" })
    }

    @Test fun searchReplacesTheListAndFailureKeepsIt() = runTest {
        service.shelfPages["|"] = page(row("a"))
        service.shelfPages["能源|"] = page()
        val session = connect(service)
        val list = session.connection.value!!.shelf
        list.reload()
        list.reload("坏")
        assertTrue(list.ids == listOf("a") && list.state.value.query.isEmpty() && list.state.value.problem != null)
        list.reload("能源")
        val now = list.state.value
        assertTrue(now.items.isEmpty() && now.loaded && now.query == "能源" && now.problem == null)
        assertTrue(session.connection.value != null)
    }

    @Test fun aDayStartsAtLocalMidnight() {
        // 2027-01-15 16:00 in Shanghai.
        assertEquals(NOW - 16 * 3600, ShelfList.midnight(Instant.ofEpochSecond(NOW), ZoneId.of("Asia/Shanghai")))
    }

    @Test fun aSearchLeavesTheListAlone() = runTest {
        service.shelfPages["|"] = page(row("a"))
        service.shelfPages["词|"] = page(row("b"))
        val connection = connection()
        connection.shelf.reload()
        val found = connection.search(ShelfFilter())
        found.reload("词")
        assertTrue(found.ids == listOf("b") && connection.shelf.ids == listOf("a") && connection.shelf.state.value.query.isEmpty())
    }

    @Test fun withdrawnArticleDisappears() {
        for (status in listOf(403, 404)) for (whilePicturesLoad in listOf(false, true)) runTest {
            val service = FakeService()
            service.shelfPages["|"] = page(row("a"), row("b"))
            service.documents["a"] = document("a", "只给你看的正文\n\n![图](a.png)")
            val connection = connect(service).connection.value!!
            connection.shelf.reload()
            val open = connection.page(connection.shelf.state.value.items[0])
            open.open()
            assertTrue(open.state.value.document != null)
            if (status == 403) service.refused += "a" else service.documents.clear()
            if (whilePicturesLoad) open.loadPictures() else open.open()
            val now = open.state.value
            assertTrue(now.document == null && now.sections.isEmpty())
            assertTrue((if (status == 403) "没有权限" else "找不到") in now.problem!!)
            assertTrue(connection.shelf.ids == listOf("b") && !connection.ended)
        }
    }

    @Test fun aMissingItemDoesNotEndTheConnection() = runTest {
        val session = connect(service)
        val connection = session.connection.value!!
        connection.page(item("gone")).open()
        assertSame(connection, session.connection.value)
    }

    @Test fun anEditedArticleIsReadAgain() = runTest {
        service.documents["a"] = document("a", "旧")
        val open = connection().page(item("a"))
        open.open()
        service.documents["a"] = document("a", "新", rev = 2)
        open.open()
        assertEquals("新", open.state.value.document?.body)
        assertFalse(open.state.value.loading)
    }

    @Test fun leavingAPageWhileItLoadsLetsItArrive() = runTest {
        val answer = kotlinx.coroutines.CompletableDeferred<Unit>()
        val stuck = object : Transport {
            override suspend fun send(message: Transport.Message): Transport.Reply {
                if (message.url.endsWith("reader")) answer.await()
                return service.send(message)
            }
        }
        service.state = "allowed"
        val session = makeSession(stuck)
        session.pair()
        until { session.connection.value != null }
        val open = session.connection.value!!.page(item("a"))
        val view = launch { open.open() }
        runCurrent()
        assertTrue(open.state.value.loading)
        view.cancel()
        runCurrent()
        service.documents["a"] = document("a", "正文")
        val again = launch { open.open() }
        runCurrent()
        answer.complete(Unit)
        again.join()
        assertEquals("正文", open.state.value.document?.body)
        assertFalse(open.state.value.loading)
    }

    @Test fun eachDraftKeepsItsOwnPlace() = runTest {
        service.documents["e"] = document("e", "一\n\n二\n\n三", kind = "job", summary = "甲\n\n乙", paragraph = 2)
        val connection = connection()
        val open = connection.page(item("e", ResourceKind.JOB))
        open.open()
        assertEquals(listOf(ReadingSection.SUMMARY, ReadingSection.BODY), open.state.value.sections)
        assertTrue(open.state.value.section == ReadingSection.BODY && open.place(ReadingSection.BODY) == 2)
        open.show(ReadingSection.SUMMARY)
        assertNull(open.place(ReadingSection.SUMMARY))
        open.keepPlace(ReadingSection.SUMMARY, 1)
        open.show(ReadingSection.BODY)
        assertEquals(2, open.place(ReadingSection.BODY))
        // Coming back finds the same page.
        assertSame(open, connection.page(item("e", ResourceKind.JOB)))
        assertFalse(open.hasWebPictures)
    }

    @Test fun picturesAreCheckedAndFetchedOnlyWhenShown() = runTest {
        val data = "picture".toByteArray()
        fun file(name: String, digest: String) = mapOf("name" to name, "data" to Base64.getEncoder().encodeToString(data), "sha256" to digest)
        service.documents["p"] = document("p", "![[图.png]]")
        service.documents["q"] = document("q", "![外部](https://example.com/a.png)")
        service.contents["p"] = mapOf("id" to "p", "rev" to 1, "archived" to false,
                                      "attachments" to listOf(file("图.png", fingerprint(data)), file("坏.png", "0".repeat(64))))
        val connection = connection()
        val plain = connection.page(item("q"))
        plain.open()
        plain.loadPictures()
        assertEquals(ReaderPage.Pictures.NONE, plain.state.value.pictures)
        val open = connection.page(item("p"))
        open.open()
        open.loadPictures()
        assertEquals(ReaderPage.Pictures.READY, open.state.value.pictures)
        assertEquals(setOf("图.png"), open.state.value.files.keys)
        assertArrayEquals(data, open.state.value.files["图.png"])
        assertEquals(1, service.operations.count { it == "read" })
    }

    @Test fun aNewerRevisionIsReadAgain() = runTest {
        service.documents["p"] = document("p", "旧\n\n![[图.png]]")
        service.contents["p"] = mapOf("id" to "p", "rev" to 2, "archived" to false, "attachments" to emptyList<Any>())
        val open = connection().page(item("p"))
        open.open()
        service.documents["p"] = document("p", "新\n\n![[图.png]]", rev = 2)
        open.loadPictures()
        assertTrue(open.state.value.document?.rev == 2 && open.state.value.pictures == ReaderPage.Pictures.NONE)
        open.loadPictures()
        assertEquals(ReaderPage.Pictures.READY, open.state.value.pictures)
    }

    @Test fun readingNeverWrites() = runTest {
        service.shelfPages["|"] = page(row("p"))
        service.documents["p"] = document("p", "一")
        val session = connect(service)
        val connection = session.connection.value!!
        connection.today.reload()
        connection.page(item("p")).open()
        session.disconnect().join()
        assertEquals(setOf("redeem", "pair_status", "capabilities", "shelf", "reader", "pair_leave"), service.operations.toSet())
        assertEquals(setOf("capabilities", "shelf", "shelf_facets", "brief", "reader", "read", "personal_get", "reading_earlier", "continuity_list", "review_get", "jobs", "report_get", "versions", "pull", "related", "public_sources", "public_latest", "publication_list", "publication_history", "publication_prepare", "publication_picture", "public_marks", "investment_list", "investment_get", "investment_today", "investment_material_read", "research_prepare", "research_list", "research_findings", "pair_status", "pair_leave"),
                     ReadingClient.Operation.entries.map { it.key }.toSet())
    }

    // The client below the session

    private val link = PairingLink(ServiceMode.TEAM, ServiceRoute(listOf("https://a.local:18763", "https://192.168.1.20:18763"), "ab".repeat(32)),
                                   FakeService.CODE)
    private val waiting = """{"id":"p","state":"waiting","digits":"0421","expires":1900000000,"service":"team"}"""

    private class Script(val answer: (operation: String, host: String, count: Int) -> Any) : Transport {
        val asked = mutableListOf<Triple<String, String, String>>()
        val once = mutableListOf<Boolean>()
        override suspend fun send(message: Transport.Message): Transport.Reply {
            val operation = message.url.substringAfterLast('/')
            val host = message.url.substringAfter("https://").substringBefore(':')
            asked += Triple(host, operation, message.bearer)
            once += message.once
            return when (val answer = answer(operation, host, asked.size)) {
                is Kind -> throw ReadingProblem(answer)
                is Pair<*, *> -> Transport.Reply(answer.first as Int, answer.second as String)
                else -> Transport.Reply(200, answer as String)
            }
        }
    }

    private suspend fun problem(run: suspend () -> Unit): ReadingProblem = try {
        run()
        throw AssertionError("no problem")
    } catch (problem: ReadingProblem) { problem }

    @Test fun pairingTriesTheNextAddressOnlyWhenNothingWasSent() = runTest {
        val credential = DeviceCredential.make()
        assertEquals(43, credential.length)
        val script = Script { operation, host, _ ->
            if (host == "a.local") Kind.UNREACHABLE else if (operation == "redeem") """{"token":"$credential"}""" else waiting
        }
        val paired = ReadingClient.pair(link, "手机", credential, script)
        assertTrue(paired.token == credential && paired.status.digits == "0421")
        // The code goes only to redeem, and the chosen credential to everything after it.
        assertEquals(listOf(Triple("a.local", "redeem", link.code), Triple("192.168.1.20", "redeem", link.code),
                            Triple("192.168.1.20", "pair_status", credential)), script.asked)
        assertEquals(listOf(true, true, false), script.once)
    }

    @Test fun aLostReplyIsCheckedWithTheChosenCredential() = runTest {
        val credential = DeviceCredential.make()
        val arrived = Script { operation, _, _ -> if (operation == "redeem") Kind.LOST else waiting }
        assertEquals(PairingStatus.State.WAITING, ReadingClient.pair(link, "手机", credential, arrived).status.state)
        assertEquals(listOf("redeem", "pair_status"), arrived.asked.map { it.second })
        val taken = Script { operation, _, _ -> 403 to if (operation == "redeem") """{"error":"pairing_used"}""" else """{"error":"access_denied"}""" }
        assertEquals("pairing_used", problem { ReadingClient.pair(link, "手机", credential, taken) }.reason)
    }

    @Test fun aNetworkThatGoesAwayAfterTheCodeWasUsedCanBeTriedAgain() = runTest {
        val gone = Script { operation, _, _ -> if (operation == "redeem") """{"token":"t"}""" else Kind.UNREACHABLE }
        assertEquals(Kind.LOST, problem { ReadingClient.pair(link, "手机", DeviceCredential.make(), gone) }.kind)
    }

    @Test fun aDifferentServiceIsLeftAndACertificateIsNeverExcused() = runTest {
        val other = Script { operation, _, _ ->
            when (operation) {
                "redeem" -> """{"token":"t"}"""
                "pair_leave" -> """{"revoked":true}"""
                else -> waiting.replace("team", "cloud")
            }
        }
        assertEquals(Kind.WRONG_SERVICE, problem { ReadingClient.pair(link, "手机", "t", other) }.kind)
        assertEquals("pair_leave", other.asked.last().second)
        assertEquals(Kind.CERTIFICATE, problem { ReadingClient.pair(link, "手机", "t", Script { _, _, _ -> Kind.CERTIFICATE }) }.kind)
    }

    @Test fun theAddressThatAnsweredIsAskedFirst() = runTest {
        val script = Script { _, host, count ->
            if (host == "a.local") (if (count == 1) Kind.UNREACHABLE else Kind.LOST) else """{"items":[],"next":null}"""
        }
        val client = ReadingClient(link.route, "t", script)
        client.shelf()
        client.shelf("投资")
        assertEquals(listOf("a.local", "192.168.1.20", "192.168.1.20"), script.asked.map { it.first })
        assertEquals(Transport.Limits(connect = 30, total = 180), ReadingClient.limits("read", tried = true))
    }

    @Test fun answersThatAreNotJsonAreUnreadable() = runTest {
        for (text in listOf("", "<html>", "[]", """{"items":[{"kind":"other"}]}""")) {
            assertEquals(text, Kind.UNREADABLE, problem { ReadingClient(link.route, "t", Script { _, _, _ -> text }).shelf() }.kind)
        }
    }
}
