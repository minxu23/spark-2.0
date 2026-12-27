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
import kotlinx.serialization.json.intOrNull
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

    /** 「来源名里有「a16z」、标题里有「Investing in」的16篇信息」. */
    fun words(count: Int): String {
        val parts = listOfNotNull(
            domains.takeIf { it.isNotEmpty() }?.let { "来自${it.joinToString("或")}" }, source.takeIf { it.isNotEmpty() }?.let { "来源名里有「$it」" }, title.takeIf { it.isNotEmpty() }?.let { "标题里有「$it」" },
            tag.takeIf { it.isNotEmpty() }?.let { "带标签「$it」" }, without.takeIf { it.isNotEmpty() }?.let { "没有标签「$it」" },
            if (from.isNotEmpty() && to.isNotEmpty()) "${from}到${to}之间" else if (from.isNotEmpty()) "${from}以后" else if (to.isNotEmpty()) "${to}以前" else null,
            "选出来".takeIf { articles != null },
        )
        val kinds = categories.joinToString("、").ifEmpty { "文章" }
        if (parts.isEmpty()) return "全部${count}篇$kinds"
        return parts.joinToString("、") + "的${count}篇$kinds"
    }

    companion object {
        /** Neither case nor width counts. */
        internal fun folded(text: String) = Normalizer.normalize(text, Normalizer.Form.NFKC).lowercase(Locale.ROOT)
    }
}

/** Articles that stand in the lists as one row. New ones that fit join them. */
@Serializable
data class FoldRule(val id: String, val name: String, val where: Where)

/** What a model proposes. What cannot be taken back with a tap never happens before the person says so. */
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
    data class Marked(val mark: Mark, val isOn: Boolean, val where: Where) : Plan
    data class Collect(val address: String) : Plan
    data class Subscribe(val address: String, val title: String, val kind: String, val group: String) : Plan
    data class Summarize(val where: Where) : Plan
    /** A report about several articles. [where] only for those that the person picked. */
    data class Report(val kind: Review.Kind, val days: Int, val months: Int, val topic: String, val where: Where?) : Plan

    enum class Mark(val key: String, val flag: ReadingFlag, private val on: String, private val off: String) {
        STARRED("starred", ReadingFlag.STARRED, "加星标", "去掉星标"),
        LATER("later", ReadingFlag.LATER, "放进稍后再读", "移出稍后再读"),
        READ("read", ReadingFlag.READ, "标成已读", "标成未读");

        fun words(isOn: Boolean) = if (isOn) on else off
    }

    /** Whether it may be done without a tap, for so many articles. */
    fun isDirect(count: Int): Boolean = when (this) {
        // Only how the lists look.
        is Fold, is Unfold -> true
        is Tag, is Merge -> count <= MOST_DIRECT
        is Marked -> mark != Mark.READ && count <= MOST_DIRECT
        else -> false
    }

    enum class Field(val key: String, val title: String) { TITLE("title", "标题"), AUTHOR("author", "作者"), SOURCE("source", "来源"), PUBLISHED("published", "发布日期") }

    /** The words are shown to the person. */
    class Wrong(val words: String) : Exception(words)

    companion object {
        const val MOST = 8
        const val MOST_EDITS = 50
        const val MOST_HITS = 500
        /** More of them at once wait for a tap, although each can be taken back. */
        const val MOST_DIRECT = 50
        /** So many summaries at once, because each costs money. */
        const val MOST_SUMMARIES = 30
        private val UNCLEAR get() = Wrong("没有听懂，换个说法再试一次。")
        private val LOOKS_FIRST = Regex("先找|先查|先看|找到.{0,12}再")
        private val PROMISES = Regex("我会|我来|我先|我打算|我准备|我将")
        private const val LONGEST_NAME = 40
        private const val LONGEST_TEXT = 200
        private const val LONGEST_REPLY = 1000
        private val DOMAIN = Regex("(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.){1,20}[a-z0-9-]{2,63}")
        private val FENCED = Regex("```(?:json)?[ \\t]*\\n([\\s\\S]*)\\n[ \\t]*```")
        private val SPACE = Regex("\\s+")
        /** The same table as `contracts/schemas/agent/actions.json`, which a test compares. */
        val ACTIONS = mapOf("fold" to setOf("name", "where"), "delete_rule" to setOf("rule"), "add_tag" to setOf("tag", "where"), "remove_tag" to setOf("tag", "where"), "merge" to setOf("src", "dst"),
                            "mark" to setOf("flag", "on", "where"), "query" to setOf("where"), "rename_source" to setOf("source", "name"), "edit" to setOf("key", "value", "where"),
                            "replace_text" to setOf("find", "replace", "case_sensitive", "where"), "write_note" to setOf("article", "note"),
                            "collect" to setOf("address"), "subscribe" to setOf("address", "name", "kind", "group"), "summarize" to setOf("where"), "review" to setOf("kind", "days", "months", "topic", "where"))
        val CONDITIONS = setOf("categories", "domains", "source_contains", "title_contains", "has_tag", "lacks_tag", "date_from", "date_to", "articles")
        /** These are done at once, up to [MOST_DIRECT] articles. All others wait on a card. */
        val DIRECT = setOf("fold", "delete_rule", "add_tag", "remove_tag", "merge", "mark")
        /** The parts of the shelf, also the one of the briefs. */
        val CATEGORIES = ShelfFilter.CATEGORIES + "简报"

        class Reply(val words: String, val plans: List<JsonElement>, val dropped: Int, /** The model wants to see these first. */ val tools: List<JsonElement>,
                    /** The person asked something about what the articles say. */ val isQuestion: Boolean = false) {
            /** Says that something will be done, and hands in nothing to do. */
            val isPromise: Boolean
                get() = plans.isEmpty() && tools.isEmpty() && !isQuestion && !Organizer.refuses(words) &&
                    // Whoever wants to look first can do so at once, also when a question follows.
                    (LOOKS_FIRST.containsMatchIn(words) || '？' !in words && '?' !in words && PROMISES.containsMatchIn(words))
        }

        /**
         * The answer has to be one object. Small models say a word before it or put marks around it, which is let through as long as the object is all that follows.
         * A model that says a word and asks for data wants the data.
         */
        fun read(answer: String): Reply {
            var text = answer.trim()
            FENCED.matchEntire(text)?.let { text = it.groupValues[1].trim() }
            val start = text.indexOf('{')
            if (start > 0) text = text.substring(start).trim { it == '`' || it.isWhitespace() }
            val whole = elementOrNull(text) as? JsonObject ?: throw UNCLEAR
            var all = when (val plans = whole["plans"]) { null, JsonNull -> emptyList(); is JsonArray -> plans.toList(); else -> throw UNCLEAR }
            var tools = (whole["tools"] as? JsonArray).orEmpty().takeIf { all.isEmpty() }.orEmpty()
            // Some hand in a plan as if it were a question about the data. It is checked like any other.
            val meant = tools.mapNotNull { tool ->
                val call = tool as? JsonObject ?: return@mapNotNull null
                val name = call.word("name")?.takeIf { it in ACTIONS } ?: return@mapNotNull null
                JsonObject(((call["args"] as? JsonObject).orEmpty()) + ("action" to JsonPrimitive(name)))
            }
            if (meant.isNotEmpty() && meant.size == tools.size) { all = meant; tools = emptyList() }
            val isQuestion = all.isEmpty() && tools.isEmpty() && (whole["ask"] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull == true
            var words = whole.word("reply").orEmpty().trim().firstPoints(LONGEST_REPLY)
            if (words.isEmpty() && all.isNotEmpty()) words = "我是这样理解的："
            if (words.isEmpty() && all.isEmpty() && tools.isEmpty() && !isQuestion) throw UNCLEAR
            return Reply(words, all.take(MOST), maxOf(0, all.size - MOST), tools, isQuestion)
        }

        /**
         * The address as the person wrote it. A model may not think of one, and neither may the text of an article.
         * [words] are what the person said, the oldest first.
         */
        fun address(wanted: String, words: List<String>): String? {
            var bare = wanted.trim()
            SCHEME.matchAt(bare, 0)?.let { bare = bare.substring(it.value.length) }
            bare = bare.trimEnd('/')
            if ('.' !in bare || bare.any(Char::isWhitespace)) return null
            val found = Regex("(?<![A-Za-z0-9._@/:=&?#%-])(?:https?://)?" + Regex.escape(bare) + "/?(?![A-Za-z0-9_%=&?#/-]|\\.[A-Za-z0-9])", RegexOption.IGNORE_CASE)
            val own = words.asReversed().firstNotNullOfOrNull { found.find(it)?.value } ?: return null
            return if (own.startsWith("http", ignoreCase = true) && "://" in own) own else "https://$own"
        }

        private val SCHEME = Regex("https?://", RegexOption.IGNORE_CASE)

        fun JsonObject.word(name: String): String? = (this[name] as? JsonPrimitive)?.takeIf { it.isString }?.contentOrNull

        private fun JsonObject.need(name: String, title: String, most: Int = LONGEST_TEXT): String {
            val text = word(name)?.trim().orEmpty()
            if (text.isEmpty() || text.codePointCount(0, text.length) > most || text.any { it.code < 32 || it.code == 127 }) throw Wrong("${title}要是一段不超过${most}字的文字。")
            return text
        }

        private fun tag(text: String?) = text?.let(ArticleTags::cleaned) ?: throw Wrong("没有写是哪个标签。")

        fun date(text: String): String = try { LocalDate.parse(text.trim()).takeIf { it.year in 1..9999 }?.toString() } catch (_: DateTimeParseException) { null } ?: throw Wrong("日期要写成 YYYY-MM-DD。")

        private val REVIEWS = mapOf("reading" to Review.Kind.READING, "clips" to Review.Kind.CLIPS, "topic" to Review.Kind.TOPIC, "claims" to Review.Kind.CLAIMS,
                                    "picked" to Review.Kind.PICKED, "tag" to Review.Kind.TAG)

        /** [article] knows the numbers that the model was given. */
        fun where(from: JsonElement?, mayBeEmpty: Boolean, article: (JsonElement) -> String): Where {
            val all = when (from) { null, JsonNull -> JsonObject(emptyMap()); is JsonObject -> from; else -> throw Wrong("条件的写法不对。") }
            (all.keys - CONDITIONS).firstOrNull()?.let { throw Wrong("没有「${it.firstPoints(LONGEST_NAME)}」这个条件。") }
            fun list(name: String) = all[name]?.let { list -> (list as? JsonArray)?.takeIf { it.isNotEmpty() } ?: throw Wrong("条件 $name 要是不空的列表。") }
            fun words(name: String) = list(name)?.map { (it as? JsonPrimitive)?.takeIf { one -> one.isString }?.content ?: throw Wrong("条件 $name 的写法不对。") }.orEmpty()
            fun text(name: String) = if (name in all) all.need(name, "条件 $name ") else ""
            val new = Where(
                words("categories").onEach { if (it !in CATEGORIES) throw Wrong("没有「${it.firstPoints(LONGEST_NAME)}」这个分类。") }.distinct(),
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
            val known = ACTIONS[action] ?: throw Wrong("这件事在这里做不了。")
            (all.keys - known - "action").firstOrNull { all[it].let { value -> value != JsonNull && value != JsonPrimitive("") && value != JsonArray(emptyList()) } }?.let { throw Wrong("$action 不带「${it.firstPoints(LONGEST_NAME)}」。") }
            fun where(mayBeEmpty: Boolean = false) = where(all["where"], mayBeEmpty, article)
            fun isNothing(name: String) = all[name].let { it == null || it == JsonNull || it == JsonPrimitive("") || it == JsonArray(emptyList()) }
            fun optional(name: String, title: String, most: Int = LONGEST_TEXT) = if (isNothing(name)) "" else all.need(name, title, most)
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
                    if (old.isBlank() || old.codePointCount(0, old.length) > LONGEST_TEXT || '\n' in old || '\r' in old) throw Wrong("要替换的原文不能是空的，不能换行，最多${LONGEST_TEXT}字。")
                    if (new.codePointCount(0, new.length) > LONGEST_TEXT * 5 || '\n' in new || '\r' in new) throw Wrong("新文字不能换行，最多${LONGEST_TEXT * 5}字。")
                    if (old == new) throw Wrong("新旧文字一样，没有要改的。")
                    Replace(old, new, (all["case_sensitive"] as? JsonPrimitive)?.booleanOrNull != false, where())
                }
                "write_note" -> {
                    val note = all.word("note") ?: throw Wrong("没有写读后感的内容。")
                    val number = all["article"] ?: throw Wrong("没有写是哪一篇。")
                    val text = note.trim()
                    if (text.codePointCount(0, text.length) > ReadingRecord.REFLECTION_LIMIT) throw Wrong("读后感最多${ReadingRecord.REFLECTION_LIMIT}字。")
                    Note(article(number), text)
                }
                "mark" -> {
                    val mark = Mark.entries.firstOrNull { it.key == all.word("flag") } ?: throw Wrong("只能改星标、稍后再读和已读。")
                    val isOn = (all["on"] as? JsonPrimitive)?.takeIf { !it.isString }?.booleanOrNull ?: throw Wrong("没有写是加上还是去掉。")
                    Marked(mark, isOn, where())
                }
                "collect" -> Collect(all.need("address", "网址", 2000))
                "subscribe" -> {
                    val kind = optional("kind", "类型")
                    if (kind.isNotEmpty() && kind !in Feed.KINDS) throw Wrong("订阅的类型只有${Feed.KINDS.joinToString("、")}。")
                    Subscribe(all.need("address", "网址", 2000), optional("name", "名称"), kind, optional("group", "分组", LONGEST_NAME))
                }
                "summarize" -> Summarize(where())
                else -> {
                    val kind = REVIEWS[all.word("kind")] ?: throw Wrong("没有这一种复盘。")
                    fun count(name: String, usual: Int, range: IntRange, title: String): Int {
                        if (isNothing(name)) return usual
                        val count = (all[name] as? JsonPrimitive)?.let { it.intOrNull ?: it.contentOrNull?.trim()?.toIntOrNull() }
                        if (count == null || count !in range) throw Wrong("${title}要在${range.first}到${range.last}之间。")
                        return count
                    }
                    val days = count("days", if (kind == Review.Kind.CLIPS) 30 else 7, 1..365, "复盘的天数")
                    val months = count("months", 6, 1..60, "观点检验的月数")
                    val topic = when (kind) { Review.Kind.TAG -> tag(all.word("topic")); Review.Kind.TOPIC -> all.need("topic", "主题"); else -> optional("topic", "主题") }
                    Report(kind, days, months, topic, if (kind == Review.Kind.PICKED) where() else null)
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
