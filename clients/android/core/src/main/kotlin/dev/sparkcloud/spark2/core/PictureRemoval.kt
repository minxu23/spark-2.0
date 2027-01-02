package dev.sparkcloud.spark2.core

/** Ranges include a surrounding link, and refer to the original text, including its line endings. */
object PictureRemoval {
    data class Reference(val range: IntRange, val target: String, val line: Int)

    private const val ALT = """(?:[^\[\]\n]|\[[^\[\]\n]*\])*+"""
    private const val DESTINATION = """(?:<([^<>\n]*)>|((?:[^()\n]|\([^()\n]*\))+?))(?:[ \t]+"[^"\n]*")?"""
    private const val PICTURE = """!\[${ALT}\]\(${DESTINATION}\)"""
    private val patterns = listOf(
        """\[$PICTURE\]\((?:<[^<>\n]*>|(?:[^()\n]|\([^()\n]*\))*+)\)""",
        PICTURE,
        """!\[\[([^\[\]|\n]+)(?:\|[^\[\]\n]*)?\]\]""",
        """<img\b[^>\n]*?\bsrc[ \t]*=[ \t]*["']([^"'\n]+)["'][^>\n]*>"""
    ).map { Regex(it, RegexOption.IGNORE_CASE) }
    private val emptyLine = Regex("""[ \t\r>]*(?:(?:[-*+]|\d{1,3}[.)])[ \t\r]*)?""")

    fun references(text: String): List<Reference> {
        val found = mutableListOf<Reference>()
        var fence: String? = null
        var offset = 0
        for ((number, line) in text.splitToSequence('\n').withIndex()) {
            val begin = offset
            offset += line.length + 1
            val start = line.dropWhile { it in " \t>" }
            if (fence != null) {
                if (start.startsWith(fence)) fence = null
                continue
            }
            if (start.startsWith("```") || start.startsWith("~~~")) {
                fence = start.takeWhile { it == start.first() }
                continue
            }
            if ("![" !in line && !line.contains("<img", ignoreCase = true)) continue
            val here = mutableListOf<Reference>()
            for (pattern in patterns) {
                var ticks = 0
                var counted = 0
                for (match in pattern.findAll(line)) {
                    while (counted < match.range.first) if (line[counted++] == '`') ticks++
                    if (ticks % 2 != 0) continue
                    val range = begin + match.range.first..begin + match.range.last
                    if (here.any { it.range.first <= range.last && range.first <= it.range.last }) continue
                    here += Reference(range, (match.groups[1] ?: match.groups[2]!!).value, number)
                }
            }
            found += here.sortedBy { it.range.first }
        }
        return found
    }

    fun plain(target: String) = ArticleBlock.percentDecoded(target.trim { it == '\t' || it.category == CharCategory.SPACE_SEPARATOR }.replace("&amp;", "&"))

    internal fun without(names: Set<String>, text: String): String {
        if (names.isEmpty()) return text
        return removing(references(text).filter { ArticleBlock.attachment(it.target) in names }, text)
    }

    fun removing(target: String, text: String): String? {
        val wanted = plain(target)
        val matches = references(text).filter { plain(it.target) == wanted }
        return if (matches.isEmpty()) null else removing(matches, text)
    }

    fun removing(places: Set<Int>, text: String): String =
        removing(references(text).filterIndexed { index, _ -> index in places }, text)

    internal fun removing(matches: List<Reference>, text: String): String {
        val lines = text.split('\n').toMutableList()
        // Work upwards so that deleting a paragraph does not shift the remaining references.
        for ((number, pictures) in matches.groupBy { it.line }.toSortedMap(reverseOrder())) {
            val start = text.lastIndexOf('\n', pictures.first().range.first - 1) + 1
            val rest = buildString {
                var at = start
                for (picture in pictures) {
                    append(text, at, picture.range.first)
                    at = picture.range.last + 1
                }
                append(text, at, start + lines[number].length)
            }
            if (!emptyLine.matches(rest)) {
                lines[number] = rest
                continue
            }
            lines.removeAt(number)
            if (number < lines.size && lines[number].isBlank() && (number == 0 || lines[number - 1].isBlank())) {
                lines.removeAt(number)
            } else if (number == lines.size && number > 0 && lines[number - 1].isBlank()) {
                lines[number - 1] = if (lines[number - 1].endsWith('\r')) "\r" else ""
            }
        }
        return lines.joinToString("\n")
    }
}
