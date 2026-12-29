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

    @Test fun aReopenedConflictDoesNotCopyAttachmentsFromAnotherRevision() = runTest {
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
        service.contents[ID] = withAttachment(2, "服务上的新正文", "新附件")

        val reopened = DocumentEditor(ID, connection, local, remote = true)
        reopened.open()
        reopened.saveCopy()
        assertTrue(reopened.state.value.copyNeedsTextOnly)
        assertNull(reopened.state.value.saved)
        reopened.saveCopy(textOnly = true)
        assertEquals("我修改的原文", local.content(checkNotNull(reopened.state.value.saved)).body)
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
