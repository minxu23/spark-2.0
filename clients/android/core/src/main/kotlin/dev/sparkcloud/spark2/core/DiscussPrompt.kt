package dev.sparkcloud.spark2.core

import java.time.DateTimeException
import java.time.LocalDate
import kotlinx.serialization.Serializable

/** Questions to the whole library: what a model is asked, and how its answers are read. The rules are those of `DiscussPrompt.swift`. */
internal object DiscussPrompt {
    /** So many articles give their text to an answer, with so many passages of each. */
    const val MOST_TEXTS = 12
    /** With fewer articles of a topic the latest ones are added, up to so many. */
    const val LEAST_ON_TAG = 3
    const val FILLED = 6
    const val MOST_PASSAGES = 2
    const val PASSAGE_LIMIT = 600
    /** So many are listed when the question wants all of them. */
    const val MOST_TITLES = 150
    const val LIST_LIMIT = 8000
    const val QUESTION_LIMIT = 500
    const val MOST_TURNS = 30
    const val NOT_FOUND = "资料库里没找到相关内容，换个说法试试。"
    private const val MOST_WORDS = 6
    private const val WORD_LIMIT = 20

    class Turn(val question: String, val answer: String)

    /** What an answer is made of. */
    class Material(val type: String, val source: String, val tldr: String, val passages: List<String>)

    /** An article that an answer names, by its number there. */
    @Serializable
    data class Source(val number: Int, val title: String, val id: String, val kind: String, /** yyyy-MM-dd, or empty. */ val day: String, val source: String) {
        val label get() = "《${flat(title)}》（" + flat(listOf(source, if (DAY.matches(day)) day else "日期不详").filter { it.isNotEmpty() }.joinToString("，")) + "）"
        val line get() = "- [$number] $label"
        val about get() = (if (source == kind) listOf(kind, day) else listOf(source, kind, day)).filter { it.isNotEmpty() }.joinToString(" · ")
    }

    private val DAY = Regex("\\d{4}-\\d{2}-\\d{2}")
    private val GAPS = Regex("\\n{3,}")
    private val NUMBER = Regex("\\[(\\d+)\\]")
    private val SPACES = Regex("\\s+")

    fun cut(text: String, most: Int): String {
        val clean = text.replace(GAPS, "\n\n").trim()
        val short = clean.firstPoints(most)
        return if (short.length == clean.length) clean else short.trim() + "……"
    }

    fun flat(text: String) = text.trim().replace(SPACES, " ")

    // What is asked

    /** The numbers in earlier answers belong to other materials. */
    private fun past(history: List<Turn>, turns: Int, most: Int, heading: String): String =
        if (history.isEmpty()) "" else "\n===== $heading =====\n" + history.takeLast(turns).joinToString("\n\n") { "问：${it.question}\n答：${cut(it.answer.replace(NUMBER, ""), most)}" } + "\n"

    /** [today] tells the model what 「最近一个月」 means. */
    fun words(question: String, history: List<Turn>, today: String) =
        Prompts.fill(Prompts.discussWords, "today" to today, "least" to MOST_WORDS - 3, "most" to MOST_WORDS, "past" to past(history, 3, 200, "之前的对话（要点）"), "question" to question)

    private fun head(number: Int, material: Material) = "[$number] ${material.type}　${material.source}"

    fun answer(question: String, history: List<Turn>, materials: List<Material>, tag: String? = null): String {
        val blocks = materials.withIndex().joinToString("\n") { (place, material) ->
            "\n" + (listOf(head(place + 1, material)) + listOfNotNull(material.tldr.ifEmpty { null }?.let { "一句话：$it" }) + material.passages.map { "摘录：\n$it" }).joinToString("\n")
        }
        return Prompts.fill(Prompts.discussAnswer, "scope" to scope(tag), "style" to Prompts.reviewStyle, "past" to past(history, 6, 800, "之前的对话"), "n" to materials.size, "materials" to blocks, "question" to question)
    }

    private fun scope(tag: String?) = if (tag == null) "" else "（范围限定在「$tag」这个主题下的文章）"

    /** [total] is how many there are, of which the latest are listed. */
    fun list(question: String, history: List<Turn>, materials: List<Material>, total: Int, tag: String? = null): String {
        val count = materials.size
        val lines = materials.withIndex().joinToString("\n") { (place, material) -> head(place + 1, material) + flat(material.tldr).let { if (it.isEmpty()) "" else "　一句话：" + cut(it, 80) } }
        return Prompts.fill(Prompts.discussList, "scope" to scope(tag), "style" to Prompts.reviewStyle, "past" to past(history, 6, 800, "之前的对话"),
                            "count" to if (total > count) "这是按条件从笔记库里列出的文章，共 $total 篇，下面是最新的 $count 篇。" else "这是按条件从笔记库里列出的全部 $count 篇。",
                            "head" to if (total > count) "共 $total 篇，下面是最新的 $count 篇" else "共 $count 篇", "materials" to lines, "question" to question)
    }

    // What is answered

    /** The words to look for, whether all articles are wanted, and the span of time, or empty days. */
    data class Reply(val words: List<String>, val isFull: Boolean = false, val start: String = "", val end: String = "") {
        val span get() = if (start.isEmpty()) "" else "（$start 到 $end）"
        fun holds(day: String) = start.isEmpty() || day in start..end
    }

    private const val SPLITS = " \t\r\n，,、;；。！!？?：:（）()【】「」《》\"“”"
    private val FULL = Regex("^[ \\t]*(?:[-*][ \\t]*)?列全[ \\t]*[:：][ \\t]*(.*?)[ \\t]*$")
    private val DATES = Regex("^[ \\t]*(?:[-*][ \\t]*)?日期[ \\t]*[:：][ \\t]*(.*?)[ \\t]*$")
    private val RANGE = Regex("([0-9]{4}-[0-9]{2}-[0-9]{2})[ \\t]*\\.\\.[ \\t]*([0-9]{4}-[0-9]{2}-[0-9]{2})")

    private fun parts(text: String): List<String> = text.split(*SPLITS.toCharArray())
    private fun clean(parts: List<String>) = parts.map { it.trim() }.filter { it.codePointCount(0, it.length) in 2..WORD_LIMIT }.distinctBy { it.lowercase() }.take(MOST_WORDS)
    private fun isDay(text: String) = try { LocalDate.parse(text).year >= 1 } catch (_: DateTimeException) { false }

    fun reply(raw: String, question: String): Reply {
        var line: String? = null
        var isFull = false
        var days = "" to ""
        for (each in raw.lines()) {
            if (each.isBlank()) continue
            val full = FULL.find(each)
            val dates = DATES.find(each)
            if (full != null) isFull = isFull || full.groupValues[1] == "是"
            else if (dates != null) {
                val (from, to) = RANGE.matchEntire(dates.groupValues[1])?.destructured ?: continue
                if (days.first.isEmpty() && isDay(from) && isDay(to) && from <= to) days = from to to
            } else if (line == null) line = each
        }
        val words = clean(parts(line.orEmpty())).ifEmpty {
            // The question itself has to do. A long piece of it is cut into short ones.
            clean(parts(question).flatMap { part ->
                val letters = part.codePoints().toArray()
                if (letters.size <= 8) listOf(part) else letters.toList().chunked(4).map { String(it.toIntArray(), 0, it.size) }
            })
        }
        return Reply(words, isFull, days.first, days.second)
    }

    /** The numbers of the materials that an answer names, each once. */
    fun cited(answer: String, count: Int): List<Int> = NUMBER.findAll(answer).mapNotNull { it.groupValues[1].toIntOrNull() }.filter { it in 1..count }.distinct().toList()

    // An article that was collected twice

    private val WRAPPED = Regex("\\[[^\\]]*\\]\\((.*)\\)")
    private val LINK = Regex("(?i:https?)://([^/?#\\s]+)([^?#\\s]*)(\\?[^#\\s]*)?(#\\S*)?")

    /** The address without what does not matter. Empty for what is none. */
    fun linkKey(url: String): String {
        var text = url.trim().removeSurrounding("<", ">").trim()
        WRAPPED.matchEntire(text)?.let { text = it.groupValues[1].trim() }
        val (host, path, query) = LINK.matchEntire(text)?.destructured ?: return ""
        val kept = query.drop(1).split('&').filter { part ->
            val name = part.substringBefore('=').lowercase()
            part.isNotEmpty() && !name.startsWith("utm_") && name !in listOf("fbclid", "gclid", "spm")
        }
        val all = "https://" + host.lowercase().removeSuffix(":80").removeSuffix(":443") + path.trimEnd('/') + if (kept.isEmpty()) "" else "?" + kept.joinToString("&")
        return all.toByteArray().joinToString("") { if (it >= 0) it.toInt().toChar().toString() else "%%%02X".format(java.util.Locale.ROOT, it) }
    }

    // As a report

    class Answered(val question: String, val answer: String, val sources: List<Source>)

    fun title(question: String) = flat(question).let { all -> all.firstPoints(30).let { if (it.length == all.length) "讨论：$it" else "讨论：$it…" } }

    fun document(turns: List<Answered>, stamp: String, tag: String? = null): String =
        "- 生成时间：$stamp\n- 范围：${if (tag == null) "整个资料库" else "主题「$tag」"}\n- 共 ${turns.size} 轮\n\n" + turns.joinToString("\n\n") { turn ->
            listOf("## 问：" + flat(turn.question), EpisodePrompt.contained(turn.answer.trim()), if (turn.sources.isEmpty()) "" else "出处：\n" + turn.sources.joinToString("\n") { it.line })
                .filter { it.isNotEmpty() }.joinToString("\n\n")
        }
}
