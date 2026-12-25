package dev.sparkcloud.spark2.core

/** Questions about one article. The rules are those of `FollowUp.swift`. */
internal object FollowUp {
    const val HEADING = "追问"
    private const val MOST_TURNS = 6
    private const val ANSWER_LIMIT = 800

    fun prompt(title: String, text: String, question: String, history: List<DiscussPrompt.Turn>, isPaper: Boolean): String {
        val past = history.takeLast(MOST_TURNS).joinToString("\n\n") { "问：${it.question}\n答：${DiscussPrompt.cut(it.answer, ANSWER_LIMIT)}" }
        return Prompts.fill(Prompts.followUp, "kind" to if (isPaper) "论文" else "文章", "past" to if (past.isEmpty()) "" else "\n===== 之前的问答 =====\n$past\n",
                            "title" to title, "text" to text, "question" to question)
    }

    // Keeping the answers in the article

    /** Only a heading with a question right below it counts, because an article may have such a heading itself. */
    private val START = Regex("^## $HEADING[ \\t]*\\n+### ", RegexOption.MULTILINE)
    private val HEADINGS = Regex("^ {0,3}#{1,3}(?=\\s|$)")

    private fun start(text: String): Int? = if ("## $HEADING" in text) START.findAll(text).lastOrNull()?.range?.first else null

    fun before(text: String): String = start(text)?.let { text.substring(0, it).trim() } ?: text

    /** An answer must neither end the section nor open a block of code that runs over the rest of the article. */
    private fun answer(text: String): String {
        var isCode = false
        return EpisodePrompt.contained(text.trim().split("\n").joinToString("\n") { line ->
            if (line.trimStart(' ').startsWith("```")) isCode = !isCode
            if (isCode) line else line.replace(HEADINGS, "####").let { if (it.startsWith("[^")) "\\" + it else it }
        })
    }

    /** Answers that stand there already are not added again, such as after the app ended while it kept them. */
    fun appending(whole: String, turns: List<DiscussPrompt.Turn>): String {
        val text = whole.trim('\n', '\r')
        val known = start(text)?.let { text.substring(it) + "\n\n### " }
        val blocks = turns.map { "### ${DiscussPrompt.flat(it.question)}\n\n${answer(it.answer)}" }.filter { known == null || "\n\n$it\n\n### " !in known }
        return if (blocks.isEmpty()) text + "\n" else text + (if (known == null) "\n\n## $HEADING\n\n" else "\n\n") + blocks.joinToString("\n\n") + "\n"
    }
}
