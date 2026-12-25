package dev.sparkcloud.spark2.core

/** What a model is asked for the summary of an episode or an article, and how its answer is read. The rules are those of `EpisodePrompt.swift`. */
internal object EpisodePrompt {
    data class Summary(val tldr: String = "", val body: String = "", val guests: List<String> = emptyList(), val topics: List<String> = emptyList())

    /** The most characters of a text that are sent. */
    const val MOST = 120_000

    // Episodes

    private const val ROLE = "你是播客/视频节目内容编辑。下面是该节目其中一期内容（访谈/对谈/独白等）的自动语音转写文字记录，可能包含少量识别错误，请结合上下文合理理解。"
    private val TIERS = listOf(
        "3-5 条，每条一句话" to "2-4",
        "6-9 条，每条 1-2 句话，写出具体的论据、数据或例子" to "3-6",
        "10-15 条，每条 2-3 句话展开：具体说了什么、依据是什么（数据/案例/人名/产品名保留原文）、为什么重要；要覆盖全期所有主要话题，不要只写前半段" to "4-8",
    )

    fun clock(seconds: Int): String {
        fun two(number: Int) = number.toString().padStart(2, '0')
        return if (seconds >= 3600) "${seconds / 3600}:${two(seconds % 3600 / 60)}:${two(seconds % 60)}" else "${seconds / 60}:${two(seconds % 60)}"
    }

    /** Longer episodes get more points. */
    fun tier(seconds: Int, text: String): Int {
        var minutes = seconds / 60.0
        if (seconds == 0 && text.isNotEmpty()) minutes = text.length / if (text.take(5000).count { it < '\u0080' } > 2500) 900.0 else 250.0
        return if (minutes <= 35) 0 else if (minutes <= 75) 1 else 2
    }

    fun episode(title: String, seconds: Int, parts: List<Transcript.Part>): String {
        val plain = parts.joinToString("\n") { it.text }
        val isChinese = SpeechScript.chineseShare(plain.take(5000)) > 0.5
        val hasTimes = parts.any { it.at > 0 }
        val text = if (hasTimes) parts.joinToString("\n") { "[${clock(it.at.toInt())}] ${it.text}" } else plain
        val (points, segments) = TIERS[tier(seconds, plain)]
        return Prompts.fill(Prompts.episode,
            "role_context" to ROLE, "title" to title, "duration" to clock(seconds), "points" to points, "segments" to segments,
            "segment_heading" to if (hasTimes) "[这一段开始的时间，照抄文字记录里的时间戳] 段落标题" else "段落标题",
            "quote_time" to if (hasTimes) "和时间 [m:ss]" else "",
            "zh_rule" to if (isChinese) "\n（这是中文节目：除了人名、公司名、产品名和业内通用的术语，不要夹英文词句。）" else "",
            "quote_rule" to if (isChinese) "用中文写，嘉宾说的是英文就只写中文译文" else "保留原文，非中文的在后面括号里给出中文翻译",
            "transcript_note" to if (hasTimes) "（每段开头方括号里是时间戳）" else "",
            "transcript" to text.firstPoints(MOST + if (hasTimes) 10 * minOf(parts.size, 4000) else 0))
    }

    fun parse(answer: String): Summary {
        val head = mutableMapOf("TLDR" to "", "嘉宾" to "", "话题" to "")
        val body = mutableListOf<String>()
        var isHead = true
        for (line in answer.trim().split("\n")) {
            val clean = line.trim().trimStart('-', '*', '#', '>', ' ').replace("**", "").trim()
            val colon = clean.indexOfAny(charArrayOf(':', '：'))
            val key = if (isHead && colon >= 0) clean.substring(0, colon).trim().uppercase() else ""
            if (key in head) { head[key] = clean.substring(colon + 1).trim(); continue }
            if (line.isNotBlank()) isHead = false
            body += line
        }
        val text = body.joinToString("\n").trim()
        val first = body.firstOrNull { it.isNotBlank() && !it.trim().startsWith("#") }.orEmpty().trimStart('#', '-', '*', ' ').trim()
        return Summary(head.getValue("TLDR").ifEmpty { first.firstPoints(60) }, text.ifEmpty { answer.trim() }, names(head.getValue("嘉宾")), names(head.getValue("话题")))
    }

    /** What a model wrote stays inside its own part of the article: a comment or a block that it opens would hide everything after it. */
    fun contained(text: String): String {
        var open: String? = null
        for (line in text.lineSequence().map { it.trim() }) {
            val mark = listOf("```", "~~~").firstOrNull(line::startsWith)
            if (open == null) open = mark ?: if (line.startsWith("$$") && "$$" !in line.drop(2)) "$$" else if (line == "\\[") "\\]" else null
            else if (line.startsWith(open) || (open == "$$" || open == "\\]") && line.endsWith(open)) open = null
        }
        return (if (open == null) text else "$text\n$open").replace("<!--", "< !--")
    }

    /** A comma in brackets belongs to the name. */
    private fun names(text: String): List<String> {
        val names = mutableListOf(StringBuilder())
        var depth = 0
        for (char in text) {
            if (char in "(（[【") depth += 1
            if (char in ")）]】" && depth > 0) depth -= 1
            if (char in ",，、" && depth == 0) names += StringBuilder() else names.last().append(char)
        }
        return names.map { it.trim().toString() }.filter { it.isNotEmpty() && it != "无" }
    }

    private val TIME = Regex("\\[(\\d{1,2}(?::\\d{2}){1,2})\\](?!\\()")

    /** The times in the summary lead to that place of the video. */
    fun linked(text: String, video: String?): String =
        if (video == null) text else TIME.replace(text) { "[${it.groupValues[1]}](https://www.youtube.com/watch?v=$video&t=${FeedReader.seconds(it.groupValues[1])}s)" }

    // Articles

    /** [used] were given before. Without them every article would get words of its own. */
    fun article(source: String, title: String, text: String, used: List<String> = emptyList()): String = Prompts.fill(Prompts.article, "source" to source, "title" to title,
        "existing" to existing(used), "text" to text.firstPoints(MOST))

    /** The guide of a paper, word for word as in Spark 1.0. */
    fun paper(source: String, title: String, text: String, used: List<String> = emptyList()): String =
        Prompts.fill(Prompts.paper, "source" to source, "title" to title, "existing" to existing(used), "text" to text)

    private fun existing(used: List<String>) = if (used.isEmpty()) "" else "\n已经用过的标签（合适就沿用同一个写法，不合适再起新的）：" + used.take(USED_TAGS).joinToString("、") + "\n"

    private val RULE = Regex("-{3,}|\\*{3,}|_{3,}")
    private val OWN = Regex("#+\\s*(正文|摘要)")
    private val LARGE = Regex("^#{1,2}\\s+")

    /** A heading of the model must not end the section of the guide. */
    fun parsePaper(answer: String): Summary = parseArticle(answer).let { found ->
        found.copy(body = found.body.lines().map { it.trim() }.filterNot(RULE::matches).joinToString("\n") { line ->
            OWN.matchEntire(line)?.let { "**${it.groupValues[1]}**" } ?: line.replace(LARGE, "### ")
        })
    }

    const val USED_TAGS = 40
    private val TAGS = Regex("[\\s\\-*#>]*TAGS\\**\\s*[:：]\\**(.*)", RegexOption.IGNORE_CASE)

    /** The tags stand beside the article and not in its summary. */
    fun parseArticle(answer: String): Summary {
        var tldr = ""
        var tags: List<String>? = null
        val lines = mutableListOf<String>()
        for (line in answer.trim().split("\n")) if (line.trim().uppercase().startsWith("TLDR:")) tldr = line.substringAfter(':').trim()
            else (if (tags == null) TAGS.matchEntire(line) else null)?.let { tags = ArticleTags.read(it.groupValues[1]) } ?: lines.add(line)
        return Summary(tldr.ifEmpty { lines.firstOrNull().orEmpty().trimStart('-', ' ').trim().firstPoints(60) }, lines.joinToString("\n").trim().ifEmpty { answer.trim() }, topics = tags.orEmpty())
    }
}
