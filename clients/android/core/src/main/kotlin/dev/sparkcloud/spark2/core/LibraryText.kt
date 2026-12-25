package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

internal fun day(seconds: Long): LocalDate = Instant.ofEpochSecond(seconds).atZone(ZoneId.systemDefault()).toLocalDate()

/**
 * An article of the library as reports and questions read it. The rules are those of `LibraryText.swift`.
 * Reading happens away from the library, which goes on answering meanwhile.
 */
internal class LibraryText(entry: LocalLibrary.Entry, private val folder: File) {
    val id = entry.id
    val title = entry.title
    val source = entry.source
    val category = entry.category
    val link = entry.link
    private val rev = entry.rev
    val kind = category.ifEmpty { "文章" }
    val isSummarized = entry.writer != null
    /** One sentence of the model that wrote the summary. */
    val tldr = if (isSummarized) entry.summary else ""
    /** What came from another device was collected before it arrived here. */
    private val taken = minOf(entry.created, entry.updated)
    /** yyyy-MM-dd. */
    val collected = day(taken).toString()
    /** When it was published, or else collected. */
    val day = day(entry.published ?: taken).toString()

    /** Null when it was deleted meanwhile. A report must not be made of nothing, so everything else that goes wrong ends the work. */
    private fun body(): String? {
        try {
            repeat(3) {
                File(folder, "body-$rev.md").contents()?.let { return String(it).replace("\r\n", "\n") }
                // It was changed since the list was made.
                val name = folder.list()?.filter { it.startsWith("body-") }?.maxByOrNull { it.length } ?: return null
                File(folder, name).contents()?.let { return String(it).replace("\r\n", "\n") }
            }
        } catch (_: IOException) { throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED) }
        return null
    }

    /** Everything that can be found in it, with its summary and its edited text. Questions that were answered before are no source. */
    fun whole(most: Int = MOST): String? {
        var text = FollowUp.before(body() ?: return null)
        // Nothing was made of these words yet.
        if (!isSummarized) LocalLibrary.said(folder)?.let { words -> text += "\n\n" + words.parts.joinToString("\n\n") { it.text } }
        return text.replace(PICTURE, "").firstPoints(most)
    }

    /** The search counts on the title. */
    fun titled() = whole()?.let { title + "\n\n" + it }

    /** The summary and the text apart from each other. */
    fun parts(): Pair<String, String>? {
        val parts = LocalLibrary.parts(body() ?: return null, folder)
        // Its first sentence stands in [tldr], and nobody learns anything from who wrote it.
        val summary = parts.made.substringBefore("\n## 整理稿\n").lines().filter { it !in listOf("## 小结", "## 导读", "**$tldr**") && !it.startsWith("*由 ") }
        return summary.joinToString("\n").trim() to ArticleTranslation.original(FollowUp.before(parts.rest)).replace(PICTURE, "").trim()
    }

    /** [withText] for a report that compares the texts themselves. */
    fun item(state: LocalLibrary.State?, withText: Boolean = false): ReviewPrompt.Item? {
        val (summary, text) = parts() ?: return null
        return ReviewPrompt.Item(id, title, source.ifEmpty { category }, day, collected, tldr, (if (summary.isEmpty() && !withText) text else summary).firstPoints(6000),
                                 if (withText) text.firstPoints(8000) else "", state?.lines.orEmpty(), state?.read == true || !isSummarized, state?.tags.orEmpty())
    }

    internal companion object {
        const val MOST = 200_000
        /** Hostile text may begin thousands of pictures and end none, so nothing here looks past the next beginning. */
        val PICTURE = Regex("!\\[(?:[^\\[\\]\\n]++|\\[[^\\[\\]\\n]*+\\])*+\\]\\((?:<[^<>\\n]*+>)?+(?:[^()\\n]++|\\([^()\\n]*+\\))*+\\)")
    }
}

/** What the person kept of an article, in the words of Spark 1.0. Of many highlights only the first ones. */
internal val LocalLibrary.State.lines: String
    get() {
        val lines = mutableListOf<String>()
        if (reflection.isNotEmpty()) lines += "我的读后感：$reflection"
        if (marks.isNotEmpty()) lines += "我的划线和批注："
        for (mark in marks.take(12)) {
            val quote = ArticleText.plain(mark.quote).replace("\n", " ")
            val short = quote.firstPoints(220)
            if (quote.isNotEmpty()) lines += "- $short" + if (short.length < quote.length) "…" else ""
            if (mark.note.isNotEmpty()) lines += "  批注：${mark.note}"
        }
        return lines.joinToString("\n")
    }
