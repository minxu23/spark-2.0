package dev.sparkcloud.spark2.core

/** Guesses who speaks in an episode. The rules are those of `SpeakerLabels.swift`. An episode whose speakers cannot be told is kept without names. */
internal object SpeakerLabels {
    class Found(/** False for one person whose name stands in the title. */ val isConversation: Boolean, /** One for every paragraph. */ val speakers: List<String>)

    const val UNKNOWN = "未知发言人"
    private const val BATCH_LETTERS = 100_000
    private const val BATCH_PARAGRAPHS = 200

    private val SINGLE_NAME = Regex("""^([A-Z][^\-–:]{1,60}?)\s*[-–:]\s+\S""")
    private val LABEL_LINE = Regex("""^(\s*)\*\*([^*\n]{1,40})\*\*(\s*[：:])""", RegexOption.MULTILINE)
    /** Kinds of sessions, and whether several people talk there. */
    private val SESSIONS = listOf(
        """\bfireside(?:\s+chat)?\b|炉边(?:对话|谈话|访谈)""" to true,
        """(^|[:：–—])\s*panel\b(?![-\s]+(?:level|packaging|manufacturing)\b)|\bpanel\s+(?:discussion|of\s+experts|on)\b|\bpanel\s*$|专家讨论|小组讨论""" to true,
        """\bround[\s-]*table\b|圆桌""" to true,
        """\bq\s*&\s*a\b|\bquestions\s+and\s+answers\b|问答""" to true,
        """\b(?:open\s+discussion|in\s+conversation|conversation\s+with|dialogue|interview)\b|对谈|对话|访谈""" to true,
        """^\s*workshop\s*[:：–—-]|工作坊""" to false,
        """^\s*startup\s+spotlight\s*[:：–—-]""" to false,
    ).map { (pattern, isConversation) -> Regex(pattern, RegexOption.IGNORE_CASE) to isConversation }
    private val TITLE_NUMBER = Regex("""^\s*(?:\[\d+\]|\d{4,6})\s*""")
    private val ANSWER_LINE = Regex("""(\d{1,6})\s*[:：]\s*(\S.*)$""")
    private val TAIL = Regex("""\s*[（(][^）)]*[）)]$""")
    private val BRACKETS = Regex("""^[\[【](.+)[\]】]$""")
    private val ROLE = Regex("""^发言人\s*[：:]?\s*(?=.)""")

    /** Null when this kind of session is a plain talk. */
    private fun session(title: String): Boolean? = title.replaceFirst(TITLE_NUMBER, "").let { text -> SESSIONS.firstOrNull { it.first.containsMatchIn(text) }?.second }

    /** The name in 「Name - Title」. */
    fun singleSpeaker(title: String): String? {
        val text = title.trim()
        if (text.isEmpty() || session(text) != null) return null
        return SINGLE_NAME.find(text)?.groupValues?.get(1)?.trim()?.takeIf { it.split(Regex("\\s+")).size in 1..5 }
    }

    /** Null when they cannot be told, also because the model does not want to. Any other failure is thrown. */
    suspend fun label(title: String, texts: List<String>, about: String, show: String, isShow: Boolean, ask: Ask): Found? {
        if (texts.isEmpty()) return null
        if (!isShow) {
            singleSpeaker(title)?.let { name -> return Found(false, List(texts.size) { name }) }
            if (session(title) != true) return null
        }
        val labels = try { guess(title, texts, about, show, ask) } catch (problem: Exception) {
            if ((problem as? ModelClient.Failure)?.isAboutText != true) throw problem
            return null
        }
        val speakers = texts.indices.map { labels[it + 1] ?: UNKNOWN }
        return if (names(speakers).isEmpty()) null else Found(true, speakers)
    }

    private suspend fun guess(title: String, texts: List<String>, about: String, show: String, ask: Ask): Map<Int, String> {
        val batches = mutableListOf<MutableList<IndexedValue<String>>>()
        var size = 0
        texts.forEachIndexed { place, text ->
            val line = "[${place + 1}] $text"
            val more = SpeechScript.length(line) + 2
            if (batches.isEmpty() || size + more > BATCH_LETTERS || batches.last().size >= BATCH_PARAGRAPHS) { batches += mutableListOf<IndexedValue<String>>(); size = 0 }
            batches.last() += IndexedValue(place + 1, line)
            size += more
        }
        val labels = linkedMapOf<Int, String>()
        val line = if (show.isNotEmpty() && show !in title) "\n所属节目/会议：$show" else ""
        for (batch in batches) {
            val known = names(labels.values.toList())
            val first = batch.first().index
            val last = batch.last().index
            val prompt = Prompts.fill(Prompts.speakers, "title" to title, "lo" to first, "hi" to last, "lo_next" to first + 1, "count" to batch.size, "show_line" to line,
                "description" to about.firstPoints(3000) + if (known.isEmpty()) "" else "\n\n（这是同一场对话的后半部分，前面已经识别出这些发言人，请沿用同样的写法：" + known.joinToString("、") + "）",
                "numbered_paragraphs" to batch.joinToString("\n\n") { it.value })
            var got = parsed(ask.ask(prompt, 4000, 300), first, last)
            if (got.size < 0.8 * batch.size) {
                val again = parsed(ask.ask(prompt + "\n\n（注意：从 $first 到 $last 每段一行，直接从「$first:」开始写，不要任何说明。）", 4000, 300), first, last)
                if (again.size > got.size) got = again
            }
            labels += got
        }
        return labels
    }

    /** The last answer for a number counts. A model may begin every batch with 1. */
    fun parsed(answer: String, first: Int, last: Int): Map<Int, String> {
        val pairs = answer.lines().mapNotNull { ANSWER_LINE.find(it) }.map { it.groupValues[1].toInt() to it.groupValues[2].trim().firstPoints(60) }
        val shift = if (first > 1 && pairs.firstOrNull()?.first == 1) first - 1 else 0
        return pairs.map { it.first + shift to it.second }.filter { it.first in first..last }.toMap()
    }

    /** In the order in which they speak. */
    fun names(speakers: List<String>) = speakers.filter { it.isNotEmpty() && it != UNKNOWN }.distinct()

    /** The rule about names for the edited text. */
    fun instruction(isChinese: Boolean, language: String, names: List<String>): String =
        (if (isChinese) "- 这是多人对话，请在发言人切换时用「**发言人名**：」的格式另起一段标出（可参考原文字记录里方括号标出的发言人，这些角色标签本身可能已经是中文，直接沿用即可）。"
         else "- 这是多人对话，请在发言人切换时用「**发言人名**：」的格式另起一段标出，方便阅读（可参考原文字记录里方括号标出的发言人；这些角色标签本身可能是中文，直接沿用即可，但标签后面引用的发言内容仍必须是 $language 原文，不要翻译）。") +
            if (names.size < 2) "" else "\n- 本期发言人只有：" + names.joinToString("、") + "。标签只用这几个名字，不要另起名单以外的称呼（比如「发言人A」「提问者」）；方括号里的发言人是自动推测的，一段里的提问和回答有时被算给了同一个人，请按内容判断是谁在说。"

    /** Names that the model wrote a little differently become those of the list. */
    fun normalize(text: String, names: List<String>): String = if (names.isEmpty()) text else LABEL_LINE.replace(text) { found ->
        val (space, written, colon) = found.destructured
        val label = written.trim()
        val bare = label.replace(BRACKETS, "$1").replace(ROLE, "")
        val name = if (label in names) null else listOf(bare, bare.replace(TAIL, "")).firstOrNull(names::contains)
        if (name == null) found.value else "$space**$name**$colon"
    }
}
