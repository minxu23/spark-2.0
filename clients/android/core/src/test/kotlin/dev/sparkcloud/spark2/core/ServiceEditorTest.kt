package dev.sparkcloud.spark2.core

import java.nio.file.Files
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class ServiceEditorTest {
    private val root = Files.createTempDirectory("spark-service-editor").toFile()
    @After fun clean() { root.deleteRecursively() }

    @Test fun aDraftAloneCanResumeWithAnAuthorizedOfflineIdentity() = runTest {
        val service = FakeService().apply { state = "allowed"; contents[ID] = content(1, "原文") }
        val store = MemoryStore()
        val here = StandardTestDispatcher(testScheduler)
        fun start() = MobileSession(store, service, backgroundScope, here, root.resolve("Reading"),
            Standalone(LocalLibrary(root.resolve("Local"), here) { NOW }, { throw PageReader.Offline() },
                { _, _ -> throw PageReader.Offline() }, { PictureFitter.Answer.Missing }, { _, _, _ -> throw PageReader.Offline() })) { NOW }
        val first = start()
        first.pair(remember = true)
        until { first.connection.value != null }
        val connection = first.connection.value!!
        first.offline.turn(connection, true)
        val editor = DocumentEditor(ID, connection, first.library!!, remote = true)
        editor.open()
        editor.change(body = "草稿正文")
        assertTrue(editor.keep())
        assertTrue(first.offline.entries.value.isEmpty())
        service.down = true
        val next = start()
        next.restore()
        until { !next.restoring.value }
        val restored = checkNotNull(next.connection.value)
        assertEquals(ID, DocumentEditor.drafts(restored).single().id)
        val draft = checkNotNull(restored.serviceDraftEditor(ID))
        draft.open()
        assertEquals("草稿正文", draft.state.value.body)
        assertTrue(draft.state.value.resumed)
        val path = root.walk().single { it.name == fingerprint(ID.toByteArray()) + ".json" }
        draft.discard()
        path.writeText("broken")
        val empty = start()
        empty.restore()
        until { !empty.restoring.value }
        assertNull(empty.connection.value)
    }

    @Test fun serverRevisionAndSharingAreCheckedBeforeEditing() = runTest {
        val service = FakeService().apply {
            state = "allowed"
            contents[ID] = content(1, "原文", shared = true)
        }
        var writes = 0
        val session = makeSession(Transport { request ->
            if (!request.url.endsWith("/v1/put")) service.send(request) else {
                val body = json.parseToJsonElement(request.body).jsonObject
                assertFalse("attachments" in body)
                assertNotNull(body["request"])
                writes += 1
                service.contents[ID] = content(2, body.getValue("body").jsonPrimitive.content)
                throw ReadingProblem(ReadingProblem.Kind.LOST)
            }
        })
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val local = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }
        val editor = DocumentEditor(ID, connection, local, remote = true)
        editor.open()
        assertTrue(editor.state.value.shared)
        editor.change(body = "修改")
        editor.save()
        assertEquals(0, writes)
        editor.save(confirmUnshare = true)
        assertNull(editor.state.value.saved)
        val reopened = DocumentEditor(ID, connection, local, remote = true)
        reopened.open()
        assertFalse(reopened.state.value.resumed)
        assertFalse(reopened.state.value.conflict)
        assertEquals("修改", reopened.state.value.body)
        reopened.save()
        assertEquals(ID, reopened.state.value.saved)
        assertEquals(1, writes)

        val competing = DocumentEditor(ID, connection, local, remote = true)
        competing.open()
        competing.change(body = "本机草稿")
        service.contents[ID] = content(3, "别人窗口里的新正文")
        competing.save()
        assertTrue(competing.state.value.conflict)
        assertEquals("别人窗口里的新正文", competing.state.value.latest?.body)
        assertEquals(1, writes)
        competing.saveCopy()
        val copy = checkNotNull(competing.state.value.saved)
        assertNotEquals(ID, copy)
        competing.saveCopy()
        assertEquals(copy, competing.state.value.saved)
        assertEquals(1, local.all().size)
        assertEquals("本机草稿", local.content(copy).body)
    }

    @Test fun archivedServiceDocumentStillAllowsRecoveryOfItsDraftText() = runTest {
        val service = FakeService().apply {
            state = "allowed"
            contents[ID] = content(1, "原文")
        }
        val session = makeSession(service)
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val local = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }
        val editor = DocumentEditor(ID, connection, local, remote = true)
        editor.open()
        editor.change(body = "草稿正文")
        assertTrue(editor.keep())
        service.contents[ID] = content(2, "原文") + ("archived" to true)
        val reopened = DocumentEditor(ID, connection, local, remote = true)
        reopened.open()
        assertTrue(reopened.state.value.sourceMissing)
        reopened.saveCopy()
        val copy = checkNotNull(reopened.state.value.saved)
        assertEquals("草稿正文", local.content(copy).body)
        assertFalse(service.operations.contains("put"))
    }

    @Test fun aReopenedConflictKeepsItsOriginalAttachment() = checkRecovery(false)
    @Test fun aDamagedSnapshotNeedsExplicitTextOnlyConsent() = checkRecovery(true)

    private fun checkRecovery(damage: Boolean) = runTest {
        fun withAttachment(revision: Int, body: String, data: String): Map<String, Any> {
            val bytes = data.toByteArray()
            return content(revision, body) + ("attachments" to listOf(mapOf(
                "name" to "attachment.txt", "data" to java.util.Base64.getEncoder().encodeToString(bytes),
                "sha256" to fingerprint(bytes),
            )))
        }
        val service = FakeService().apply {
            state = "allowed"
            contents[ID] = withAttachment(1, "原文", "旧附件")
        }
        val session = makeSession(service)
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val local = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }
        val first = DocumentEditor(ID, connection, local, remote = true)
        first.open()
        first.change(body = "我修改的原文")
        assertTrue(first.keep())
        val snapshot = root.walk().single { it.extension == "attachments" }
        if (damage) snapshot.writeText("bad")
        service.contents[ID] = withAttachment(2, "我修改的原文", "新附件")
        first.save()
        assertTrue(first.state.value.conflict)
        assertNull(first.state.value.saved)

        val reopened = DocumentEditor(ID, connection, local, remote = true)
        reopened.open()
        assertTrue(reopened.state.value.conflict)
        assertTrue(reopened.keep())
        assertTrue(snapshot.exists())
        reopened.saveCopy()
        if (damage) {
            assertTrue(reopened.state.value.copyNeedsTextOnly)
            assertNull(reopened.state.value.saved)
            reopened.saveCopy(textOnly = true)
        }
        assertFalse(snapshot.exists())
        val bytes = local.file(checkNotNull(reopened.state.value.saved), "attachment.txt")
        if (damage) assertNull(bytes) else assertEquals("旧附件", String(checkNotNull(bytes)))
        assertEquals("我修改的原文", local.content(checkNotNull(reopened.state.value.saved)).body)
    }

    @Test fun anOversizedAttachmentDoesNotPreventKeepingTheText() = runTest {
        val service = FakeService().apply {
            state = "allowed"
            contents[ID] = content(1, "原文") + ("attachments" to listOf(mapOf(
                "name" to "large.txt", "data" to "A".repeat(2 * 1024 * 1024), "sha256" to fingerprint(ByteArray(1572864)),
            )))
        }
        val session = connect(service)
        val connection = session.connection.value!!
        val local = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }
        val editor = DocumentEditor(ID, connection, local, remote = true)
        editor.open()
        editor.change(body = "待恢复")
        assertTrue(editor.keep())
        assertTrue(editor.state.value.attachmentWarning)
        assertTrue(root.walk().none { it.extension == "attachments" })
        service.contents[ID] = content(2, "新正文")
        val next = DocumentEditor(ID, connection, local, remote = true)
        next.open()
        assertEquals("待恢复", next.state.value.body)
        next.saveCopy()
        assertTrue(next.state.value.copyNeedsTextOnly)
        assertNull(next.state.value.saved)
    }

    @Test fun aMisfiledDraftCannotReplaceTheOpenDocument() = runTest {
        val service = FakeService().apply { state = "allowed"; contents[ID] = content(1, "原文") }
        val session = makeSession(service)
        session.pair()
        until { session.connection.value != null }
        val connection = session.connection.value!!
        val local = LocalLibrary(root, StandardTestDispatcher(testScheduler)) { NOW }
        val first = DocumentEditor(ID, connection, local, remote = true)
        first.open()
        first.change(body = "其他文章的修改")
        assertTrue(first.keep())
        val file = root.walk().single { it.name == fingerprint(ID.toByteArray()) + ".json" }
        file.writeText(file.readText().replace(ID, "other-document"))
        val next = DocumentEditor(ID, connection, local, remote = true)
        next.open()
        assertFalse(next.state.value.ready)
        assertTrue(file.exists())
        assertFalse(service.operations.contains("put"))
    }

    private fun content(revision: Int, body: String, shared: Boolean = false) = mapOf(
        "id" to ID, "rev" to revision, "archived" to false, "title" to "文章",
        "owner" to "owner", "body" to body, "shared" to shared,
    )

    private companion object {
        const val ID = "service-article"
    }
}
