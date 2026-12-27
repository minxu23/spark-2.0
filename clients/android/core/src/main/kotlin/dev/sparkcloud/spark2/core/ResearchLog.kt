package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json

/**
 * The log of a research project, as the phone and the Mac hand it to each other: one commit per line, known by its id.
 *
 * Lines travel as they are written, so that nothing is lost that one side does not know yet. These are the rules of `ResearchLog.swift`.
 */
internal object ResearchLog {
    @Serializable
    private class Head(val version: Int, val id: String, val at: Long, val items: List<kotlinx.serialization.json.JsonObject>)

    private val format = Json { ignoreUnknownKeys = true }

    /** Null for a line that is torn, broken or written by a newer version. */
    fun id(line: ByteArray): String? = try {
        format.decodeFromString<Head>(line.decodeToString(throwOnInvalidSequence = true)).takeIf { it.version == 1 }?.id
    } catch (_: SerializationException) { null } catch (_: IllegalArgumentException) { null } catch (_: CharacterCodingException) { null }

    /** Stands for the words of a line, which the Mac writes anew when passages of a withdrawn material are deleted. */
    fun mark(line: ByteArray): String = fingerprint(line).take(16)

    private fun split(data: ByteArray): List<ByteArray> {
        val lines = mutableListOf<ByteArray>()
        var from = 0
        for (at in 0..data.size) if (at == data.size || data[at] == '\n'.code.toByte()) {
            if (at > from) lines += data.copyOfRange(from, at)
            from = at + 1
        }
        return lines
    }

    class Line(val id: String, val data: ByteArray)

    /** The readable lines of a log by their ids, in the order in which they stand. The first of an id counts. */
    fun lines(data: ByteArray): List<Line> {
        val seen = HashSet<String>()
        return split(data).mapNotNull { line -> id(line)?.takeIf(seen::add)?.let { Line(it, line) } }
    }

    /**
     * The log with those of [incoming] that it lacks. [replacing] also takes a line that reads otherwise, which only the side that
     * rewrites lines is asked for. Every other line stays as it is, also one that cannot be read. Null when nothing changes.
     */
    fun merge(data: ByteArray, incoming: List<ByteArray>, replacing: Boolean): ByteArray? {
        val lines = split(data).toMutableList()
        val places = HashMap<String, Int>()
        lines.forEachIndexed { index, line -> id(line)?.let { places.putIfAbsent(it, index) } }
        var changed = false
        for (line in incoming) {
            if ('\n'.code.toByte() in line) continue
            val id = id(line) ?: continue
            val at = places[id]
            if (at != null) {
                if (!replacing || lines[at].contentEquals(line)) continue
                lines[at] = line
            } else {
                places[id] = lines.size
                lines += line
            }
            changed = true
        }
        if (!changed) return null
        val all = java.io.ByteArrayOutputStream()
        for (line in lines) { all.write(line); all.write('\n'.code) }
        return all.toByteArray()
    }
}
