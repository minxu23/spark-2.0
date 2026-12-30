package dev.sparkcloud.spark2.core

import java.io.File
import java.io.InputStream
import java.time.LocalDate
import java.time.format.DateTimeParseException
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
data class Introduction(
    @SerialName("介绍") val about: String = "",
    @SerialName("近期话题") val topics: String = "",
    @SerialName("会期") val held: String = "",
    @SerialName("开始") val start: String = "",
    @SerialName("地点") val place: String = "",
    @SerialName("重点") val focus: String = "",
) {
    private val day get() = if (start.isEmpty()) null else try {
        LocalDate.parse(start).takeIf { it.year in 1..9999 }
    } catch (_: DateTimeParseException) { null }

    private fun year(name: String) = day?.year ?: Regex("""(?<![0-9])20[0-9]{2}(?![0-9])""").find(name)?.value?.toInt()
    fun order(name: String): Int {
        day?.let { return it.year * 10000 + it.monthValue * 100 + it.dayOfMonth }
        val month = held.substringBefore("月", "").toIntOrNull()?.takeIf { it in 1..12 } ?: return 0
        return (year(name) ?: return 0) * 10000 + month * 100
    }
    fun date(name: String, now: Int = LocalDate.now().year): String {
        if (held.isBlank()) return day?.toString().orEmpty()
        val y = year(name)
        return if (y == null || y == now || held.startsWith(y.toString())) held else "${y}年$held"
    }
}

@Serializable
internal data class Introductions(
    @SerialName("节目") val shows: Map<String, Introduction> = emptyMap(),
    @SerialName("会议") val meetings: Map<String, Introduction> = emptyMap(),
    @SerialName("合并") val merged: Map<String, String> = emptyMap(),
) {
    companion object {
        const val FILE = "播客和会议介绍.json"
        private const val LIMIT = 1024 * 1024

        fun bytes(input: InputStream): ByteArray {
            val buffer = ByteArray(LIMIT + 1)
            var size = 0
            while (size < buffer.size) {
                val n = input.read(buffer, size, buffer.size - size)
                if (n < 0) break
                require(n > 0)
                size += n
            }
            require(size in 1..LIMIT)
            return buffer.copyOf(size)
        }

        fun parse(bytes: ByteArray): Introductions {
            require(bytes.size in 1..LIMIT)
            val text = bytes.decodeToString(throwOnInvalidSequence = true).removePrefix("\uFEFF")
            val data = json.decodeFromString<Introductions>(text)
            require(data.shows.isNotEmpty() || data.meetings.isNotEmpty() || data.merged.isNotEmpty())
            require((data.shows.keys + data.meetings.keys + data.merged.keys + data.merged.values).none { it.isBlank() || it.length > 512 })
            for (entry in data.shows.values + data.meetings.values) {
                require(listOf(entry.about, entry.topics, entry.held, entry.start, entry.place, entry.focus).all { it.length <= 8192 })
            }
            val resolved = mutableMapOf<String, String>()
            for (source in data.merged.keys) {
                val path = mutableSetOf<String>()
                var target = source
                while (target in data.merged && target !in resolved) {
                    require(path.add(target))
                    target = data.merged.getValue(target)
                }
                val name = resolved[target] ?: target
                for (alias in path) resolved[alias] = name
            }
            return data.copy(merged = resolved)
        }

        fun read(root: File): Introductions {
            val file = File(root, FILE)
            if (!file.isFile) return Introductions()
            return try { parse(file.inputStream().use(::bytes)) } catch (_: Exception) { Introductions() }
        }
    }
}
