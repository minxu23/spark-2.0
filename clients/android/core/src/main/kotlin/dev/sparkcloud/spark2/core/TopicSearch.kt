package dev.sparkcloud.spark2.core

import kotlin.coroutines.coroutineContext
import kotlin.math.ln
import kotlin.math.roundToInt
import kotlinx.coroutines.ensureActive
import kotlinx.serialization.Serializable

/**
 * Finds the articles about a topic. The rules are those of `TopicSearch.swift`.
 * First the model says what the topic means in this library, and which words to look for. Then every text is scored on the phone,
 * and the model judges the best ones.
 */
internal object TopicSearch {
    const val MOST_SCREENED = 60
    private const val SAMPLES = 14
    private const val SAMPLE_WIDTH = 160
    private const val RECENT_DAYS = 90L
    /** A recent use of the topic counts as much as three older ones. */
    private const val RECENT_WEIGHT = 3
    private const val BATCH = 15

    @Serializable
    data class Candidate(val id: String, val title: String, val day: String, val place: String, val passage: String, val score: Double, val relevance: Int = -1)

    @Serializable
    class Term(val word: String, val weight: Int)

    /** The meaning that is searched for. */
    @Serializable
    class Sought(val meaning: String, val terms: List<Term>, /** Says so when the topic can mean several things. */ val remark: String,
                 /** The articles whose words the names of the meanings may repeat. */ val sampled: List<String>)

    private val SPACES = Regex("\\s+")
    private fun tokens(topic: String) = topic.split(Regex("[\\s,，、;；/]+")).filter { it.length > 1 }
    private fun isAscii(text: String) = text.all { it.code < 128 }

    fun count(word: String, text: String): Int = if (word.isEmpty()) 0 else generateSequence(text.indexOf(word).takeIf { it >= 0 }) { text.indexOf(word, it + word.length).takeIf { at -> at >= 0 } }.count()

    /** What stands around a place, on one line. */
    private fun around(text: String, at: Int, before: Int, width: Int): String {
        val place = at.coerceIn(0, text.length)
        val from = text.offsetByCodePoints(place, -minOf(before, text.codePointCount(0, place)))
        return text.substring(from).firstPoints(width).replace(SPACES, " ").trim()
    }

    // What the topic means

    private class Sample(val id: String, val text: String, val day: String, val place: String, val title: String, val isRecent: Boolean)

    /** The latest ones of every source take turns. */
    private fun chosen(all: List<Sample>, most: Int): List<Sample> {
        val groups = all.sortedByDescending { it.day }.groupBy { it.place }.values.map { ArrayDeque(it) }
        val known = HashSet<String>()
        val result = mutableListOf<Sample>()
        while (result.size < most && groups.any { it.isNotEmpty() }) for (group in groups) {
            while (group.isNotEmpty()) { val next = group.removeFirst(); if (known.add(next.title)) { result += next; break } }
            if (result.size >= most) break
        }
        return result
    }

    private class Sense(val label: String, val meaning: String = "", val samples: List<Int> = emptyList())

    private val SENSE_KEY = Regex("[A-D]")
    private val SENSE_END = Regex("[\\d,，、\\s\\-–—无]*")
    private val DIGITS = Regex("\\d+")
    private val RECENT = Regex("^\\s*近期\\s*[|｜]\\s*([A-D])", RegexOption.MULTILINE)
    private val TERM = Regex("^\\s*(?:([A-D])\\s*[|｜]\\s*)?([321])\\s*[|｜]\\s*(.+?)\\s*$", RegexOption.MULTILINE)
    private val BARS = Regex("[|｜]")
    private val PIECES = Regex("[|｜/、,，;；]+")

    /** Null when the line speaks of something else. */
    private fun sense(line: String, count: Int): Pair<String, Sense>? {
        val parts = line.trim().split(BARS).map { it.trim() }.let { if (it.first() == "含义") it.drop(1) else it }
        if (parts.size < 4 || !SENSE_KEY.matches(parts[0]) || !SENSE_END.matches(parts.last())) return null
        val fields = parts.subList(1, parts.size - 1).let { if (it.size >= 3 && DIGITS.matches(it[0])) it.drop(1) else it }
        val label = fields.first()
        if (label.isEmpty() || DIGITS.matches(label)) return null
        return parts[0] to Sense(label.firstPoints(30), fields.drop(1).joinToString("｜").firstPoints(200),
                                 DIGITS.findAll(parts.last()).mapNotNull { it.value.toIntOrNull() }.filter { it in 1..count }.toList())
    }

    suspend fun seek(topic: String, texts: List<LibraryText>, now: Long, ask: Ask): Sought {
        val patterns = tokens(topic).ifEmpty { listOf(topic.trim()) }.map { word ->
            Regex(if (isAscii(word)) "(?<![A-Za-z0-9])${Regex.escape(word)}(?![A-Za-z0-9])" else Regex.escape(word), RegexOption.IGNORE_CASE)
        }
        val limit = day(now).minusDays(RECENT_DAYS).toString()
        val all = texts.mapNotNull { text ->
            coroutineContext.ensureActive()
            val whole = text.titled() ?: return@mapNotNull null
            val at = patterns.firstNotNullOfOrNull { it.find(whole) }?.range?.first ?: return@mapNotNull null
            Sample(text.id, around(whole, at, SAMPLE_WIDTH / 2, SAMPLE_WIDTH), text.day, text.kind + "/" + text.source, text.title.replace(SPACES, "").lowercase(), text.day >= limit)
        }
        val (new, old) = all.partition { it.isRecent }
        val older = chosen(old, SAMPLES - chosen(new, SAMPLES / 2).size)
        val samples = chosen(new, maxOf(SAMPLES / 2, SAMPLES - older.size)).take(SAMPLES - older.size) + older

        val shown = if (samples.isEmpty()) "\n库里没有找到这个词原样出现的地方，按常识判断含义。\n"
            else "\n库里出现这个词的原文片段（编号、日期）：\n" + samples.withIndex().joinToString("\n") { (place, it) -> "[${place + 1}] (${it.day}${if (it.isRecent) "，近期" else ""}) ${it.text}" } + "\n"
        val senses = sortedMapOf<String, Sense>()
        val terms = mutableMapOf<String, MutableList<Pair<String, Int>>>()
        var recent = ""
        try {
            val answer = ask.ask(Prompts.fill(Prompts.topicWords, "topic" to topic, "contexts" to shown, "activity" to ""), 2500, 180)
            val (named, others) = answer.lines().map { it to sense(it, samples.size) }.partition { it.second != null }
            named.forEach { (_, found) -> senses.putIfAbsent(found!!.first, found.second) }
            val rest = others.joinToString("\n") { it.first }
            recent = RECENT.find(rest)?.groupValues?.get(1).orEmpty()
            for (found in TERM.findAll(rest)) for (piece in found.groupValues[3].split(PIECES)) {
                val word = piece.trim { it.isWhitespace() || it in "`\"'（）()" }
                if (word.length in 2..40 && !DIGITS.matches(word)) terms.getOrPut(found.groupValues[1].ifEmpty { "A" }) { mutableListOf() } += word to found.groupValues[2].toInt()
            }
        } catch (failure: ModelClient.Failure) {
            // The topic itself has to do.
            if (!failure.isAboutText) throw failure
        }
        for (key in terms.keys) senses.putIfAbsent(key, Sense(topic.firstPoints(30)))
        senses.keys.retainAll(terms.keys)
        if (senses.isEmpty()) senses["A"] = Sense(topic.firstPoints(30))

        /** How often the library uses this meaning, as far as the samples tell. */
        fun weight(sense: Sense): Int {
            val (fresh, past) = sense.samples.partition { samples[it - 1].isRecent }
            fun share(hits: Int, part: Int, whole: Int) = if (whole == 0) 0 else (hits.toDouble() * part / whole).roundToInt()
            val count = samples.count { it.isRecent }
            return RECENT_WEIGHT * share(new.size, fresh.size, count) + share(old.size, past.size, samples.size - count)
        }
        // Nobody is asked here, so the one that the library uses most is taken.
        val most = senses.keys.maxBy { weight(senses.getValue(it)) }
        val key = if (weight(senses.getValue(most)) == 0 && recent in senses) recent else most
        val best = mutableMapOf<String, Int>()
        for ((word, weight) in terms[key].orEmpty() + tokens(topic).ifEmpty { listOf(topic) }.map { it to 3 }) best.merge(word.lowercase(), weight, ::maxOf)
        val isOne = senses.size == 1
        return Sought(senses.getValue(key).meaning, best.entries.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key }).take(30).map { Term(it.key, it.value) },
                      if (isOne) "" else "「$topic」有几种含义（${senses.values.joinToString("、") { it.label }}），按「${senses.getValue(key).label}」检索", if (isOne) emptyList() else samples.map { it.id })
    }

    // Scoring on the phone

    /** English words may have other endings, and other signs between them. Each has a group of its own. */
    private fun pattern(words: List<String>): Regex? = if (words.isEmpty()) null else Regex(words.joinToString("|", "(?<![A-Za-z0-9])(?:", ")(?![A-Za-z0-9])") { word ->
        "(" + word.split(Regex("[\\s\\-]+")).filter { it.isNotEmpty() }.ifEmpty { listOf(word) }.joinToString("[\\s\\-]?") { Regex.escape(it) } + "(?:e?s)?)"
    }, RegexOption.IGNORE_CASE)

    private class Row(val text: LibraryText, val counts: Map<String, Int>, val length: Int, val passage: String)

    /** The best ones by their words. An article that was collected twice counts once. */
    suspend fun candidates(sought: Sought, texts: List<LibraryText>): List<Candidate> {
        val weights = sought.terms.associate { it.word to it.weight }
        val (latin, others) = weights.keys.partition(::isAscii)
        val pattern = pattern(latin)
        val rows = texts.mapNotNull { text ->
            coroutineContext.ensureActive()
            val whole = text.titled() ?: return@mapNotNull null
            val low = whole.lowercase()
            val counts = mutableMapOf<String, Int>()
            for (word in others) count(word, low).let { if (it > 0) counts[word] = it }
            pattern?.findAll(low)?.forEach { found -> latin.indices.firstOrNull { found.groups[it + 1] != null }?.let { counts.merge(latin[it], 1, Int::plus) } }
            if (counts.isEmpty()) return@mapNotNull null
            // A word in the title counts like five in the text.
            val title = text.title.lowercase()
            for (word in counts.keys.toList()) if (word in title) counts.merge(word, 5, Int::plus)
            val at = weights.keys.map { low.indexOf(it) }.filter { it >= 0 }.minOrNull() ?: 0
            Row(text, counts, maxOf(1, whole.codePointCount(0, whole.length)), around(whole, at, 80, 240))
        }
        if (rows.isEmpty()) return emptyList()
        val holders = mutableMapOf<String, Int>()
        for (row in rows) for (word in row.counts.keys) holders.merge(word, 1, Int::plus)
        val average = rows.sumOf { it.length.toDouble() } / rows.size
        val known = HashSet<String>()
        return rows.map { row ->
            val score = row.counts.entries.sumOf { (word, count) ->
                val inverse = ln(1 + (texts.size - holders.getValue(word) + 0.5) / (holders.getValue(word) + 0.5))
                weights.getValue(word) * inverse * count * 2.4 / (count + 1.4 * (0.28 + 0.72 * row.length / average))
            }
            row.text.run { Candidate(id, title, day, listOf(kind, source).filter { it.isNotEmpty() }.joinToString("/"), row.passage, score) }
        }.sortedByDescending { it.score }.filter { known.add(it.title.replace(SPACES, "").lowercase() + "|" + it.day) }.take(MOST_SCREENED)
    }

    // What the model thinks of them

    private val JUDGED = Regex("^\\s*\\[?(\\d+)\\]?\\s*[|｜]\\s*([0-5])\\s*[|｜]", RegexOption.MULTILINE)

    /** The best ones first. What the model said nothing about stays among them. */
    suspend fun screen(topic: String, all: List<Candidate>, meaning: String, ask: Ask): List<Candidate> =
        SpeechScript.parallel(all.chunked(BATCH)) { batch ->
            val items = batch.withIndex().joinToString("\n\n") { (place, it) -> "[${place + 1}] 标题：${it.title}\n    日期：${it.day}｜位置：${it.place}\n    片段：${it.passage}" }
            val answer = try { ask.ask(Prompts.fill(Prompts.topicScreen, "topic" to topic, "meaning" to if (meaning.isEmpty()) "" else "（指：$meaning）", "items" to items), 2000, 300) }
                catch (failure: ModelClient.Failure) { if (failure.isAboutText) "" else throw failure }
            val judged = JUDGED.findAll(answer).associate { it.groupValues[1].toIntOrNull() to it.groupValues[2].toInt() }
            batch.mapIndexed { place, it -> it.copy(relevance = judged[place + 1] ?: 2) }
        }.flatten().sortedWith(compareByDescending<Candidate> { it.relevance }.thenByDescending { it.score })
}
