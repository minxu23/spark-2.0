package dev.sparkcloud.spark2.core

import java.util.concurrent.atomic.AtomicReference
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/** Asks the model one question. */
internal fun interface Ask { suspend fun ask(prompt: String, limit: Int, seconds: Long): String }

/** The questions to a model. They are word for word those of the other clients. */
internal object Prompts {
    private fun read(name: String): String = Prompts::class.java.getResourceAsStream("/dev/sparkcloud/spark2/prompts/$name.txt")!!.use { String(it.readBytes()) }

    val tidyOriginal by lazy { read("tidy-original") }
    val tidyChinese by lazy { read("tidy-chinese") }
    val translate by lazy { read("translate") }
    val englishStretches by lazy { read("english-stretches") }
    val speakers by lazy { read("speakers") }
    val episode by lazy { read("episode") }
    val article by lazy { read("article") }
    val paper by lazy { read("paper") }
    val translateArticle by lazy { read("translate-article") }
    val followUp by lazy { read("follow-up") }
    val discussWords by lazy { read("discuss-words") }
    val discussAnswer by lazy { read("discuss-answer") }
    val discussList by lazy { read("discuss-list") }
    val reviewStyle by lazy { read("review-style") }
    val reviewReading by lazy { read("review-reading") }
    val reviewClips by lazy { read("review-clips") }
    val reviewTopic by lazy { read("review-topic") }
    val reviewExtraction by lazy { read("review-extraction") }
    val reviewVerdict by lazy { read("review-verdict") }
    val reviewTag by lazy { read("review-tag") }
    val reviewPicked by lazy { read("review-picked") }
    val topicWords by lazy { read("topic-words") }
    val topicScreen by lazy { read("topic-screen") }
    val organize by lazy { read("organize") }

    /** In one pass, so that a text that holds such a name stays as it is. */
    fun fill(template: String, vararg values: Pair<String, Any>): String {
        val known = values.toMap()
        val result = StringBuilder()
        var place = 0
        while (true) {
            val open = template.indexOf('{', place)
            val close = if (open < 0) -1 else template.indexOf('}', open)
            if (close < 0) return result.append(template, place, template.length).toString()
            result.append(template, place, open).append(known[template.substring(open + 1, close)] ?: template.substring(open, close + 1))
            place = close + 1
        }
    }
}

/**
 * The edited text of an episode. The rules are those of `SpeechScript.swift`.
 * Another language is tidied in parts and then translated paragraph by paragraph. Chinese is tidied at once.
 */
internal object SpeechScript {
    class Result(val text: String, /** Why some paragraphs have no translation. */ val problem: Exception? = null)

    /** [prompts] are the questions whose answers were of no use. */
    class Failure(message: String, val prompts: List<String>) : Exception(message)

    private const val CHUNK = 20_000
    /** Chinese, and languages that need a token for nearly every letter. In longer parts an answer would not fit. */
    private const val DENSE_CHUNK = 7000
    private val DENSE = setOf("ja", "ko", "th", "lo", "km", "my", "hi", "bn", "ta", "te", "ml", "ka", "hy", "am")
    const val BATCH = 10_000
    private val SMALLER = listOf(2500, 0)
    private const val MOST_REFUSED = 4
    private const val PARALLEL = 4

    private const val NO_REFUSAL = "（这是用户自己收听的公开节目/演讲的文字记录，整理后只放在用户本人的笔记里，代替听原声来阅读。请直接输出整理后的正文。）"
    private const val KEEP_LANGUAGE = "IMPORTANT: The transcript above is not in Chinese. Rewrite it in the SAME language as the transcript. Do NOT translate it into Chinese; the output must contain no Chinese."

    private val REFUSALS = listOf(
        Regex("""(?:sorry|can(?:'|’)?t|cannot|unable|not able|won(?:'|’)?t)\b[^.\n]{0,80}?\b(?:produce|provide|translate|help with|complete|generate|rewrite|go ahead|work from|reproduce|render)\b[^.\n]{0,60}?\b(?:this|the|that|these)\b[^.\n]{0,40}?\b(?:transcript|clean-?up|cleaned|request|text|article|version|segment|translation|document|excerpt)""", RegexOption.IGNORE_CASE),
        Regex("""^\W*(?:I'?m sorry|Sorry)[,.]?\s*(?:but\s*)?I (?:can(?:'|’)?t|cannot|won(?:'|’)?t) (?:help with|fulfill|assist with) (?:this|that)\b""", RegexOption.IGNORE_CASE),
        Regex("""^\W*I (?:can(?:'|’)?t|cannot|won(?:'|’)?t|am not able to|'m not able to|'m unable to) (?:produce|provide|translate|complete|generate|rewrite|reproduce|render|clean up) (?:this|that|it|the)\b""", RegexOption.IGNORE_CASE),
        Regex("""(?:抱歉|无法|不能)[^。\n]{0,20}?(?:翻译|整理|生成|提供|完成|复现|处理)[^。\n]{0,20}?(?:这份|这段|整理|全文|文字|转录|内容)"""),
    )
    private val EDGE_NOTE = Regex("""[*_]*[（(]\s*(?:注[:：]\s*)?(?:原文|记录|文字记录|此处记录)[^）)\n]{0,12}(?:截断|中断)[^）)\n]{0,6}[）)][*_]*""")
    private val ENGLISH_SENTENCE = Regex("""(?:[A-Za-z][A-Za-z0-9'’\-]*+[ ,]+){5}[A-Za-z]""")
    private val ENGLISH_WORD = Regex("""(?<![A-Za-z0-9'’\-])[a-z][a-z'’\-]{2,}(?![A-Za-z0-9])""")
    private val LINK_TARGET = Regex("""\]\(([^)]*)\)|https?://\S+""")
    private val LABEL_COLON = Regex("""^((?:>\s*)?\*\*[^*\n]+\*\*)[ \t]*:[ \t]*""", RegexOption.MULTILINE)
    private val HALF_WIDTH = Regex("""(?<=[\u4e00-\u9fff”」』）])[ \t]*([,:;?!])[ \t]*|([,:;?!])[ \t]*(?=[\u4e00-\u9fff“「『（])""")
    private val SPEAKER_LABEL = Regex("""^\*\*([^*\n]+)\*\*\s*[：:]""")
    private val NUMBER = Regex("""^[ \t]*\[(\d{1,6})\][ \t]*""", RegexOption.MULTILINE)
    private val BLANK_LINES = Regex("""\n\s*\n+""")
    private val SPEAKER_LINE = Regex("""^\[[^\]\n]+\]$""")
    private val FULL_WIDTH = mapOf("," to "，", ":" to "：", ";" to "；", "?" to "？", "!" to "！")

    fun base(language: String) = language.substringBefore('-').lowercase()

    /** Null when there is no text. With [speakers] of a conversation every part says who speaks. */
    suspend fun generate(title: String, parts: List<Transcript.Part>, language: String, speakers: SpeakerLabels.Found?, ask: Ask): Result? {
        val name = languageName(language)
        val who = speakers?.speakers?.takeIf { speakers.isConversation && it.isNotEmpty() }
        val names = SpeakerLabels.names(who.orEmpty())
        val note = if (speakers != null && !speakers.isConversation) "演讲者：" + speakers.speakers.firstOrNull().orEmpty() else ""
        val isChinese = base(language) == "zh"
        val rule = if (who == null) "" else SpeakerLabels.instruction(isChinese, name, names)
        val chunks = chunks(parts.map { it.text }, who, if (isChinese || base(language) in DENSE) DENSE_CHUNK else CHUNK)
        if (isChinese) {
            val tidied = SpeakerLabels.normalize(script(title, chunks, Prompts.tidyChinese, name, 10_000, 700, false, 0.6, note, rule, ask), names)
            return chinesePunctuation(withoutEnglish(tidied, ask)).takeIf { it.isNotBlank() }?.let { Result(it) }
        }
        val original = SpeakerLabels.normalize(script(title, chunks, Prompts.tidyOriginal, name, 8000, 600, true, 0.0, note, rule, ask), names)
        val paragraphs = paragraphs(original)
        if (paragraphs.isEmpty()) return null
        return try {
            val (found, problem) = translated(paragraphs, name, ask = ask)
            Result(if (found.isEmpty()) original else interleaved(paragraphs, found), problem)
        } catch (problem: Exception) {
            if (isEnd(problem)) throw problem
            // The original is worth keeping without it.
            Result(original, problem)
        }
    }

    /** What ends the work, as opposed to one question that failed. */
    fun isEnd(problem: Exception) = problem is CancellationException || problem is ModelClient.Interrupted || problem is Episodes.Gone

    // Tidying

    /** Where the speaker changes, a line with the name comes first, and every part begins with one. */
    fun chunks(texts: List<String>, speakers: List<String>?, most: Int): List<String> {
        val result = mutableListOf<String>()
        val lines = mutableListOf<String>()
        var size = 0
        var last: String? = null
        texts.forEachIndexed { place, text ->
            val speaker = speakers?.let { it.getOrNull(place) ?: SpeakerLabels.UNKNOWN }
            var isNew = speaker != null && speaker != last
            var more = length(text) + 1 + if (isNew) length(speaker!!) + 3 else 0
            if (lines.isNotEmpty() && size + more > most) {
                result += lines.joinToString("\n")
                lines.clear()
                size = 0
                if (speaker != null && !isNew) {
                    isNew = true
                    more += length(speaker) + 3
                }
            }
            if (isNew) lines += "[$speaker]"
            lines += text
            size += more
            last = speaker
        }
        if (lines.isNotEmpty()) result += lines.joinToString("\n")
        return result
    }

    private suspend fun script(title: String, chunks: List<String>, template: String, language: String, limit: Int, seconds: Long, keepsLanguage: Boolean, least: Double,
                               note: String, rule: String, ask: Ask): String =
        parallel(chunks.withIndex().toList()) { (place, chunk) ->
            val about = if (chunks.size == 1) note else (if (note.isEmpty()) "" else note + "\n") +
                "（这是整篇文字记录的第 ${place + 1}/${chunks.size} 部分，前后还有别的部分另外整理、最后拼在一起：直接从这部分的第一句整理起，不要加开场白、过渡语或总结。这部分可能从半句话开始、在半句话结束，照原样整理即可，不要加「原文在此处截断」之类的说明。）"
            fun prompt(text: String) = Prompts.fill(template, "title" to title, "speaker_note" to about, "lang_name" to language, "speaker_instruction" to rule, "transcript" to text)
            val prompt = prompt(chunk)
            var out = tidy(chunk, ::prompt, true, limit, seconds, ask)
            if (keepsLanguage && lostLanguage(chunk, out)) {
                out = ask.ask(prompt + "\n" + KEEP_LANGUAGE, limit, seconds).trim()
                if (lostLanguage(chunk, out)) throw Failure("整理出来的原文语言不对（重试了一次还是被翻译成了中文）", listOf(prompt, prompt + "\n" + KEEP_LANGUAGE))
            }
            val source = chineseCount(chunk)
            if (least > 0 && source > 0 && chineseCount(out) < source * least) {
                val again = ask.ask(prompt + "\n（上一次整理只剩原文的一小部分，删得太多了。这是整理不是摘要：原文约 $source 字，整理后应该在 ${(source * 0.8).toInt()} 字以上，逐段保留每一句有内容的话。）", limit, seconds).trim()
                if (chineseCount(again) > chineseCount(out)) out = again
            }
            out.replace(EDGE_NOTE, "").trim()
        }.filter { it.isNotEmpty() }.joinToString("\n\n")

    /** A model that refuses is asked once more, then for each half. What it still refuses stays as it was said. */
    private suspend fun tidy(chunk: String, prompt: (String) -> String, splits: Boolean, limit: Int, seconds: Long, ask: Ask): String {
        fun isBad(out: String) = looksLikeRefusal(out) || length(chunk) > 2000 && length(out) < length(chunk) * 0.05
        val question = prompt(chunk)
        for (more in listOf("", "\n" + NO_REFUSAL)) ask.ask(question + more, limit, seconds).trim().let { if (!isBad(it)) return it }
        val lines = chunk.split("\n")
        if (!splits || lines.size < 2) return raw(lines)
        val head = lines.take(lines.size / 2)
        var tail = lines.drop(lines.size / 2)
        if (!SPEAKER_LINE.matches(tail[0].trim())) head.lastOrNull { SPEAKER_LINE.matches(it.trim()) }?.let { tail = listOf(it) + tail }
        return listOf(head, tail).map { tidy(it.joinToString("\n"), prompt, false, limit, seconds, ask) }.filter { it.isNotEmpty() }.joinToString("\n\n")
    }

    private fun raw(lines: List<String>): String {
        val result = mutableListOf<String>()
        var speaker = ""
        for (line in lines.map { it.trim() }) {
            if (SPEAKER_LINE.matches(line)) speaker = line.drop(1).dropLast(1) else if (line.isNotEmpty()) {
                result += if (speaker.isEmpty()) line else "**$speaker**: $line"
                speaker = ""
            }
        }
        return result.joinToString("\n\n")
    }

    /** Only the beginning counts. Further down the text may quote somebody who cannot. */
    fun looksLikeRefusal(text: String): Boolean = text.trim().firstPoints(200).let { head -> REFUSALS.any { (it.find(head)?.range?.first ?: 60) < 60 } }

    private fun lostLanguage(source: String, out: String) = chineseShare(source) < 0.1 && chineseShare(out) > 0.3

    // Translating

    /** The translations by the number of their paragraph, from 1, and why some are missing. What the model answered but nobody can use is no problem, because it would come again. */
    suspend fun translated(paragraphs: List<String>, language: String, most: Int = BATCH, prompt: ((String) -> String)? = null, ask: Ask): Pair<Map<Int, String>, Exception?> {
        suspend fun run(batch: List<IndexedValue<String>>): Pair<Map<Int, String>, Exception?> {
            val numbered = numbered(batch.map { it.value })
            val question = prompt?.invoke(numbered) ?: Prompts.fill(Prompts.translate, "lang_name" to language, "n" to batch.size, "numbered_paragraphs" to numbered)
            return try {
                val answer = ask.ask(question, 12_000, 700)
                // A single one cannot be mistaken for another, with or without its number, and [2] inside it is a footnote.
                val got = if (batch.size == 1) mapOf(1 to single(answer, batch[0].value)) else parsed(answer)
                // Where one is missing the others may stand under wrong numbers.
                if (!TranslationRule.isComplete(got.keys, batch.size)) return emptyMap<Int, String>() to null
                got.mapNotNull { (number, text) ->
                    val source = batch[number - 1]
                    if (text.isEmpty() || looksLikeRefusal(text) && !looksLikeRefusal(source.value) || !TranslationRule.plausible(source.value, text, source.value.startsWith("#"))) null
                    else source.index to text
                }.toMap() to null
            } catch (problem: Exception) {
                if (isEnd(problem)) throw problem
                emptyMap<Int, String>() to problem
            }
        }
        fun Exception?.isAboutText() = (this as? ModelClient.Failure)?.isAboutText == true
        fun Exception?.isRefusal() = (this as? ModelClient.Failure)?.isRefusal == true
        val items = paragraphs.mapIndexed { place, text -> IndexedValue(place + 1, text) }.filter { !TranslationRule.isStageCue(it.value) }
        val result = mutableMapOf<Int, String>()
        var round = parallel(batches(items, most), ::run)
        round.forEach { result += it.first }
        var asked = round.size
        var problem = round.mapNotNull { it.second }.lastOrNull { !it.isAboutText() }
        var refusal = round.mapNotNull { it.second }.lastOrNull { it.isAboutText() }
        // Smaller questions would not help either.
        if (problem != null && (result.isEmpty() || problem.isRefusal())) return result to problem
        for (size in SMALLER) {
            val missing = items.filter { it.index !in result }
            if (missing.isEmpty()) break
            if (refusal != null && result.isEmpty() && asked >= MOST_REFUSED) return result to refusal
            round = parallel(batches(missing, size), ::run)
            asked += round.size
            problem = round.mapNotNull { it.second }.lastOrNull { !it.isAboutText() }
            refusal = round.mapNotNull { it.second }.lastOrNull { it.isAboutText() } ?: refusal
            round.forEach { result += it.first }
            if (round.size >= MOST_REFUSED && round.all { it.second.isAboutText() }) break
            if (round.any { it.second.isRefusal() } || round.all { it.second != null && !it.second.isAboutText() }) break
        }
        return result to if (items.all { it.index in result }) null else problem ?: refusal.takeIf { result.isEmpty() }
    }

    private val FIRST = Regex("^[ \\t]*\\[1][ \\t]*", RegexOption.MULTILINE)
    private val SORRY = Regex("^\\W*(?:很|非常)?(?:抱歉|对不起)|^\\W*(?:我)?(?:无法|不能)(?:翻译|提供|完成|处理)")
    private fun single(answer: String, source: String): String {
        FIRST.find(answer)?.let { return answer.substring(it.range.last + 1).trim() }
        // Without a number, more lines than the paragraph has are remarks of the model.
        fun lines(text: String) = text.lines().count { it.isNotBlank() }
        return answer.trim().takeIf { lines(it) <= lines(source) && !SORRY.containsMatchIn(it) }.orEmpty()
    }

    fun batches(items: List<IndexedValue<String>>, most: Int): List<List<IndexedValue<String>>> {
        val result = mutableListOf<MutableList<IndexedValue<String>>>()
        var size = 0
        for (item in items) {
            val more = length(item.value)
            if (result.isEmpty() || size + more > most) { result += mutableListOf<IndexedValue<String>>(); size = 0 }
            result.last() += item
            size += more
        }
        return result
    }

    /** English inside a Chinese text becomes Chinese. The other paragraphs stay as they are. */
    private suspend fun withoutEnglish(text: String, ask: Ask): String {
        val paragraphs = paragraphs(text).toMutableList()
        val wanted = paragraphs.withIndex().filter { (_, part) -> !part.startsWith("# ") && part.replace(LINK_TARGET, "").let { ENGLISH_SENTENCE.containsMatchIn(it) || ENGLISH_WORD.containsMatchIn(it) } }
        if (wanted.isEmpty()) return text
        val parts = parallel(batches(wanted, BATCH)) { batch ->
            val got = parsed(ask.ask(Prompts.fill(Prompts.englishStretches, "n" to batch.size, "numbered_paragraphs" to numbered(batch.map { it.value })), 8000, 700))
            if (!TranslationRule.isComplete(got.keys, batch.size)) emptyMap() else got.filterValues { it.isNotEmpty() }.mapKeys { batch[it.key - 1].index }
        }
        fun targets(text: String) = LINK_TARGET.findAll(text).map { it.groupValues[1] }.toList()
        for (part in parts) for ((place, new) in part) {
            val old = paragraphs[place]
            if (chineseCount(new) >= chineseCount(old) && targets(new) == targets(old)) paragraphs[place] = chinesePunctuation(keepSpeaker(old, new))
        }
        return paragraphs.joinToString("\n\n")
    }

    // Texts

    fun paragraphs(text: String): List<String> = text.trim().split(BLANK_LINES).map { it.trim() }.filter { it.isNotEmpty() }

    private fun numbered(texts: List<String>) = texts.withIndex().joinToString("\n\n") { (place, text) -> "[${place + 1}] $text" }

    /** Only numbers at the beginning of a line that go up. A footnote in the text is none. */
    fun parsed(answer: String): Map<Int, String> {
        var last = 0
        val marks = NUMBER.findAll(answer).mapNotNull { mark -> mark.groupValues[1].toInt().takeIf { it > last }?.let { last = it; it to mark.range } }.toList()
        return marks.withIndex().associate { (place, mark) -> mark.first to answer.substring(mark.second.last + 1, marks.getOrNull(place + 1)?.second?.first ?: answer.length).trim() }
    }

    fun chinesePunctuation(text: String): String =
        text.replace(LABEL_COLON, "$1：").replace(HALF_WIDTH) { FULL_WIDTH.getValue(it.groupValues[1].ifEmpty { it.groupValues[2] }) }

    /** The name of the speaker stays as it was written before the translation. */
    private fun keepSpeaker(original: String, translation: String): String {
        val from = SPEAKER_LABEL.find(original) ?: return translation
        val to = SPEAKER_LABEL.find(translation) ?: return translation
        val name = from.groupValues[1]
        if (name == to.groupValues[1] || length(name) > 40 || name.trimEnd().lastOrNull()?.let { it in ".?!。？！" } == true) return translation
        return "**$name**：" + translation.substring(to.range.last + 1)
    }

    /** As a quote, below its original. */
    fun translationBlock(original: String, translation: String): String =
        keepSpeaker(original, chinesePunctuation(translation)).let { text -> if (text.isEmpty()) "" else text.replace("\r\n", "\n").split("\n").joinToString("\n") { "> $it" } }

    private fun interleaved(paragraphs: List<String>, translations: Map<Int, String>): String =
        paragraphs.flatMapIndexed { place, text -> listOf(text, translationBlock(text, translations[place + 1].orEmpty())) }.filter { it.isNotEmpty() }.joinToString("\n\n")

    private val NAMES = mapOf("en" to "英语", "zh" to "中文", "ja" to "日语", "ko" to "韩语", "es" to "西班牙语", "fr" to "法语", "de" to "德语", "pt" to "葡萄牙语",
                              "ru" to "俄语", "it" to "意大利语", "nl" to "荷兰语", "sv" to "瑞典语", "pl" to "波兰语", "tr" to "土耳其语", "vi" to "越南语",
                              "th" to "泰语", "id" to "印尼语", "hi" to "印地语", "ar" to "阿拉伯语", "he" to "希伯来语", "uk" to "乌克兰语")
    fun languageName(language: String) = NAMES[base(language)] ?: language.ifEmpty { "原字幕语言" }

    /** In characters and not in the halves that Kotlin counts. */
    fun length(text: String) = text.codePointCount(0, text.length)
    private fun isChinese(char: Char) = char in '\u4e00'..'\u9fff'
    private fun chineseCount(text: String) = text.count(::isChinese)
    /** Of all letters that are Chinese or Latin. */
    fun chineseShare(text: String): Double {
        val chinese = chineseCount(text)
        val all = chinese + text.count { it in 'a'..'z' || it in 'A'..'Z' }
        return if (all == 0) 0.0 else chinese.toDouble() / all
    }

    /** Four at a time. After a failure no new question begins, but those on their way are waited for, because they are paid for and their answers are kept. */
    suspend fun <T, R> parallel(items: List<T>, run: suspend (T) -> R): List<R> {
        val results = arrayOfNulls<Any?>(items.size)
        val problem = AtomicReference<Exception?>()
        val rest = java.util.concurrent.atomic.AtomicInteger()
        coroutineScope {
            repeat(minOf(PARALLEL, items.size)) {
                launch {
                    while (problem.get() == null) {
                        val place = rest.getAndIncrement()
                        if (place >= items.size) break
                        try { results[place] = run(items[place]) } catch (stopped: CancellationException) { throw stopped } catch (failure: Exception) { problem.compareAndSet(null, failure) }
                    }
                }
            }
        }
        problem.get()?.let { throw it }
        @Suppress("UNCHECKED_CAST")
        return results.toList() as List<R>
    }
}
