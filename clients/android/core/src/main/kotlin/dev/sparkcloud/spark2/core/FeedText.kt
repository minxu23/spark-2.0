package dev.sparkcloud.spark2.core

import java.util.concurrent.ConcurrentHashMap
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** The HTML inside a feed as the Markdown that the reading page shows. The rules are those of `FeedText.swift`. */
internal object FeedText {
    private sealed interface Kind {
        data object Text : Kind
        data class Link(val address: String) : Kind
        data object Quote : Kind
        data object Code : Kind
        data object Bold : Kind
    }

    private class Open(val kind: Kind) { val text = StringBuilder() }
    private class Tag(val start: Int, val end: Int, val name: String, val isEnd: Boolean, val more: String)

    private val BLOCKS = setOf("p", "div", "section", "article", "header", "footer", "figure", "figcaption", "table", "tr", "ul", "ol",
                               "dl", "dd", "dt", "center", "main", "aside", "h1", "h2", "h3", "h4", "h5", "h6", "hr")
    private val SKIPPED = setOf("script", "style", "noscript", "svg", "iframe", "form", "button", "select", "textarea", "template", "nav")
    /** At most this much of one text is read. */
    private const val LIMIT = 1_000_000
    /** The text may become longer than the page, because every link is written out. */
    private const val MOST = 2_000_000
    /** A longer address leads nowhere, and written out for every link it would fill the memory. */
    const val ADDRESS = 2000
    /** Deeper marks are read as if they were not there. Without a limit a small hostile text grows without end. */
    private const val DEPTH = 64
    private const val QUOTES = 8
    private val MARK = Regex("<[A-Za-z/!]")
    private val FACE = Regex("emoji|smiley")

    /** The marks one after the other. Each character is passed over twice at most, whatever is left open. */
    private fun tags(html: String) = sequence {
        var place = 0
        // A mark or a quotation that never ends would take the rest of the text with it, so from there on only plain marks count.
        var isPlain = false
        while (true) {
            val start = html.indexOf('<', place)
            if (start < 0) break
            if (!isPlain && html.startsWith("<!--", start)) {
                val end = html.indexOf("-->", start + 4)
                if (end < 0) { isPlain = true; place = start; continue }
                place = end + 3
                yield(Tag(start, place, "", false, ""))
                continue
            }
            var next = start + 1
            val isEnd = html.getOrNull(next) == '/'
            if (isEnd) next += 1
            val from = next
            fun isLetter(char: Char) = char in 'a'..'z' || char in 'A'..'Z'
            while (next < html.length && (isLetter(html[next]) || next > from && (html[next] in '0'..'9' || html[next] == '-'))) next += 1
            if (next == from) { place = start + 1; continue }
            val more = next
            var quote: Char? = null
            while (next < html.length) {
                val char = html[next]
                if (quote != null) { if (char == quote) quote = null }
                else if (char == '>' || isPlain && char == '<') break
                else if (!isPlain && (char == '"' || char == '\'')) quote = char
                next += 1
            }
            if (next >= html.length) {
                if (isPlain) break
                isPlain = true
                place = start
                continue
            }
            if (html[next] == '<') { place = next; continue }
            place = next + 1
            yield(Tag(start, place, html.substring(from, more).lowercase(), isEnd, html.substring(more, next)))
        }
    }

    /** Every room between two words as one space. */
    private fun squeezed(text: String): StringBuilder {
        val result = StringBuilder(text.length)
        for (char in text) if (!char.isWhitespace()) result.append(char) else if (!result.endsWith(' ')) result.append(' ')
        return result
    }

    fun markdown(html: String, base: HttpUrl?): String {
        if (html.length > LIMIT) return ""
        // Show notes are often plain lines.
        if (!MARK.containsMatchIn(html)) return tidy(entities(html).lineSequence().map { it.trim() }.filter { it.isNotEmpty() }.joinToString("\n\n"))
        // An address of a hundred thousand letters would be taken apart again for every link. Its folder leads to the same places.
        val near = if (base == null || base.toString().length <= ADDRESS) base else base.resolve(".")?.takeIf { it.toString().length <= ADDRESS }
        val open = mutableListOf(Open(Kind.Text))
        val lists = mutableListOf<String>()
        var hidden: Pair<String, Int>? = null
        var code = 0
        var last = 0

        fun now() = open.last().text
        fun endBlock() {
            val text = now()
            if (text.isNotEmpty() && !text.endsWith("\n\n")) text.append(if (text.endsWith("\n")) "\n" else "\n\n")
        }
        fun write(raw: String) {
            if (hidden != null || raw.isEmpty()) return
            val text = entities(raw)
            if (code > 0) { now().append(text); return }
            val words = squeezed(text)
            val before = now()
            if ((before.isEmpty() || before.endsWith('\n') || before.endsWith(' ')) && words.startsWith(' ')) words.deleteCharAt(0)
            before.append(words)
        }
        /** Ends the innermost element of this kind and everything that the page left open inside it. */
        fun close(matches: (Kind) -> Boolean) {
            val start = open.indexOfLast { matches(it.kind) }
            if (start < 0) return
            while (open.size > start) {
                val ended = open.removeAt(open.lastIndex)
                val inner = ended.text.trim().toString()
                val trail = if (ended.text.endsWith(' ')) " " else ""
                when (val kind = ended.kind) {
                    Kind.Text -> now().append(ended.text)
                    is Kind.Link -> now().append(if (inner.isEmpty() || kind.address.isEmpty() || '\n' in inner || "](" in inner) ended.text
                        else "[" + inner.replace('[', '（').replace(']', '）') + "](<${kind.address}>)" + trail)
                    Kind.Bold -> now().append(if (inner.isEmpty() || '\n' in inner || "**" in inner || inner.startsWith("![")) ended.text else "**$inner**$trail")
                    Kind.Code -> now().append(if (inner.isEmpty() || '`' in inner || '\n' in inner) ended.text else "`$inner`$trail")
                    Kind.Quote -> {
                        endBlock()
                        if (inner.isNotEmpty()) now().append(inner.split('\n').joinToString("\n") { "> $it" })
                        endBlock()
                    }
                }
            }
        }
        fun begin(kind: Kind) { if (open.size < DEPTH) open += Open(kind) }

        for (tag in tags(html)) {
            write(html.substring(last, tag.start))
            last = tag.end
            if (open.any { it.text.length > MOST }) return ""
            if (tag.name.isEmpty()) continue
            val isAlone = tag.more.endsWith("/")
            val inside = hidden
            if (inside != null) {
                val depth = inside.second + if (tag.name != inside.first) 0 else if (tag.isEnd) -1 else if (isAlone) 0 else 1
                hidden = if (depth > 0) inside.first to depth else null
                continue
            }
            if (tag.name in SKIPPED) {
                if (!tag.isEnd && !isAlone) hidden = tag.name to 1
                continue
            }
            when (tag.name) {
                "br" -> now().append("\n")
                "h1", "h2", "h3", "h4", "h5", "h6" -> {
                    endBlock()
                    if (!tag.isEnd) now().append(if (tag.name <= "h2") "## " else "### ")
                }
                "hr" -> { endBlock(); now().append("---"); endBlock() }
                "img" -> {
                    val alt = attribute("alt", tag.more).orEmpty().split('[', ']', ' ', '\n', '\t', '\r', '\u00a0', '\u3000').filter { it.isNotEmpty() }.joinToString(" ")
                    // Faces stand in the text. What is as small as a point only counts readers.
                    if (attribute("class", tag.more)?.let(FACE::containsMatchIn) == true) { write(alt); continue }
                    if (code > 0 || listOf("width", "height").any { (attribute(it, tag.more)?.toIntOrNull() ?: 40) < 40 }) continue
                    val address = attribute("src", tag.more)?.let { absolute(it, near) }?.takeIf { it.isHttps } ?: continue
                    val picture = "![$alt](<$address>)"
                    if (lists.isNotEmpty()) { now().append(picture); continue }
                    // It stands alone, so the link or the bold words around it end before it and go on after it.
                    val around = mutableListOf<Kind>()
                    while (open.last().kind.let { it != Kind.Text && it != Kind.Quote }) {
                        val kind = open.last().kind
                        around += kind
                        close { it == kind }
                    }
                    val mark = listOf("### ", "## ").firstOrNull { now().endsWith(it) }.orEmpty()
                    now().setLength(now().length - mark.length)
                    endBlock()
                    now().append(picture)
                    endBlock()
                    now().append(mark)
                    around.asReversed().forEach(::begin)
                }
                "pre" -> if (tag.isEnd && code > 0) { code -= 1; now().append("\n```"); endBlock() } else if (!tag.isEnd) { endBlock(); code += 1; now().append("```\n") }
                "strong", "b" -> if (tag.isEnd) close { it == Kind.Bold } else if (code == 0) begin(Kind.Bold)
                "code" -> if (tag.isEnd) close { it == Kind.Code } else if (code == 0) begin(Kind.Code)
                "a" -> if (tag.isEnd) close { it is Kind.Link } else if (code == 0) begin(Kind.Link(attribute("href", tag.more)?.let { absolute(it, near) }?.toString().orEmpty()))
                "blockquote" -> if (tag.isEnd) close { it == Kind.Quote } else { endBlock(); if (open.count { it.kind == Kind.Quote } < QUOTES) begin(Kind.Quote) }
                "ul", "ol" -> {
                    if (tag.isEnd) lists.removeLastOrNull() else if (lists.size < DEPTH) lists += tag.name
                    if (lists.isEmpty() || !tag.isEnd && lists.size == 1) endBlock()
                }
                "li" -> if (!tag.isEnd) {
                    if (now().isNotEmpty() && !now().endsWith("\n")) now().append("\n")
                    now().append("  ".repeat((lists.size - 1).coerceIn(0, 8))).append(if (lists.lastOrNull() == "ol") "1. " else "- ")
                }
                "td", "th" -> if (!tag.isEnd && !now().endsWith("\n")) now().append("　")
                // A paragraph inside a list item would tear it from its mark.
                else -> if (tag.name in BLOCKS && (lists.isEmpty() || tag.name != "p" && tag.name != "div")) endBlock()
            }
        }
        write(html.substring(last))
        while (open.size > 1) { val kind = open.last().kind; close { it == kind } }
        if (code > 0) now().append("\n```")
        return PagePictures.apart(tidy(open[0].text.toString()))
    }

    fun absolute(address: String, base: HttpUrl?): HttpUrl? =
        if (address.length > ADDRESS) null else (if (base == null) address.toHttpUrlOrNull() else base.resolve(address))?.takeIf { it.toString().length <= ADDRESS }

    private val patterns = ConcurrentHashMap<String, Regex>()

    fun attribute(name: String, attributes: String): String? {
        val pattern = patterns.getOrPut(name) { Regex("(?:^|\\s)$name\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))", RegexOption.IGNORE_CASE) }
        val found = pattern.find(attributes) ?: return null
        return entities(found.groupValues.drop(1).joinToString("")).trim()
    }

    private val EMPTY_MARK = Regex("#{1,6}|\\s*(?:-|1\\.)")
    private val GAPS = Regex("\n{3,}")

    private fun tidy(text: String): String {
        var isCode = false
        return text.split('\n').joinToString("\n") { line ->
            if (line.startsWith("```")) { isCode = !isCode; line }
            else if (isCode) line
            else line.trimEnd().let { if (it.length < 20 && EMPTY_MARK.matches(it)) "" else it }
        }.replace(GAPS, "\n\n").trim()
    }

    private val NAMES = mapOf("nbsp" to " ", "amp" to "&", "lt" to "<", "gt" to ">", "quot" to "\"", "apos" to "'", "ldquo" to "“", "rdquo" to "”", "lsquo" to "‘",
                              "rsquo" to "’", "mdash" to "—", "ndash" to "–", "hellip" to "…", "middot" to "·", "bull" to "•", "copy" to "©")
    private val ENTITY = Regex("&(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([A-Za-z]{2,8}));")

    /** In one pass, so that an escaped mark is not read a second time. */
    fun entities(text: String): String = if ('&' !in text) text else ENTITY.replace(text) { found ->
        val (hex, number, name) = found.destructured
        val code = if (hex.isNotEmpty()) hex.toInt(16) else number.toIntOrNull()
        if (name.isNotEmpty()) NAMES[name] ?: found.value
        else code?.takeIf { it in 1..0x10FFFF && it !in 0xD800..0xDFFF }?.let { String(Character.toChars(it)) } ?: found.value
    }
}
