package dev.sparkcloud.spark2.core

import java.nio.file.Files
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class InboxTest {
    private val root = Files.createTempDirectory("spark-inbox-test").toFile()
    @After fun clean() { root.deleteRecursively() }

    @Test fun draftSurvivesLostReplyAndResendsSameSubmission() = runTest {
        val service = FakeService().apply { state = "allowed" }
        val requests = mutableListOf<String>()
        val session = makeSession(Transport { message ->
            if (!message.url.endsWith("/v1/put")) service.send(message) else {
                val body = json.parseToJsonElement(message.body).jsonObject
                requests += body.getValue("request").jsonPrimitive.content
                if (requests.size == 1) throw ReadingProblem(ReadingProblem.Kind.LOST)
                Transport.Reply(200, """{"id":${body.getValue("id")},"rev":1}""")
            }
        })
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val inbox = Inbox(session, root)
        inbox.collect(Clip("草稿", text = "正文", files = listOf(NamedFile("附件.txt", "内容".toByteArray()))))
        val first = inbox.rows.value.single()
        val preview = inbox.preview(connection, first, episode = false)
        assertTrue(requests.isEmpty())
        try {
            inbox.submit(connection, preview)
            fail("Expected lost reply")
        } catch (failure: ReadingProblem) {
            assertEquals(ReadingProblem.Kind.LOST, failure.kind)
        }

        val reopened = Inbox(session, root)
        reopened.refresh()
        val pending = reopened.rows.value.single()
        assertTrue(pending.pending)
        assertEquals("正文\n\n![[附件.txt]]", reopened.draft(pending)?.body)
        assertEquals("附件.txt", reopened.draft(pending)?.files?.single()?.name)
        val confirmed = reopened.preview(connection, pending, episode = false)
        assertEquals(first.id, reopened.submit(connection, confirmed))
        assertEquals(first.id, reopened.submit(connection, confirmed))
        assertEquals(2, requests.size)
        assertEquals(1, requests.distinct().size)
        assertTrue(reopened.rows.value.single().sent)
    }

    @Test fun staleDraftCannotExportNewerWords() = runTest {
        val inbox = Inbox(makeSession(FakeService()), root)
        inbox.collect(Clip("旧题", text = "第一稿"))
        val first = inbox.rows.value.single()
        inbox.edit(first, "新题", "第二稿")
        assertNull(inbox.draft(first))
        var opened = false
        try {
            inbox.export(first) { opened = true; java.io.ByteArrayOutputStream() }
            fail("stale export")
        } catch (_: IllegalStateException) { }
        assertFalse(opened)
        assertEquals("第二稿", inbox.draft(inbox.rows.value.single())?.body)
    }

    @Test fun unreadableReceiptCannotExposeAccountDraft() = runTest {
        val inbox = Inbox(makeSession(FakeService()), root)
        inbox.collect(Clip("此标题属于原账户", text = "原稿"))
        val first = inbox.rows.value.single()
        root.resolve("submission-${first.id}.json").writeText("{")
        inbox.refresh()
        assertNull(inbox.draft(first))
        assertFalse(inbox.rows.value.any { it.title == first.title })
    }

    @Test fun previewDoesNotSurviveAccountChange() = runTest {
        val service = FakeService().apply { state = "allowed" }
        val session = makeSession(service)
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val inbox = Inbox(session, root)
        inbox.collect(Clip("草稿", text = "正文"))
        val preview = inbox.preview(connection, inbox.rows.value.single(), false)
        service.abilities = mapOf("member" to "other")
        try {
            inbox.submit(connection, preview)
            fail("submitted after account change")
        } catch (_: IllegalStateException) { }
        assertFalse(service.operations.contains("put"))
        assertFalse(inbox.rows.value.single().pending)
    }

    @Test fun episodeOffersDoNotAllowPublicResultsOrAudioUpload() {
        val offer = Inbox.EpisodeOffer("aaaaaaaaaaa", "private", false, false, 0, 0, 1)
        assertTrue(offer.acceptable)
        assertFalse(offer.copy(result = "public").acceptable)
        assertFalse(offer.copy(audioUploadBytes = 1).acceptable)
        assertFalse(offer.copy(paidModel = true, payer = "service", model = "model").acceptable)
        assertTrue(offer.copy(paidModel = true, payer = "member", model = "model").acceptable)
        assertFalse(offer.copy(remaining = 0).acceptable)
    }
}
