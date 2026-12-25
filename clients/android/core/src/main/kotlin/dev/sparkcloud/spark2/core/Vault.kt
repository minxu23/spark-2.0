package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.GeneralSecurityException
import java.text.Normalizer
import java.util.Base64
import java.util.UUID
import java.util.zip.ZipException
import java.util.zip.ZipInputStream
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.coroutines.CoroutineContext
import kotlin.math.ceil
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * The format of the vault of Spark 1.0. The rules are those of `VaultBox.swift` and `VaultPack.swift` there.
 *
 * `.vault.json` holds a random data key, wrapped with a key made from the password. Each article is one file
 * `<id>.spark-enc`: "SPKENC1", 12 bytes nonce, the encrypted package, 16 bytes tag.
 */
internal object VaultFormat {
    const val HEADER = ".vault.json"
    const val SUFFIX = ".spark-enc"
    private const val CONFLICT = ".conflict$SUFFIX"
    private val MAGIC = "SPKENC1".toByteArray()
    private val ID = Regex("[0-9a-f]{16}")

    class Problem(val words: String, val isPassword: Boolean = false) : Exception(words)

    private val DAMAGED get() = Problem("校验没有通过，文件可能损坏，或不属于这个保险箱。")
    private val NEWER get() = Problem("它来自更新版本的 Spark，请先更新这个应用。")
    private val BROKEN get() = Problem("保险箱的信息文件读不出来。")

    /** The name of the article that a file holds. Null for a file of another kind. */
    fun id(name: String): String? = if (!name.endsWith(SUFFIX)) null else name.removeSuffix(if (isConflict(name)) CONFLICT else SUFFIX).takeIf(ID::matches)
    /** Another copy, which synchronizing in 1.0 left. */
    fun isConflict(name: String) = name.endsWith(CONFLICT)

    @Serializable
    private class Header(val version: Int, val kdf: Derivation? = null, val wrapped_key: Wrapped? = null)
    @Serializable
    private class Derivation(val algorithm: String, val iterations: Int, val salt: String)
    @Serializable
    private class Wrapped(val nonce: String, val ciphertext: String, val tag: String)
    @Serializable
    private class Versioned(val version: Int)

    /** What a password is tried against. */
    class Lock(val salt: ByteArray, val rounds: Int, val nonce: ByteArray, val sealed: ByteArray)

    fun lock(data: ByteArray, /** Only lowered by tests. */ fewest: Int = 100_000): Lock {
        val text = String(data)
        if ((decodeOrNull<Versioned>(text) ?: throw BROKEN).version > 1) throw NEWER
        val header = decodeOrNull<Header>(text)?.takeIf { it.version == 1 } ?: throw BROKEN
        val kdf = header.kdf ?: throw BROKEN
        val key = header.wrapped_key ?: throw BROKEN
        fun bytes(text: String, count: Int) = decoded(text)?.takeIf { it.size == count } ?: throw BROKEN
        // A broken file must not keep the phone busy for hours.
        if (kdf.algorithm != "pbkdf2-sha256" || kdf.iterations !in fewest..10_000_000) throw BROKEN
        return Lock(bytes(kdf.salt, 16), kdf.iterations, bytes(key.nonce, 12), bytes(key.ciphertext, 32) + bytes(key.tag, 16))
    }

    /** Java itself takes only characters of ASCII for a password, so this is written out. */
    fun derive(password: String, salt: ByteArray, rounds: Int, active: () -> Unit = {}): ByteArray {
        val words = Normalizer.normalize(password, Normalizer.Form.NFC).toByteArray()
        // An empty key is refused, and means the same as one zero.
        val mac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(if (words.isEmpty()) ByteArray(1) else words, "HmacSHA256")) }
        mac.update(salt)
        var last = mac.doFinal(byteArrayOf(0, 0, 0, 1))
        val key = last.copyOf()
        for (round in 1 until rounds) {
            if (round % 4096 == 0) active()
            last = mac.doFinal(last)
            for (index in key.indices) key[index] = (key[index].toInt() xor last[index].toInt()).toByte()
        }
        words.fill(0)
        return key
    }

    /** The data key. Slow on purpose. */
    fun unlock(lock: Lock, password: String, active: () -> Unit = {}): ByteArray {
        val outer = derive(password, lock.salt, lock.rounds, active)
        try { return open(outer, lock.nonce, lock.sealed, 0, "SPKVAULT1".toByteArray()) ?: throw Problem("密码不对。", isPassword = true) } finally { outer.fill(0) }
    }

    private fun open(key: ByteArray, nonce: ByteArray, sealed: ByteArray, from: Int, more: ByteArray): ByteArray? = try {
        Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            updateAAD(more)
            doFinal(sealed, from, sealed.size - from)
        }
    } catch (_: GeneralSecurityException) { null }

    fun decrypt(data: ByteArray, id: String, key: ByteArray): ByteArray {
        if (data.size < 7 || !data.copyOf(6).contentEquals(MAGIC.copyOf(6))) throw DAMAGED
        if (data[6] in '2'.code..'9'.code) throw NEWER
        if (data[6] != MAGIC[6] || data.size < MAGIC.size + 12 + 16) throw DAMAGED
        return open(key, data.copyOfRange(MAGIC.size, MAGIC.size + 12), data, MAGIC.size + 12, MAGIC + id.toByteArray()) ?: throw DAMAGED
    }

    /** One article with everything that 1.0 put away with it. */
    fun article(plain: ByteArray): VaultArticle {
        val box = decodeOrNull<JsonObject>(String(plain)) ?: throw DAMAGED
        fun text(of: JsonObject, name: String) = (of[name] as? JsonPrimitive)?.takeIf { it.isString }?.content.orEmpty()
        val version = (box["version"] as? JsonPrimitive)?.takeIf { !it.isString }?.content?.toLongOrNull()
        if (text(box, "format") != "spark-vault-item" || version == null || version < 0) throw DAMAGED
        if (version > 1) throw NEWER
        val files = (box["files"] as? JsonArray).orEmpty().map { one ->
            val file = one as? JsonObject ?: throw DAMAGED
            val data = decoded(text(file, "data")) ?: throw DAMAGED
            val sum: JsonElement? = file["sha256"]
            if (sum is JsonPrimitive && sum.isString && sum.content.isNotEmpty() && sum.content != fingerprint(data)) throw DAMAGED
            NamedFile(text(file, "path"), data)
        }
        if (files.isEmpty()) throw DAMAGED
        val records = box["records"] as? JsonObject
        return VaultArticle(text(box, "title").ifEmpty { files[0].name.substringAfterLast('/').substringBeforeLast('.') }, text(box, "source"), text(box, "date"), text(box, "added_at"),
                            mapOf("clip" to "剪藏", "paper" to "论文", "feed" to "信息")[text(box, "kind")] ?: "文章", ArticleBlock.webAddress(text(box, "url")), files,
                            (records?.get("excerpts") as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.takeIf { one -> one.isString }?.content },
                            (records?.get("remark") as? JsonObject)?.let { text(it, "note") }.orEmpty())
    }

    private fun decoded(text: String): ByteArray? = try { Base64.getDecoder().decode(text) } catch (_: IllegalArgumentException) { null }
}

/** An opened article of the vault. It is only in memory. */
class VaultArticle internal constructor(val title: String, val source: String, val date: String, internal val added: String, val kind: String, val address: String?,
                                        private val files: List<NamedFile>, private val excerpts: List<String>, private val remark: String) {
    /** The text without its front matter, and below it what the person wrote. */
    internal val page: PageReader.Page
        get() {
            var text = SparkText.normalizeLineEndings(String(files[0].data).removePrefix("\uFEFF"))
            if (text.startsWith("---\n")) text.indexOf("\n---\n", 3).let { if (it > 0) text = text.substring(it + 5).trim('\n') }
            val own = listOf(remark to "读后感", excerpts.joinToString("\n\n---\n\n") to "摘录").filter { SparkText.hasVisibleText(it.first) }.joinToString("") { "\n\n## ${it.second}\n\n${it.first}" }
            return PageReader.Page(title, text + own, files = files.drop(1).map { NamedFile(it.name.substringAfterLast('/'), it.data) })
        }
}

/** The article on the page that all others are read on. It is known to nobody else, so nothing about the reading is kept. */
class VaultPage internal constructor(val page: ReaderPage, val state: ReaderPage.State, /** Files that the text does not show. */ val files: List<NamedFile>)

/** Only [Vault.article] opens one. */
suspend fun VaultArticle.on(connection: Connection): VaultPage {
    val found = page
    val shown = ReaderPage(ShelfItem(ResourceKind.DOC, "vault", title, 1, 0), connection)
    // 1.0 names a file in many ways, and only the last part is the same in all of them.
    val state = shown.glance(found).run { copy(files = object : Map<String, ByteArray> by files { override fun get(key: String) = files[key] ?: files[key.substringAfterLast('/')] }) }
    return VaultPage(shown, state, found.files.filter { !Unused.isPicture(it.name) || it.name !in found.text })
}

/**
 * 「保险箱」: articles that the person locked away in Spark 1.0, on this phone for reading only.
 *
 * The files stay encrypted as 1.0 wrote them. The key and the opened texts are only in memory and go when the vault is
 * locked. Nothing of it reaches the library, the search, a model or a service. Use it from the main thread only.
 */
class Vault(private val root: File, private val scope: CoroutineScope, private val background: CoroutineContext = Dispatchers.IO,
            /** Unix seconds, for the time that a wrong password costs. It has to go on when Spark is ended. */ private val now: () -> Long = { System.currentTimeMillis() / 1000 },
            /** Milliseconds that nobody can turn back, for the time out of sight. */ private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
            private val fewest: Int = 100_000) {
    data class Item(val name: String, val title: String, val source: String, val kind: String, val date: String, val isCopy: Boolean, /** Why it cannot be opened. */ val problem: String? = null, internal val added: String = "")
    data class State(val loaded: Boolean = false, /** Null when there is no vault on this phone. */ val count: Int? = null, val isOpen: Boolean = false, /** Null until all titles were read. */ val items: List<Item>? = null,
                     val busy: Boolean = false, val problem: String? = null)

    /** The files that a person chose, one after the other. */
    interface Source {
        class Entry(val name: String, val open: () -> InputStream?)
        fun entries(): Sequence<Entry>
    }

    @Serializable
    private data class Tries(val wrong: Int = 0, /** Unix seconds until which no password is tried. */ val until: Long = 0)

    private val folder = File(root, "Files")
    private val tries = File(root, "tries.json")
    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private var key: ByteArray? = null
    private var left: Long? = null
    private var closing: Job? = null
    private var reading: Job? = null
    /** Counts how often it was locked, so that an answer of before cannot open it again. */
    private var round = 0

    private suspend fun <T> disk(run: () -> T): T = withContext(background) { run() }
    private fun names(): List<String> = folder.list().orEmpty().filter { VaultFormat.id(it) != null }.sorted()

    suspend fun look() {
        val isBusy = state.value.busy
        val count = disk {
            val left = if (isBusy) emptyList() else root.listFiles().orEmpty().toList()
            // Spark was ended while it put the new files in the place of the old ones.
            if (!folder.exists()) left.firstOrNull { it.name.startsWith(".old-") }?.renameTo(folder)
            // What was left when Spark was ended while it brought files in.
            left.forEach { if (it.name.startsWith(".new-") || it.name.startsWith(".old-")) it.deleteRecursively() }
            if (File(folder, VaultFormat.HEADER).exists()) names().size else null
        }
        if (count == null) lock()
        _state.update { it.copy(loaded = true, count = count) }
    }

    /** Copies the encrypted files to this phone. What was there before is replaced only when all of the new ones are here. */
    suspend fun bring(source: Source): String? {
        if (state.value.busy) return "保险箱正忙，请稍后再放一次。"
        _state.update { it.copy(busy = true, problem = null) }
        val problem = disk {
            val making = File(root, ".new-" + UUID.randomUUID())
            try {
                making.makeFolder()
                var count = 0
                var total = 0L
                for (entry in source.entries()) {
                    if (entry.name != VaultFormat.HEADER && VaultFormat.id(entry.name) == null) continue
                    if (++count > MOST) return@disk "文件太多，最多 $MOST 个。"
                    val file = File(making, entry.name)
                    // The same name twice means two vaults, and only one of them fits the password.
                    if (file.exists()) return@disk "里面不止一个保险箱，请只选其中一个。"
                    val size = (entry.open() ?: throw IOException("unreadable")).use { input -> file.outputStream().use { copy(input, it) } } ?: return@disk "「${entry.name}」太大，没有放进来。"
                    total += size
                    if (total > ALL) return@disk "这些文件合计太大，没有放进来。"
                }
                val header = File(making, VaultFormat.HEADER).contents() ?: return@disk "没有找到 .vault.json。请选择 1.0 资料库里的「保险箱」文件夹，或它的压缩包。"
                VaultFormat.lock(header, fewest)
                if (count < 2) return@disk "这个保险箱里没有文章。"
                val old = File(root, ".old-" + UUID.randomUUID())
                if (folder.exists()) Files.move(folder.toPath(), old.toPath(), StandardCopyOption.ATOMIC_MOVE)
                try { Files.move(making.toPath(), folder.toPath(), StandardCopyOption.ATOMIC_MOVE) } catch (problem: IOException) {
                    if (old.exists()) old.renameTo(folder)
                    throw problem
                }
                old.deleteRecursively()
                null
            } catch (problem: VaultFormat.Problem) {
                problem.words
            } catch (_: ZipException) {
                "这个压缩包读不出来。"
            } catch (_: IOException) {
                "没有放进来，请检查剩余空间后再试一次。"
            } catch (_: SecurityException) {
                "这些文件不能读取。"
            } finally {
                making.deleteRecursively()
            }
        }
        if (problem == null) lock()
        _state.update { it.copy(busy = false, problem = problem) }
        look()
        return problem
    }

    private fun copy(input: InputStream, output: java.io.OutputStream): Long? {
        val part = ByteArray(65_536)
        var size = 0L
        while (true) {
            val count = input.read(part)
            if (count < 0) return size
            size += count
            if (size > ONE) return null
            output.write(part, 0, count)
        }
    }

    /** Takes the copy from this phone. The vault of 1.0 stays as it is. */
    suspend fun remove() {
        lock()
        disk { folder.deleteRecursively(); tries.delete() }
        look()
    }

    // Opening

    private fun tried(): Tries = try { tries.contents()?.let { decodeOrNull<Tries>(String(it)) } } catch (_: IOException) { null } ?: Tries()

    /** Seconds until a password may be tried again. */
    suspend fun wait(): Int = disk { waits(tried()) }

    // A clock that was turned back makes nobody wait longer than this number of tries costs.
    private fun waits(tried: Tries): Int = (tried.until - now()).coerceIn(0, cost(tried.wrong).toLong()).toInt()

    /** Returns true when it is open. */
    suspend fun unlock(password: String): Boolean {
        if (state.value.busy || password.isEmpty()) return false
        // Set before anything waits, so that two taps are one try.
        _state.update { it.copy(busy = true, problem = null) }
        val mine = round
        var problem: String? = null
        // Whoever leaves the page ends this at any point, and then another try must be possible.
        val found = try {
            val waits = wait()
            if (waits > 0) { problem = waiting(waits); null } else withContext(background) {
                val lock = VaultFormat.lock(File(folder, VaultFormat.HEADER).contents() ?: throw IOException(), fewest)
                VaultFormat.unlock(lock, password) { ensureActive() }
            }
        } catch (wrong: VaultFormat.Problem) {
            problem = wrong.words
            if (wrong.isPassword) {
                val count = disk { Tries((tried().wrong + 1).coerceIn(1, 1000)).let { new -> new.copy(until = now() + cost(new.wrong)).also { try { tries.replace(json.encodeToString(it).toByteArray()) } catch (_: IOException) {} } } }
                if (cost(count.wrong) > 0) problem += waiting(cost(count.wrong))
            }
            null
        } catch (_: IOException) { problem = "保险箱的文件读不出来。"; null } finally { _state.update { it.copy(busy = false) } }
        if (found == null) { _state.update { it.copy(problem = problem) }; return false }
        disk { tries.delete() }
        // It was locked or replaced meanwhile.
        if (mine != round) { found.fill(0); return false }
        open(found)
        return true
    }

    /** Opens it with the key that the phone kept behind a finger or a face. False when it does not fit any more. */
    suspend fun unlock(key: ByteArray): Boolean {
        val mine = round
        val fits = key.size == 32 && disk { names().any { name -> try { VaultFormat.decrypt(File(folder, name).readBytes(), VaultFormat.id(name)!!, key); true } catch (_: VaultFormat.Problem) { false } catch (_: IOException) { false } } }
        if (!fits || mine != round) return false
        open(key.copyOf())
        return true
    }

    /** For keeping behind a finger or a face. Null while it is locked. */
    fun copyOfKey(): ByteArray? = key?.copyOf()

    private fun open(new: ByteArray) {
        key = new
        _state.update { it.copy(isOpen = true, problem = null, items = null) }
        val mine = round
        reading = scope.launch {
            val items = withContext(background) {
                names().map { name ->
                    ensureActive()
                    try { read(name, new).let { Item(name, it.title, it.source, it.kind, it.date, VaultFormat.isConflict(name), added = it.added) } }
                    catch (problem: VaultFormat.Problem) { Item(name, VaultFormat.id(name)!!, "", "", "", VaultFormat.isConflict(name), problem.words) }
                    catch (_: IOException) { Item(name, VaultFormat.id(name)!!, "", "", "", VaultFormat.isConflict(name), "文件读不出来。") }
                }
                // The latest first, as in 1.0. Those that cannot be opened come last.
                .sortedWith(compareByDescending<Item> { it.added }.thenByDescending { VaultFormat.id(it.name) }.thenBy { it.isCopy })
            }
            if (mine == round) _state.update { it.copy(items = items) }
        }
    }

    private fun read(name: String, key: ByteArray): VaultArticle = VaultFormat.article(VaultFormat.decrypt(File(folder, name).readBytes(), VaultFormat.id(name)!!, key))

    /** Null when it was locked meanwhile or cannot be opened. */
    suspend fun article(name: String): VaultArticle? {
        val key = key ?: return null
        val mine = round
        val found = try { withContext(background) { read(name, key) } } catch (_: VaultFormat.Problem) { null } catch (_: IOException) { null }
        return found.takeIf { mine == round }
    }

    fun lock() {
        round += 1
        reading?.cancel()
        closing?.cancel()
        left = null
        key?.fill(0)
        key = null
        _state.update { it.copy(isOpen = false, items = null, problem = null) }
    }

    /** Spark went out of sight. A minute later the vault is locked. */
    fun leave() {
        if (key == null || left != null) return
        left = clock()
        closing = scope.launch { delay(AWAY); lock() }
    }

    /** Spark is seen again. The system may have held it still, so the time is counted once more. */
    fun back() {
        val since = left ?: return
        closing?.cancel()
        left = null
        if (clock() - since !in 0..AWAY) lock()
    }

    /** The files of a packed folder. */
    class Packed(private val open: () -> InputStream?) : Source {
        override fun entries(): Sequence<Source.Entry> = sequence {
            val zip = ZipInputStream(open() ?: throw IOException("unreadable"))
            zip.use {
                while (true) {
                    val entry = zip.nextEntry ?: break
                    // What the Mac adds beside every file.
                    if (entry.isDirectory || entry.name.startsWith("__MACOSX/")) continue
                    yield(Source.Entry(entry.name.substringAfterLast('/')) { object : java.io.FilterInputStream(zip) { override fun close() {} } })
                }
            }
        }
    }

    internal companion object {
        /** Milliseconds out of sight. */
        const val AWAY = 60_000L
        const val MOST = 5_000
        /** Bytes of one file and of all. 36 MB is the limit of 1.0 for a package. */
        const val ONE = 60_000_000L
        const val ALL = 4_000_000_000L

        /** Seconds that [wrong] passwords in a row cost: nothing at first, then half a minute, doubled up to ten. */
        fun cost(wrong: Int): Int = if (wrong < 5) 0 else (30 shl minOf(wrong - 5, 5)).coerceAtMost(600)
        fun waiting(seconds: Int) = "请 ${if (seconds >= 60) "${ceil(seconds / 60.0).toInt()} 分钟" else "$seconds 秒"}后再试。"
    }
}
