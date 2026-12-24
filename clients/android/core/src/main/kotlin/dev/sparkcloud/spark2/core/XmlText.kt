package dev.sparkcloud.spark2.core

import java.nio.charset.Charset
import java.nio.charset.IllegalCharsetNameException
import java.nio.charset.UnsupportedCharsetException

/**
 * Reads the marks of an XML file one after the other. The parsers of Android and of the tests differ in what they forgive,
 * and this one never follows what a file declares about itself.
 */
internal object XmlText {
    interface Reader {
        fun start(name: String, attributes: Map<String, String>)
        fun text(words: String)
        fun end(name: String)
    }

    /** Null when the file declares entities of its own, which can grow without end and which no feed needs. */
    fun decoded(data: ByteArray): String? {
        val text = String(data, charset(data)).trimStart('\uFEFF', ' ', '\t', '\n', '\u000B', '\u000C', '\r')
        if ("<!ENTITY" in text) return null
        // Browsers and other readers forgive control characters.
        val isPlain = text.none { it < ' ' && it != '\n' && it != '\t' }
        return if (isPlain) text else SparkText.normalizeLineEndings(text).filter { it >= ' ' || it == '\n' || it == '\t' }
    }

    private val ENCODING = Regex("""^\s*<\?xml[^>]{0,100}\sencoding\s*=\s*["']([A-Za-z0-9._-]{1,40})["']""")

    private fun charset(data: ByteArray): Charset {
        fun at(place: Int) = data.getOrElse(place) { 1 }.toInt() and 255
        if (at(0) == 0xFE && at(1) == 0xFF || at(0) == 0 && at(1) != 0) return Charsets.UTF_16BE
        if (at(0) == 0xFF && at(1) == 0xFE || at(0) != 0 && at(1) == 0) return Charsets.UTF_16LE
        val name = ENCODING.find(String(data, 0, minOf(data.size, 300), Charsets.ISO_8859_1))?.groupValues?.get(1) ?: return Charsets.UTF_8
        // Without empty bytes it cannot have two for every letter.
        if (name.startsWith("utf-16", ignoreCase = true) || name.startsWith("ucs-2", ignoreCase = true)) return Charsets.UTF_8
        return try { Charset.forName(name) } catch (_: IllegalCharsetNameException) { Charsets.UTF_8 } catch (_: UnsupportedCharsetException) { Charsets.UTF_8 }
    }

    /** False when there is a mistake. What came before it was read. */
    fun read(text: String, reader: Reader): Boolean {
        val open = mutableListOf<String>()
        var place = 0
        while (true) {
            val mark = text.indexOf('<', place)
            if (mark < 0) return false
            if (mark > place && open.isNotEmpty()) reader.text(FeedText.entities(text.substring(place, mark)))
            fun after(end: String, from: Int) = text.indexOf(end, from).let { if (it < 0) -1 else it + end.length }
            place = when {
                text.startsWith("<!--", mark) -> after("-->", mark + 4)
                text.startsWith("<![CDATA[", mark) -> after("]]>", mark + 9).also { if (it > 0 && open.isNotEmpty()) reader.text(text.substring(mark + 9, it - 3)) }
                text.startsWith("<?", mark) -> after("?>", mark + 2)
                text.startsWith("<!", mark) -> {
                    val end = text.indexOf('>', mark)
                    val inner = if (end < 0) -1 else text.substring(mark, end).indexOf('[').let { if (it < 0) -1 else mark + it }
                    if (inner in 0 until end) after("]", inner).let { if (it < 0) -1 else after(">", it) } else if (end < 0) -1 else end + 1
                }
                text.startsWith("</", mark) -> {
                    val end = text.indexOf('>', mark)
                    if (end < 0 || open.lastOrNull() != text.substring(mark + 2, end).trimEnd()) return false
                    reader.end(open.removeAt(open.lastIndex))
                    if (open.isEmpty()) return true
                    end + 1
                }
                else -> element(text, mark + 1, open, reader).also { if (it > 0 && open.isEmpty()) return true }
            }
            if (place < 0) return false
        }
    }

    /** Returns the place behind it, or -1. */
    private fun element(text: String, start: Int, open: MutableList<String>, reader: Reader): Int {
        var place = start
        fun word(): String {
            val from = place
            while (place < text.length && !text[place].isWhitespace() && text[place] !in "=/><\"'") place += 1
            return text.substring(from, place)
        }
        fun space() { while (place < text.length && text[place].isWhitespace()) place += 1 }
        val name = word()
        if (name.isEmpty()) return -1
        val attributes = mutableMapOf<String, String>()
        while (true) {
            space()
            val next = text.getOrNull(place) ?: return -1
            if (next == '>' || next == '/') {
                val isEmpty = next == '/'
                if (isEmpty && text.getOrNull(place + 1) != '>') return -1
                reader.start(name, attributes)
                if (isEmpty) reader.end(name) else open += name
                return place + if (isEmpty) 2 else 1
            }
            val key = word()
            space()
            if (key.isEmpty() || text.getOrNull(place) != '=') return -1
            place += 1
            space()
            val quote = text.getOrNull(place)?.takeIf { it == '"' || it == '\'' } ?: return -1
            val end = text.indexOf(quote, place + 1)
            if (end < 0) return -1
            attributes[key] = FeedText.entities(text.substring(place + 1, end))
            place = end + 1
        }
    }
}
