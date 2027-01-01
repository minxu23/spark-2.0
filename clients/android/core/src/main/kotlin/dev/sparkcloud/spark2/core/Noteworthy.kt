package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable

// The same length-prefixed UTF-8 fields as ResearchArchive.fingerprint on Apple.
private fun watchKey(vararg fields: String): String = fingerprint(buildString {
    for (field in fields) append(field.toByteArray().size).append(':').append(field)
}.toByteArray())

@Serializable
internal class Noteworthy {
    enum class Change { added, revised, removed, withdrawn, granted }
    enum class Reason { followed, correction }

    @Serializable data class Item(val id: String, val material: String, val topic: String, val reason: Reason, val at: Long, val later: Long = 0)
    private val items = mutableListOf<Item>()
    private val seen = mutableSetOf<String>()

    fun take(kind: Change, id: String, at: Long, title: String = "", revision: String = "", origin: String? = null, topics: Set<String> = emptySet()) {
        when (kind) {
            Change.removed, Change.withdrawn -> items.removeAll { it.material == id }
            Change.revised, Change.granted -> Unit
            Change.added -> {
                val source = watchKey("noteworthy", "origin", origin ?: revision)
                val text = watchKey("noteworthy", "text", revision)
                val known = source in seen || text in seen
                val correction = text !in seen && listOf("更正", "勘误", "修正声明", "correction", "corrigendum", "erratum", "retraction")
                    .any { title.contains(it, ignoreCase = true) }
                // Even material passed over today can be reposted tomorrow.
                for (key in listOf(source, text)) {
                    seen.remove(key)
                    seen.add(key)
                }
                while (seen.size > 5000) seen.remove(seen.first())
                if (known && !correction) return
                val topic = topics.minOrNull() ?: return
                items.add(Item(watchKey("noteworthy", "item", id, revision), id, topic, if (correction) Reason.correction else Reason.followed, at))
                if (items.size > 200) items.removeAt(0)
            }
        }
    }

    fun decide(id: String, until: Long?) {
        val index = items.indexOfFirst { it.id == id }
        if (index < 0) return
        if (until == null) items.removeAt(index) else items[index] = items[index].copy(later = until)
    }

    fun due(now: Long, names: Set<String>) = items.filter { it.topic in names && it.later <= now }
        .sortedWith(compareByDescending<Item> { it.at }.thenByDescending { it.id })
}

/** The phone consumes each scan immediately. Store the directory and decisions together, without article text. */
class PhoneWatch internal constructor(private val library: LocalLibrary) {
    @Serializable private data class Entry(val stamp: String, val revision: String)
    @Serializable private class Record(
        val directory: Map<String, Entry>, val gone: Map<String, String>, val reminders: Noteworthy,
    )

    class Row(val id: String, val material: String, val title: String, val topic: String, val correction: Boolean) {
        val words get() = if (correction) "关注的「$topic」有更正" else "关注的「$topic」有新资料"
    }
    class State(val rows: List<Row> = emptyList(), val problem: String? = null)
    private val current = MutableStateFlow(State())
    val state = current.asStateFlow()
    private val file = File(library.root, "Brain/Noteworthy.json")
    private val lock = Mutex()
    private var record: Record? = null

    suspend fun check(names: Set<String>, now: Long = System.currentTimeMillis() / 1000) = withContext(Dispatchers.IO) {
        lock.withLock {
            val problem = "新资料没有核对完，稍后会再试。"
            try {
                val before = record ?: file.contents()?.let { decodeOrNull<Record>(String(it)) }
                val entries = library.all().filter { !it.archived && it.page == null && it.origin == null &&
                    it.category !in listOf("报告", "简报", "随手记", "笔记", "保险箱") }.associateBy { it.id }
                val previous = before?.directory.orEmpty()
                val directory = mutableMapOf<String, Entry>()
                val gone = before?.gone.orEmpty().toMutableMap()
                val added = mutableMapOf<String, Set<String>>()
                for ((id, entry) in entries) {
                    val stamp = watchKey("1", entry.rev.toString(), entry.title, entry.category)
                    val old = previous[id]
                    if (old?.stamp == stamp) {
                        directory[id] = old
                        continue
                    }
                    val text = LibraryText(entry, File(library.root, "Documents/$id")).parts()?.second.orEmpty()
                    if (text.isEmpty()) continue
                    directory[id] = Entry(stamp, watchKey("text", text))
                    // The first scan is a baseline. Only new arrivals need a topic search.
                    if (before == null || old != null || id in gone) continue
                    added[id] = if (minOf(entry.created, entry.updated) < now - 7 * 86400L) emptySet()
                        else names.filterTo(mutableSetOf()) { entry.title.contains(it, true) || text.contains(it, true) }
                }
                val reminders = before?.reminders ?: Noteworthy()
                for (id in previous.keys - directory.keys) {
                    gone[id] = previous.getValue(id).revision
                    reminders.take(Noteworthy.Change.removed, id, now)
                }
                // A move can give the same text a new library ID.
                val moved = gone.values.toSet()
                for ((id, topics) in added) {
                    val entry = entries.getValue(id)
                    val revision = directory.getValue(id).revision
                    if (revision !in moved) reminders.take(Noteworthy.Change.added, id, now, entry.title,
                        revision, entry.link?.let(WebAddress::identity), topics)
                }
                gone.keys.removeAll(directory.keys)
                val rows = reminders.due(now, names).map {
                    Row(it.id, it.material, entries.getValue(it.material).title, it.topic, it.reason == Noteworthy.Reason.correction)
                }
                record = Record(directory, gone, reminders)
                if (before == null || directory != previous || current.value.problem != null) save(rows)
                else current.value = State(rows)
            } catch (_: IOException) {
                current.value = State(problem = problem)
            } catch (_: LocalLibrary.Problem) {
                current.value = State(problem = problem)
            }
        }
    }

    suspend fun decide(row: Row, until: Long? = null) = withContext(Dispatchers.IO) {
        lock.withLock {
            record!!.reminders.decide(row.id, until)
            save(current.value.rows.filterNot { it.id == row.id })
        }
    }

    private fun save(rows: List<Row>) {
        current.value = try {
            file.parentFile!!.makeFolder()
            file.replace(json.encodeToString(record!!).toByteArray())
            State(rows)
        } catch (_: IOException) {
            State(rows, "关注记录没有保存，请检查存储空间。")
        }
    }
}
