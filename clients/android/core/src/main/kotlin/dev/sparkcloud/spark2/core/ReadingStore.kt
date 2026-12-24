package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString

/** Where one draft was left. The seal finds the paragraph again after an edit. */
@Serializable
data class ReadingPlace(val paragraph: Int, val seal: PassageSeal, /** Characters of a very long paragraph above the screen. */ val offset: Int = 0)

enum class ReadingFlag { READ, STARRED, LATER }

/** What this phone knows about one article. A flag that was never touched here is null. */
@Serializable
data class ReadingRecord(
    val places: Map<ReadingSection, ReadingPlace> = emptyMap(),
    val section: ReadingSection? = null,
    /** Unix seconds of the last reading here. */
    val moved: Long? = null,
    val read: Boolean? = null,
    val starred: Boolean? = null,
    val later: Boolean? = null,
    val highlights: List<Highlight> = emptyList(),
    /** Thoughts about the whole article. */
    val reflection: String = "",
) {
    val hasNotes get() = highlights.isNotEmpty() || reflection.isNotEmpty()

    operator fun get(flag: ReadingFlag): Boolean? = when (flag) { ReadingFlag.READ -> read; ReadingFlag.STARRED -> starred; ReadingFlag.LATER -> later }

    internal fun with(flag: ReadingFlag, on: Boolean) = when (flag) {
        ReadingFlag.READ -> copy(read = on)
        ReadingFlag.STARRED -> copy(starred = on)
        ReadingFlag.LATER -> copy(later = on)
    }

    companion object {
        /** As many characters as the service takes for the thoughts about one article. */
        const val REFLECTION_LIMIT = 4000
    }
}

/** The reading state of one person in one space, kept in one file on this phone. Use it from the main thread only. */
class ReadingStore internal constructor(folder: File?, private val identity: Identity, private val scope: CoroutineScope,
                                        private val background: CoroutineContext = Dispatchers.IO) {
    @Serializable
    internal data class Identity(val service: String, val workspace: String, val member: String) {
        /** The address is left out, because a computer changes it with its network. */
        val file get() = fingerprint(listOf(service, workspace, member).joinToString("\n").toByteArray()) + ".json"
    }

    @Serializable
    private class Contents(val version: Int = 1, val identity: Identity, val records: Map<String, ReadingRecord>)

    private val file = folder?.let { File(it, identity.file) }
    private val records = mutableMapOf<ShelfItem.Key, ReadingRecord>()
    private var loaded = false
    private var dirty = false
    private var saving: Job? = null

    private val _problem = MutableStateFlow<String?>(null)
    /** Set while the file cannot be read or written. What was changed stays in memory and is tried again. */
    val problem: StateFlow<String?> = _problem.asStateFlow()
    private val _stamp = MutableStateFlow(0)
    /** Moves on with every change that a screen shows. Scrolling does not count. */
    val stamp: StateFlow<Int> = _stamp.asStateFlow()

    init { load() }

    /** Never writes over a file it could not read: a newer Spark may have written it. */
    private fun load(): Boolean {
        if (loaded) return true
        val data = try { file?.contents() } catch (_: IOException) {
            _problem.value = "这台手机上的笔记和进度暂时读不出来，内容还在。请稍后再试。"
            return false
        }
        if (data != null) {
            val contents = decodeOrNull<Contents>(String(data))
            if (contents == null || contents.version != 1 || contents.identity != identity) {
                _problem.value = "这台手机上的笔记和进度读不出来，文件已原样保留。请更新 Spark 后再试。"
                return false
            }
            for ((name, record) in contents.records) ShelfItem.Key.of(name)?.let { records[it] = record }
        }
        loaded = true
        _problem.value = null
        _stamp.value += 1
        return true
    }

    fun record(key: ShelfItem.Key): ReadingRecord = records[key] ?: EMPTY
    internal val all: Map<ShelfItem.Key, ReadingRecord> get() = records

    /** False when nothing was changed because the earlier state could not be read. */
    internal fun change(key: ShelfItem.Key, shows: Boolean = true, edit: (ReadingRecord) -> ReadingRecord): Boolean {
        if (!load()) return false
        val old = record(key)
        val new = edit(old)
        if (new == old) return true
        if (new == EMPTY) records.remove(key) else records[key] = new
        dirty = true
        if (shows) _stamp.value += 1
        keep()
        return true
    }

    /** Writes soon, and once for many changes. */
    private fun keep() {
        if (saving?.isActive == true) return
        saving = scope.launch {
            delay(1000)
            if (!dirty) return@launch
            // With thousands of notes this takes longer than one picture of the screen may.
            val now = copy()
            val isWritten = withContext(background) { write(now) }
            val isChanged = dirty
            told(isWritten)
            saving = null
            if (isChanged) keep()
        }
    }

    private class Copy(val number: Int, val records: Map<ShelfItem.Key, ReadingRecord>)
    private var number = 0
    /** Held while the file is written. [written] is the newest copy in it. */
    private val writing = Any()
    private var written = 0

    private fun copy(): Copy {
        dirty = false
        number += 1
        return Copy(number, HashMap(records))
    }

    /** False when it cannot be stored. An older copy never replaces a newer one. */
    private fun write(copy: Copy): Boolean = synchronized(writing) {
        val place = file ?: return true
        if (copy.number <= written) return true
        try {
            place.parentFile.makeFolder()
            place.replace(json.encodeToString(Contents(identity = identity, records = copy.records.mapKeys { it.key.name })).toByteArray())
            written = copy.number
            true
        } catch (_: IOException) { false }
    }

    private fun told(isWritten: Boolean) {
        if (!isWritten) dirty = true
        _problem.value = if (isWritten) null else "笔记和进度没有存进这台手机。请检查剩余空间，先不要关闭 Spark。"
    }

    /** Writes at once, before the app is put away. */
    fun flush() {
        saving?.cancel()
        saving = null
        // Also what is on its way, because the app may end before it arrives.
        if (load() && file != null && (dirty || number > synchronized(writing) { written })) told(write(copy()))
    }

    /** The choices and notes of the person, by article, for the lists of the library. */
    internal fun states(): Map<String, LocalLibrary.State> {
        // Asked for with every page of a list. Places alone change nothing here.
        val now = stamp.value
        stated?.let { (at, states) -> if (at == now) return states }
        return records.states().also { stated = now to it }
    }

    private var stated: Pair<Int, Map<String, LocalLibrary.State>>? = null

    private fun Map<ShelfItem.Key, ReadingRecord>.states() = entries.filter { it.key.kind == ResourceKind.DOC }.associate { (key, record) ->
        key.id to LocalLibrary.State(record.read == true, record.starred == true, record.later == true,
                                     record.highlights.map { LocalLibrary.State.Mark(it.id, it.quote.orEmpty(), it.note) }, record.reflection)
    }

    private companion object { val EMPTY = ReadingRecord() }
}
