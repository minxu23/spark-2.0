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

enum class ReadingFlag(internal val key: String) { READ("read"), STARRED("starred"), LATER("later") }

/** A choice made on this phone and what the service said at that moment. */
@Serializable
data class LocalFlag(val value: Boolean, internal val was: Boolean = false, /** When the service took it over. A list that was asked for later knows better. */ internal val agreed: Long? = null,
                     /** It was sent, and perhaps arrived. */ internal val tried: Boolean = false)

/** Words that this phone and the service had in common, and those whose reply may have been lost. */
@Serializable
internal data class Agreement(val agreed: String = "", val sent: String? = null) {
    fun knows(text: String) = agreed == text || sent == text
}

@Serializable
internal data class SentPlace(val section: ReadingSection, val paragraph: Int)

/** What this phone knows about one article. A flag that was never touched here is null. */
@Serializable
@ConsistentCopyVisibility
data class ReadingRecord internal constructor(
    val places: Map<ReadingSection, ReadingPlace> = emptyMap(),
    val section: ReadingSection? = null,
    /** Unix seconds of the last reading here. */
    val moved: Long? = null,
    /** How much of the text lies above the screen, from 0 to 1. Only this phone knows it. */
    val part: Float? = null,
    /** When somebody last had it on the screen long enough to have read some of it. */
    internal val stayed: Long? = null,
    val read: LocalFlag? = null,
    val starred: LocalFlag? = null,
    val later: LocalFlag? = null,
    val highlights: List<Highlight> = emptyList(),
    /** Thoughts about the whole article. */
    val reflection: String = "",
    internal val remark: Agreement? = null,
    /** Highlights taken away here that the service may still have, with the notes it may have for them. */
    internal val removed: Map<String, List<String>> = emptyMap(),
    /** The number of the service's personal state when it was last read. */
    internal val version: Int? = null,
    /** The restore of the service that `version` belongs to, if there ever was one. */
    internal val restored: String? = null,
    /** The digest of the text that `seen` and `reported` belong to. The service counts anew for every text. */
    internal val text: String? = null,
    /** The number of the service's own reading state when this phone last moved. A higher one means that another device moved later. */
    internal val seen: Int = 0,
    /** The place has not reached the service. */
    internal val unsent: Boolean = false,
    /** The place this phone reported last. */
    internal val reported: SentPlace? = null,
    /** The places of the drafts that the service has from this phone. */
    internal val filed: Map<ReadingSection, Int> = emptyMap(),
    /** The account whose words the thoughts have, in the library of this phone. */
    internal val reflectionOrigin: String? = null,
    /** The page of each PDF where the person was, by the digest of the file. */
    internal val pages: Map<String, Int> = emptyMap(),
    internal val tagged: ArticleTags? = null,
    internal val drafts: Map<String, ParagraphDraft> = emptyMap(),
    /** How far the person read an article of their own Mac, on whichever device that was last. */
    internal val personalReading: MacShare.Reading? = null,
    /** It was read on here, and the Mac does not know yet. */
    internal val pendingReading: Boolean = false,
) {
    /** An article that was read here before both sides spoke of it has its place only. */
    internal fun readingForMac(now: Long): MacShare.Reading? = personalReading?.takeIf { it.isValid(now) }
        ?: part?.let { part -> moved?.let { MacShare.Reading(part.toDouble(), it * 1000) } }?.takeIf { it.isValid(now) }

    val hasNotes get() = highlights.isNotEmpty() || reflection.isNotEmpty()

    operator fun get(flag: ReadingFlag): LocalFlag? = when (flag) { ReadingFlag.READ -> read; ReadingFlag.STARRED -> starred; ReadingFlag.LATER -> later }

    internal fun with(flag: ReadingFlag, value: LocalFlag?) = when (flag) {
        ReadingFlag.READ -> copy(read = value)
        ReadingFlag.STARRED -> copy(starred = value)
        ReadingFlag.LATER -> copy(later = value)
    }

    internal val remarkWaits get() = reflection != remark?.agreed.orEmpty()
    /** Whether the service has yet to hear of something that a person did here on purpose. */
    internal val waits get() = ReadingFlag.entries.any { this[it]?.let { flag -> flag.agreed == null } == true } || remarkWaits || tagged?.waits == true || removed.isNotEmpty() || highlights.any { it.waits }

    /** Numbers of another text say nothing about this one. */
    internal fun of(text: String) = if (text == this.text) this else copy(text = text, seen = 0, reported = null)

    /** The service was set back to an older copy, or is another one, so what it had taken over may be missing there. */
    internal fun startedOver() = copy(read = read?.copy(agreed = null), starred = starred?.copy(agreed = null), later = later?.copy(agreed = null), remark = null, tagged = tagged?.startedOver(),
                                      highlights = highlights.map { it.copy(agreed = null) }, filed = emptyMap())

    companion object {
        /** As many characters as the service takes for the thoughts about one article. */
        const val REFLECTION_LIMIT = 4000
        /** So many seconds in front of a person make an article one that was read. */
        const val STAY = 20L
    }
}

/** The reading state of one person in one space, kept in one file on this phone. Use it from the main thread only. */
class ReadingStore internal constructor(folder: File?, internal val identity: Identity, private val scope: CoroutineScope,
                                        private val background: CoroutineContext = Dispatchers.IO) {
    @Serializable
    internal data class Identity(val service: String, val workspace: String, val member: String) {
        /** The address is left out, because a computer changes it with its network. */
        val file get() = fingerprint(listOf(service, workspace, member).joinToString("\n").toByteArray()) + ".json"
    }

    @Serializable
    private class Contents(val version: Int = 1, val identity: Identity, val records: Map<String, ReadingRecord>, val syncs: Boolean? = null,
                           val place: String? = null, val mark: String? = null)

    private val file = folder?.let { File(it, identity.file) }
    private val records = mutableMapOf<ShelfItem.Key, ReadingRecord>()
    private var loaded = false
    private var dirty = false
    /** The service that all this was agreed with. The names in [Identity] are only what a service says about itself. */
    private var place: String? = null
    /** Another one after this file was lost. Whoever compared the notes with others learns from it that nobody took them away. */
    internal var mark = java.util.UUID.randomUUID().toString()
        private set
    /** Told about every change that a person made on purpose. */
    internal var changed: ((ShelfItem.Key) -> Unit)? = null
    private var saving: Job? = null

    private val _problem = MutableStateFlow<String?>(null)
    /** Set while the file cannot be read or written. What was changed stays in memory and is tried again. */
    val problem: StateFlow<String?> = _problem.asStateFlow()
    private val _stamp = MutableStateFlow(0)
    /** Moves on with every change that a screen shows. Scrolling does not count. */
    val stamp: StateFlow<Int> = _stamp.asStateFlow()

    private val _syncs = MutableStateFlow<Boolean?>(null)
    /** Whether notes and places go to the service. Null while notes from another service wait for an answer. */
    val syncs: StateFlow<Boolean?> = _syncs.asStateFlow()

    init { load() }

    /** Never writes over a file it could not read: a newer Spark may have written it. */
    /** False while the file cannot be read, and then an empty record says nothing about what the person did. */
    internal fun isReadable() = load()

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
            _syncs.value = contents.syncs
            place = contents.place
            // An older Spark wrote none. The new one is only worth something once it is kept.
            contents.mark?.let { mark = it } ?: run { dirty = true }
        }
        loaded = true
        _problem.value = null
        _stamp.value += 1
        return true
    }

    /** Another service that calls itself the same gets nothing without a new question, and cannot take anything away. */
    internal fun meet(place: String) {
        if (!load() || place == this.place) return
        if (this.place != null) {
            for (key in records.keys.toList()) records[key] = records.getValue(key).startedOver()
            if (syncs.value == true && records.isNotEmpty()) _syncs.value = null
        }
        this.place = place
        dirty = true
        // A start in between must not take the new service for the old one.
        flush()
    }

    internal fun setSyncs(on: Boolean) {
        if (!load() || syncs.value == on) return
        _syncs.value = on
        dirty = true
        keep()
    }

    /** `item` is what the service listed. */
    internal fun set(flag: ReadingFlag, on: Boolean, item: ShelfItem) = change(item.key) {
        val old = it[flag]
        // What the service took over is what it says now.
        val was = if (old == null) item[flag] == true else if (old.agreed == null) old.was else old.value
        // Taking back 已读 is remembered, or the end of the text would set it again. So is what may have reached the service.
        val tried = old?.agreed == null && old?.tried == true
        it.with(flag, if (on == was && flag != ReadingFlag.READ && !tried) null else LocalFlag(on, was, tried = tried))
    }

    /** The quoted words leave with the access to the text. The person's own notes stay. */
    internal fun dropQuotes(key: ShelfItem.Key? = null) {
        for ((each, record) in records.toMap()) if ((key == null || key == each) && (record.highlights.any { it.quote != null } || record.drafts.isNotEmpty())) change(each, tells = false) {
            it.copy(highlights = it.highlights.map { mark -> mark.copy(quote = null) }, drafts = emptyMap())
        }
    }

    fun record(key: ShelfItem.Key): ReadingRecord = records[key] ?: EMPTY
    internal val all: Map<ShelfItem.Key, ReadingRecord> get() = records

    val noted get() = records.values.count { it.hasNotes }

    /** False when nothing was changed because the earlier state could not be read. [tells] is false for what the service said itself. */
    internal fun change(key: ShelfItem.Key, shows: Boolean = true, tells: Boolean = true, edit: (ReadingRecord) -> ReadingRecord): Boolean {
        if (!load()) return false
        val old = record(key)
        val new = edit(old)
        if (new == old) return true
        if (new == EMPTY) records.remove(key) else records[key] = new
        dirty = true
        if (shows) _stamp.value += 1
        keep()
        if (shows && tells) changed?.invoke(key)
        return true
    }

    val canClear get() = records.values.any { it.hasNotes || it.places.isNotEmpty() || it.pages.isNotEmpty() || it.drafts.isNotEmpty() || it.moved != null }

    internal fun clearReading(): Boolean {
        if (!load()) return false
        val kept = records.mapValues { (_, old) ->
            ReadingRecord(read = old.read, starred = old.starred, later = old.later, tagged = old.tagged)
        }.filterValues { it != EMPTY }
        val previous = mark
        mark = java.util.UUID.randomUUID().toString()
        saving?.cancel()
        saving = null
        if (!write(Copy(++number, kept, syncs.value, place))) {
            mark = previous
            told(false)
            return false
        }
        dirty = false
        records.clear()
        records.putAll(kept)
        told(true)
        touch()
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

    private class Copy(val number: Int, val records: Map<ShelfItem.Key, ReadingRecord>, val syncs: Boolean?, val place: String?)
    private var number = 0
    /** Held while the file is written. [written] is the newest copy in it. */
    private val writing = Any()
    private var written = 0

    private fun copy(): Copy {
        dirty = false
        number += 1
        return Copy(number, HashMap(records), syncs.value, place)
    }

    /** False when it cannot be stored. An older copy never replaces a newer one. */
    private fun write(copy: Copy): Boolean = synchronized(writing) {
        val place = file ?: return true
        if (copy.number <= written) return true
        try {
            place.parentFile.makeFolder()
            place.replace(json.encodeToString(Contents(identity = identity, records = copy.records.mapKeys { it.key.name }, syncs = copy.syncs, place = copy.place, mark = mark)).toByteArray())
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

    /** The other side of a merged list changed, so whoever shows this one looks again. */
    internal fun touch() { _stamp.value += 1 }

    /** Also with what was only opened since, which no list shows. */
    internal fun freshStates() = records.states()

    private var stated: Pair<Int, Map<String, LocalLibrary.State>>? = null

    private fun Map<ShelfItem.Key, ReadingRecord>.states() = entries.filter { it.key.kind == ResourceKind.DOC }.associate { (key, record) ->
        key.id to LocalLibrary.State(record.read?.value == true, record.starred?.value == true, record.later?.value == true,
                                     record.highlights.map { LocalLibrary.State.Mark(it.id, it.quote.orEmpty(), it.note) }, record.reflection,
                                     listOfNotNull(record.stayed, record.moved).maxOrNull(), (record.highlights.mapNotNull { it.origin } + listOfNotNull(record.reflectionOrigin) + record.tagged?.sources.orEmpty().values).toSet(), tags = record.tags)
    }

    internal companion object {
        private val EMPTY = ReadingRecord()

        /** The same for everyone whose access ended while nobody was connected, which leaves only their files. */
        fun dropQuotes(folder: File?, scope: CoroutineScope, except: Identity? = null) {
            for (file in folder?.listFiles().orEmpty()) {
                val identity = try { file.contents() } catch (_: IOException) { null }?.let { decodeOrNull<Contents>(String(it)) }?.identity ?: continue
                if (identity == except || file.name != identity.file) continue
                ReadingStore(folder, identity, scope).run { dropQuotes(); flush() }
            }
        }
    }
}
