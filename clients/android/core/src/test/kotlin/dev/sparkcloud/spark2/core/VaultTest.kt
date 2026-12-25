package dev.sparkcloud.spark2.core

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.file.Files
import java.util.Base64
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The vault of 1.0 on the phone. The vectors are the ones that 1.0's own clients are tested with. */
@OptIn(ExperimentalCoroutinesApi::class)
class VaultTest {
    private val root: File = Files.createTempDirectory("spark-vault").toFile()
    private val vectors = (json.parseToJsonElement(javaClass.getResource("/vault_box_vectors.json")!!.readText()) as JsonObject).getValue("vectors").jsonArray.map { it.jsonObject }
    private var now = NOW

    @After fun clean() { root.deleteRecursively() }

    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.content
    private fun JsonObject.bytes(name: String) = Base64.getDecoder().decode(text(name))

    private val vector get() = vectors[0]
    private val password get() = vector.text("password")
    private val dataKey get() = vector.bytes("data_key")

    private class Given(vararg val files: Pair<String, ByteArray>) : Vault.Source {
        override fun entries() = files.asSequence().map { (name, data) -> Vault.Source.Entry(name) { ByteArrayInputStream(data) } }
    }

    private fun sealed(id: String, plain: ByteArray): ByteArray {
        val nonce = ByteArray(12) { it.toByte() }
        return "SPKENC1".toByteArray() + nonce + Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(dataKey, "AES"), GCMParameterSpec(128, nonce))
            updateAAD("SPKENC1".toByteArray() + id.toByteArray())
            doFinal(plain)
        }
    }

    private fun pack(title: String, body: String, added: String = "2026-01-01", vararg files: Pair<String, ByteArray>, version: Int = 1) = jsonOf(mapOf(
        "format" to "spark-vault-item", "version" to version, "kind" to "clip", "title" to title, "source" to "某刊", "date" to "2025-12-01", "added_at" to added, "url" to "https://example.com/a",
        "files" to (listOf("剪藏/$title.md" to body.toByteArray()) + files).map { (path, data) -> mapOf("path" to path, "data" to Base64.getEncoder().encodeToString(data), "sha256" to fingerprint(data)) },
        "records" to mapOf("excerpts" to listOf("一句摘录"), "remark" to mapOf("note" to "一段感想")))).toString().toByteArray()

    private val header get() = ".vault.json" to vector.getValue("vault_json").toString().toByteArray()
    private val first = "00000000000000a1"
    private val second = "00000000000000b2"

    private fun TestScope.vault() = Vault(root, backgroundScope, StandardTestDispatcher(testScheduler), { now }, { testScheduler.currentTime }, fewest = 1000)

    private suspend fun Vault.bringTwo() = assertNull(bring(Given(header, "$first.spark-enc" to sealed(first, pack("旧的", "正文", "2026-01-01")),
        "$second.spark-enc" to sealed(second, pack("新的", "\uFEFF---\r\ntitle: x\r\n---\r\n\r\n看图 ![](images/a.png)", "2026-02-01", "附件/a.png" to byteArrayOf(1, 2, 3))))))

    @Test fun readsWhatTheOtherClientsWrote() {
        for (one in vectors) {
            val lock = VaultFormat.lock(one.getValue("vault_json").toString().toByteArray(), 1000)
            assertArrayEquals(one.bytes("wrapping_key"), VaultFormat.derive(one.text("password"), lock.salt, lock.rounds))
            val key = VaultFormat.unlock(lock, one.text("password"))
            assertArrayEquals(one.bytes("data_key"), key)
            assertArrayEquals(one.bytes("plaintext_b64"), VaultFormat.decrypt(one.bytes("blob"), one.text("file_id"), key))
            // The name belongs to what was locked.
            assertThrows { VaultFormat.decrypt(one.bytes("blob"), first, key) }
        }
        // Too few rounds are refused outside tests, and so many that the phone would stand still.
        assertThrows { VaultFormat.lock(header.second) }
        assertThrows { VaultFormat.lock(String(header.second).replace("1000", "20000000").toByteArray(), 1000) }
        assertTrue(assertThrows { VaultFormat.lock("""{"version":2}""".toByteArray()) }.words.contains("更新版本"))
    }

    private fun assertThrows(run: () -> Unit): VaultFormat.Problem = try { run(); throw AssertionError("no problem") } catch (problem: VaultFormat.Problem) { problem }

    @Test fun opensListsAndReads() = runTest {
        val vault = vault()
        vault.look()
        assertNull(vault.state.value.count)
        vault.bringTwo()
        assertEquals(2, vault.state.value.count)
        assertFalse(vault.state.value.isOpen)
        assertNull(vault.article("$first.spark-enc"))
        assertTrue(vault.unlock(password))
        until("titles") { vault.state.value.items != null }
        assertEquals(listOf("新的", "旧的"), vault.state.value.items!!.map { it.title })
        val page = vault.article("$second.spark-enc")!!.page
        assertEquals("看图 ![](images/a.png)\n\n## 读后感\n\n一段感想\n\n## 摘录\n\n一句摘录", page.text)
        assertEquals("a.png", page.files.single().name)
        // Nothing readable reaches the disk.
        assertTrue(root.walk().filter { it.isFile }.none { String(it.readBytes()).contains("正文") })
        vault.lock()
        assertNull(vault.article("$second.spark-enc"))
        assertNull(vault.state.value.items)
        assertNull(vault.copyOfKey())
    }

    @Test fun aBrokenFileHidesNoOther() = runTest {
        val vault = vault()
        val damaged = sealed(first, pack("坏的", "正文")).also { it[40] = (it[40] + 1).toByte() }
        assertNull(vault.bring(Given(header, "$first.spark-enc" to damaged, "$first.conflict.spark-enc" to sealed(first, pack("另一份", "正文")), "$second.spark-enc" to sealed(second, pack("新版", "正文", version = 2)), "note.txt" to byteArrayOf(1))))
        assertEquals(3, vault.state.value.count)
        assertTrue(vault.unlock(password))
        until("titles") { vault.state.value.items != null }
        val items = vault.state.value.items!!
        assertEquals("另一份", items[0].title)
        assertTrue(items[0].isCopy)
        assertEquals(listOf(true, true), items.drop(1).map { it.problem != null })
    }

    @Test fun wrongPasswordsCostTimeThatEndingSparkDoesNotSave() = runTest {
        vault().bringTwo()
        val vault = vault()
        repeat(4) { assertFalse(vault.unlock("不对")); assertEquals(0, vault.wait()) }
        assertFalse(vault.unlock("不对"))
        assertEquals(30, vault.wait())
        // The right one is not even tried.
        assertFalse(vault.unlock(password))
        val again = vault()
        assertEquals(30, again.wait())
        now += 31
        assertFalse(again.unlock("不对"))
        assertEquals(60, again.wait())
        // Turning the clock back does not lock it for longer than the tries cost.
        now -= 1_000_000
        assertEquals(60, again.wait())
        now += 1_000_100
        assertTrue(again.unlock(password))
        assertFalse(again.unlock("不对"))
        assertEquals(0, again.wait())
        assertEquals(listOf(0, 30, 60, 120, 240, 480, 600, 600), listOf(4, 5, 6, 7, 8, 9, 10, 999).map(Vault::cost))
    }

    @Test fun whoeverLeavesWhileItOpensCanTryAgain() = runTest {
        val vault = vault()
        vault.bringTwo()
        // It stands at its first wait.
        val leaving = launch(start = CoroutineStart.UNDISPATCHED) { vault.unlock(password) }
        assertTrue(vault.state.value.busy)
        // Nothing was brought, so nobody may be told that it was.
        assertNotNull(vault.bring(Given()))
        leaving.cancel()
        leaving.join()
        assertFalse(vault.state.value.busy)
        assertTrue(vault.unlock(password))
    }

    @Test fun locksAMinuteAfterLeaving() = runTest {
        val vault = vault()
        vault.bringTwo()
        vault.unlock(password)
        vault.leave()
        advanceTimeBy(50_000)
        vault.back()
        advanceTimeBy(50_000)
        assertTrue(vault.state.value.isOpen)
        vault.leave()
        advanceTimeBy(60_001)
        runCurrent()
        assertFalse(vault.state.value.isOpen)
    }

    @Test fun theKeyBehindAFingerOnlyOpensItsOwnVault() = runTest {
        val vault = vault()
        vault.bringTwo()
        vault.unlock(password)
        val key = vault.copyOfKey()!!
        vault.lock()
        assertTrue(key.any { it != 0.toByte() })
        assertFalse(vault.unlock(ByteArray(32)))
        assertTrue(vault.unlock(key))
        assertTrue(vault.state.value.isOpen)
    }

    @Test fun badImportsLeaveTheOldOneAlone() = runTest {
        val vault = vault()
        vault.bringTwo()
        assertTrue(vault.bring(Given("$first.spark-enc" to byteArrayOf(1)))!!.contains(".vault.json"))
        assertTrue(vault.bring(Given(header))!!.contains("没有文章"))
        assertTrue(vault.bring(Given(header, "$first.spark-enc" to byteArrayOf(1), header))!!.contains("不止一个"))
        assertTrue(vault.bring(Given(".vault.json" to byteArrayOf(1), "$first.spark-enc" to byteArrayOf(1)))!!.contains("读不出来"))
        assertEquals(2, vault.state.value.count)
        assertTrue(vault.unlock(password))
        // Nothing half brought in stays.
        assertEquals(listOf("Files"), root.list()!!.toList())
        vault.remove()
        assertNull(vault.state.value.count)
        assertFalse(vault.state.value.isOpen)
        assertEquals(0, root.list()!!.size)
    }

    @Test fun takesAPackedFolder() = runTest {
        val data = ByteArrayOutputStream()
        ZipOutputStream(data).use { zip ->
            for ((name, content) in listOf("保险箱/" to null, "保险箱/.vault.json" to header.second, "__MACOSX/保险箱/.vault.json" to byteArrayOf(1), "保险箱/$first.spark-enc" to sealed(first, pack("一篇", "正文")))) {
                zip.putNextEntry(ZipEntry(name))
                content?.let(zip::write)
                zip.closeEntry()
            }
        }
        val vault = vault()
        assertNull(vault.bring(Vault.Packed { ByteArrayInputStream(data.toByteArray()) }))
        assertTrue(vault.unlock(password))
        until("titles") { vault.state.value.items?.single()?.title == "一篇" }
        assertTrue(vault.bring(Vault.Packed { ByteArrayInputStream(byteArrayOf(1, 2)) })!!.contains(".vault.json"))
    }
}
