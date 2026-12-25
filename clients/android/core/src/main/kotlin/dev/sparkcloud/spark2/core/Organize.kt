package dev.sparkcloud.spark2.core

import java.text.Normalizer
import java.time.LocalDate
import java.time.format.DateTimeParseException
import java.util.Locale
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.contentOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** Which articles are meant. All that is set has to be true. The rules follow `OrganizeRules.swift` of Spark 1.0. */
@Serializable
data class Where(
    val categories: List<String> = emptyList(), val domains: List<String> = emptyList(), val source: String = "", val title: String = "",
    val tag: String = "", val without: String = "", val from: String = "", val to: String = "", /** These and no others, by their identifiers. */ val articles: List<String>? = null,
) {
    /** What the conditions look at. */
    internal class Subject(val id: String, val title: String, val category: String, val source: String, link: String?, val tags: List<String> = emptyList(), /** yyyy-MM-dd. */ val day: String = "") {
        val host = link?.toHttpUrlOrNull()?.host?.removePrefix("www.").orEmpty()
        val foldedTitle by lazy { folded(title) }
        val foldedSource by lazy { folded(source) }
    }

    private val sought by lazy { folded(source) to folded(title) }

    internal fun matches(one: Subject): Boolean =
        (categories.isEmpty() || one.category in categories) &&
            (domains.isEmpty() || domains.any { one.host == it || one.host.endsWith(".$it") }) &&
            sought.first in one.foldedSource && sought.second in one.foldedTitle &&
            (tag.isEmpty() || tag in one.tags) && (without.isEmpty() || without !in one.tags) &&
            (from.isEmpty() || one.day >= from) && (to.isEmpty() || one.day.isNotEmpty() && one.day <= to) &&
            (articles == null || one.id in articles)

    internal val isEmpty get() = this == Where()

    /** 「来源名里有「a16z」、标题里有「Investing in」的 16 篇信息」. */
    fun words(count: Int): String {
        val parts = listOfNotNull(
            domains.takeIf { it.isNotEmpty() }?.let { "来自 ${it.joinToString(" 或 ")}" }, source.takeIf { it.isNotEmpty() }?.let { "来源名里有「$it」" }, title.takeIf { it.isNotEmpty() }?.let { "标题里有「$it」" },
            tag.takeIf { it.isNotEmpty() }?.let { "带标签「$it」" }, without.takeIf { it.isNotEmpty() }?.let { "没有标签「$it」" },
            if (from.isNotEmpty() && to.isNotEmpty()) "$from 到 $to 之间" else if (from.isNotEmpty()) "$from 以后" else if (to.isNotEmpty()) "$to 以前" else null,
            "选出来".takeIf { articles != null },
        )
        val kinds = categories.joinToString("、").ifEmpty { "文章" }
        if (parts.isEmpty()) return "全部 $count 篇$kinds"
        val head = parts.joinToString("、")
        return head + (if (head.last().let { it.code < 128 && it.isLetterOrDigit() }) " " else "") + "的 $count 篇$kinds"
    }

    companion object {
        /** Neither case nor width counts. */
        internal fun folded(text: String) = Normalizer.normalize(text, Normalizer.Form.NFKC).lowercase(Locale.ROOT)
    }
}

/** Articles that stand in the lists as one row. New ones that fit join them. */
@Serializable
data class FoldRule(val id: String, val name: String, val where: Where)

/** What a model proposes. Nothing of it happens before the person says so. */
internal sealed interface Plan {
    data class Fold(val name: String, val where: Where) : Plan
    data class Unfold(val rule: String) : Plan
    data class Tag(val name: String, val isAdded: Boolean, val where: Where) : Plan
    data class Merge(val gone: List<String>, val into: String) : Plan
    data class Query(val where: Where) : Plan
    data class Rename(val source: String, val name: String) : Plan
    data class Edit(val field: Field, val value: String, val where: Where) : Plan
    data class Replace(val old: String, val new: String, val isExact: Boolean, val where: Where) : Plan
    data class Note(val article: String, val text: String) : Plan

    enum class Field(val key: String, val title: String) { TITLE("title", "标题"), AUTHOR("author", "作者"), SOURCE("source", "来源"), PUBLISHED("published", "发布日期") }

    /** The words are shown to the person. */
    class Wrong(val words: String) : Exception(words)

    companion object {
        const val MOST = 8
        const val MOST_EDITS = 50
        const val MOST_HITS = 500
        private const val LONGEST_NAME = 40
        private const val LONGEST_TEXT = 200
        private const val LONGEST_REPLY = 1000
        private val DOMAIN = Regex("(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.){1,20}[a-z0-9-]{2,63}")
        private val FENCED = Regex("```(?:json)?[ \\t]*\\n([\\s\\S]*)\\n[ \\t]*```")
        private val SPACE = Regex("\\s+")
        private val FIELDS = mapOf("fold" to setOf("name", "where"), "delete_rule" to setOf("rule"), "add_tag" to setOf("tag", "where"), "remove_tag" to setOf("tag", "where"), "merge" to setOf("src", "dst"),
                                   "query" to setOf("where"), "rename_source" to setOf("source", "name"), "edit" to setOf("key", "value", "where"),
                                   "replace_text" to setOf("find", "replace", "case_sensitive", "where"), "write_note" to setOf("article", "note"))
        private val CONDITIONS = setOf("categories", "domains", "source_contains", "title_contains", "has_tag", "lacks_tag", "date_from", "date_to", "articles")

        class Reply(val words: String, val plans: List<JsonElement>, val dropped: Int, /** The model wants to see these first. */ val tools: List<JsonElement>)

        /** The whole answer has to be one object. A model that says a word and asks for data wants the data. */
        fun read(answer: String): Reply {
            val text = answer.trim().let { FENCED.matchEntire(it)?.groupValues?.get(1)?.trim() ?: it }
            val whole = elementOrNull(text) as? JsonObject ?: throw Wrong("没有听懂，换个说法再试一次。")
            val plans = when (val all = whole["plans"]) { null, JsonNull -> emptyList(); is JsonArray -> all.toList(); else -> throw Wrong("没有听懂，换个说法再试一次。") }
            val tools = (whole["tools"] as? JsonArray).orEmpty().takeIf { plans.isEmpty() }.orEmpty()
            val words = whole.word("reply").orEmpty().trim().firstPoints(LONGEST_REPLY)
            if (words.isEmpty() && plans.isEmpty() && tools.isEmpty()) throw Wrong("没有听懂，换个说法再试一次。")
            return Reply(words, plans.take(MOST), maxOf(0, plans.size - MOST), tools)
        }

        fun JsonObject.word(name: String): String? = (this[name] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

        private fun JsonObject.need(name: String, title: String, most: Int = LONGEST_TEXT): String {
            val text = word(name)?.trim().orEmpty()
            if (text.isEmpty() || text.codePointCount(0, text.length) > most || text.any { it.code < 32 || it.code == 127 }) throw Wrong("${title}要是一段不超过 $most 字的文字。")
            return text
        }

        private fun tag(text: String?) = text?.let(ArticleTags::cleaned) ?: throw Wrong("没有写是哪个标签。")

        fun date(text: String): String = try { LocalDate.parse(text.trim()).takeIf { it.year in 1..9999 }?.toString() } catch (_: DateTimeParseException) { null } ?: throw Wrong("日期要写成 YYYY-MM-DD。")

        /** [article] knows the numbers that the model was given. */
        fun where(from: JsonElement?, mayBeEmpty: Boolean, article: (JsonElement) -> String): Where {
            val all = when (from) { null, JsonNull -> JsonObject(emptyMap()); is JsonObject -> from; else -> throw Wrong("条件的写法不对。") }
            (all.keys - CONDITIONS).firstOrNull()?.let { throw Wrong("没有「${it.firstPoints(LONGEST_NAME)}」这个条件。") }
            fun list(name: String) = all[name]?.let { list -> (list as? JsonArray)?.takeIf { it.isNotEmpty() } ?: throw Wrong("条件 $name 要是不空的列表。") }
            fun words(name: String) = list(name)?.map { (it as? JsonPrimitive)?.takeIf { one -> one.isString }?.content ?: throw Wrong("条件 $name 的写法不对。") }.orEmpty()
            fun text(name: String) = if (name in all) all.need(name, "条件 $name ") else ""
            val new = Where(
                words("categories").onEach { if (it !in ShelfFilter.CATEGORIES) throw Wrong("没有「${it.firstPoints(LONGEST_NAME)}」这个分类。") }.distinct(),
                words("domains").map { it.trim().lowercase(Locale.ROOT).removePrefix("*.").removePrefix("www.").trim('.') }.onEach { if (it.length > 253 || !DOMAIN.matches(it)) throw Wrong("域名「${it.firstPoints(LONGEST_NAME)}」的写法不对。") }.distinct(),
                text("source_contains"), text("title_contains"),
                if ("has_tag" in all) tag(all.word("has_tag")) else "", if ("lacks_tag" in all) tag(all.word("lacks_tag")) else "",
                if ("date_from" in all) date(all.word("date_from").orEmpty()) else "", if ("date_to" in all) date(all.word("date_to").orEmpty()) else "",
                list("articles")?.map(article)?.distinct(),
            )
            if (new.from.isNotEmpty() && new.to.isNotEmpty() && new.from > new.to) throw Wrong("开始日期比结束日期晚。")
            if (new.isEmpty && !mayBeEmpty) throw Wrong("没有写条件，会改到整个资料库，所以没有采用。")
            return new
        }

        fun of(from: JsonElement, article: (JsonElement) -> String): Plan {
            val all = from as? JsonObject ?: throw Wrong("指令的写法不对。")
            val action = all.word("action").orEmpty()
            val known = FIELDS[action] ?: throw Wrong("没有「${action.firstPoints(LONGEST_NAME)}」这个动作。")
            (all.keys - known - "action").firstOrNull { all[it].let { value -> value != JsonNull && value != JsonPrimitive("") && value != JsonArray(emptyList()) } }?.let { throw Wrong("$action 不带「${it.firstPoints(LONGEST_NAME)}」。") }
            fun where(mayBeEmpty: Boolean = false) = where(all["where"], mayBeEmpty, article)
            return when (action) {
                "fold" -> {
                    val where = where()
                    if (where != Where(where.categories, where.domains, where.source, where.title)) throw Wrong("折叠只能按分类、域名、来源名和标题。")
                    Fold(all.need("name", "组名", LONGEST_NAME).replace(SPACE, " "), where)
                }
                "delete_rule" -> Unfold(all.need("rule", "规则编号"))
                "add_tag", "remove_tag" -> Tag(tag(all.word("tag")), action == "add_tag", where())
                "merge" -> {
                    val into = tag(all.word("dst"))
                    val gone = (all["src"] as? JsonArray).orEmpty().map { tag((it as? JsonPrimitive)?.contentOrNull) }.distinct() - into
                    if (gone.isEmpty()) throw Wrong("没有写要合并哪些标签。")
                    Merge(gone, into)
                }
                "query" -> Query(where(mayBeEmpty = true))
                "rename_source" -> Rename(all.need("source", "来源名"), all.need("name", "新名字", 60))
                "edit" -> {
                    val field = Field.entries.firstOrNull { it.key == all.word("key") } ?: throw Wrong("只能改标题、作者、来源和发布日期。")
                    val value = if (field == Field.PUBLISHED) date(all.word("value").orEmpty()) else all.need("value", field.title, if (field == Field.TITLE) LocalLibrary.TITLE_LIMIT else LONGEST_TEXT)
                    Edit(field, value, where())
                }
                "replace_text" -> {
                    val old = all.word("find").orEmpty()
                    val new = all.word("replace") ?: throw Wrong("没有写换成什么。")
                    if (old.isBlank() || old.codePointCount(0, old.length) > LONGEST_TEXT || '\n' in old || '\r' in old) throw Wrong("要替换的原文不能是空的，不能换行，最多 $LONGEST_TEXT 字。")
                    if (new.codePointCount(0, new.length) > LONGEST_TEXT * 5 || '\n' in new || '\r' in new) throw Wrong("新文字不能换行，最多 ${LONGEST_TEXT * 5} 字。")
                    if (old == new) throw Wrong("新旧文字一样，没有要改的。")
                    Replace(old, new, (all["case_sensitive"] as? JsonPrimitive)?.booleanOrNull != false, where())
                }
                else -> {
                    val note = all.word("note") ?: throw Wrong("没有写读后感的内容。")
                    Note(article(all["article"] ?: throw Wrong("没有写是哪一篇。")), note.trim().firstPoints(ReadingRecord.REFLECTION_LIMIT))
                }
            }
        }
    }
}

/** Finds plain words in a text and leaves its links, pictures and code alone. */
internal object PlainWords {
    /** Every alternative ends at a mark that it cannot pass, so hostile text costs no time. */
    private val KEPT = Regex("!\\[\\[[^\\[\\]\\n]*+]]|!\\[[^\\[\\]\\n]*+]|\\[\\^[^\\[\\]\\n]*+]|]\\([^()\\n]*+\\)|`[^`\\n]*+`|https?://[^\\s<>）)]*+|\\\$[^\\\$\\n]*+\\\$|<[^<>\\n]*+>")

    fun find(text: String, words: String, isExact: Boolean, most: Int): List<IntRange> {
        val found = mutableListOf<IntRange>()
        var place = 0
        var fence = ""
        for (line in text.splitToSequence('\n')) {
            val start = line.trimStart()
            val mark = if (start.startsWith("```")) "```" else if (start.startsWith("~~~")) "~~~" else if (start.startsWith("$$")) "$$" else ""
            if (fence.isNotEmpty()) { if (mark == fence) fence = "" }
            else if (mark.isNotEmpty()) { if (!(mark == "$$" && start.trimEnd().length > 3 && start.trimEnd().endsWith("$$"))) fence = mark }
            else {
                var at = line.indexOf(words, ignoreCase = !isExact)
                if (at >= 0) {
                    val kept = KEPT.findAll(line).map { it.range }.toList()
                    while (at >= 0) {
                        val range = at until at + words.length
                        if (kept.none { it.first <= range.last && range.first <= it.last }) {
                            if (found.size == most) return found
                            found += place + range.first..place + range.last
                            at = line.indexOf(words, range.last + 1, !isExact)
                        } else at = line.indexOf(words, at + 1, !isExact)
                    }
                }
            }
            place += line.length + 1
        }
        return found
    }

    fun replace(text: String, places: List<IntRange>, new: String): String = buildString {
        var from = 0
        for (place in places) { append(text, from, place.first).append(new); from = place.last + 1 }
        append(text, from, text.length)
    }

    /** The words with a little of what stands around them. */
    fun around(text: String, place: IntRange): Triple<String, String, String> {
        fun flat(part: String) = part.replace('\n', ' ')
        val before = text.substring(maxOf(0, place.first - 24), place.first).dropWhile(Char::isLowSurrogate)
        val after = text.substring(place.last + 1, minOf(text.length, place.last + 25)).dropLastWhile(Char::isHighSurrogate)
        return Triple(flat(before), text.substring(place), flat(after))
    }
}
