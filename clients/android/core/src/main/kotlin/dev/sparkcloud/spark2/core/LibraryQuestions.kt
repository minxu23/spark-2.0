package dev.sparkcloud.spark2.core

import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.ensureActive

/** Finds what a question to the whole library needs. The rules are those of `LibraryQuestions.swift`. */
internal object LibraryQuestions {
    class Found(text: LibraryText, passages: List<String>) {
        val source = DiscussPrompt.Source(0, text.title, text.id, text.kind, text.day, text.source.ifEmpty { text.kind })
        val material = DiscussPrompt.Material(text.kind, source.label, text.tldr, passages)
        /** An article that was collected twice counts once. */
        val key = DiscussPrompt.linkKey(text.link.orEmpty())
    }

    private fun List<Found>.once(): List<Found> = HashSet<String>().let { known -> filter { it.key.isEmpty() || known.add(it.key) } }

    /** Paragraphs that belong together, of some three hundred letters. */
    private fun chunks(body: String): List<String> {
        val result = mutableListOf<String>()
        val now = StringBuilder()
        for (part in SpeechScript.paragraphs(body)) {
            if (now.isNotEmpty()) now.append("\n\n")
            now.append(part)
            if (now.length >= 300) { result += now.toString(); now.clear() }
        }
        if (now.isNotEmpty()) result += now.toString()
        return result
    }

    private class Hit(val different: Int, val all: Int, val text: String)
    private class Ranked(val different: Int, val inTitle: Int, val all: Int, val day: String, val found: Found)

    /** Each passage counts by how many of the words it has, and then by how often. */
    suspend fun search(texts: List<LibraryText>, states: Map<String, LocalLibrary.State>, reply: DiscussPrompt.Reply): List<Found> {
        val words = reply.words.map { it.lowercase() }
        if (words.isEmpty()) return emptyList()
        val ranked = mutableListOf<Ranked>()
        for (text in texts) {
            if (!reply.holds(text.day)) continue
            coroutineContext.ensureActive()
            val whole = text.whole() ?: continue
            // What the person wrote about it can be asked for too.
            val body = states[text.id]?.lines.orEmpty().let { if (it.isEmpty()) whole else it + "\n\n" + whole }
            val title = text.title.lowercase()
            val inTitle = words.count { it in title }
            val low = body.lowercase()
            if (inTitle == 0 && words.none { it in low }) continue
            val best = chunks(body).mapNotNull { chunk ->
                val counts = chunk.lowercase().let { lower -> words.map { TopicSearch.count(it, lower) } }
                Hit(counts.count { it > 0 }, counts.sum(), chunk).takeIf { it.different > 0 }
            }.sortedWith(compareByDescending<Hit> { it.different }.thenByDescending { it.all }).take(DiscussPrompt.MOST_PASSAGES)
            ranked += Ranked(best.firstOrNull()?.different ?: 0, inTitle, best.sumOf { it.all }, text.day, Found(text, best.map { DiscussPrompt.cut(it.text, DiscussPrompt.PASSAGE_LIMIT) }))
        }
        // Copies take no place away.
        return ranked.sortedWith(compareByDescending<Ranked> { it.different }.thenByDescending { it.inTitle }.thenByDescending { it.all }.thenByDescending { it.day })
            .map { it.found }.once().take(DiscussPrompt.MOST_TEXTS)
    }

    /** Every article with one of the words in its title, its source, its tags or its sentence, the latest first, and how many there are. */
    fun list(texts: List<LibraryText>, states: Map<String, LocalLibrary.State>, reply: DiscussPrompt.Reply): Pair<List<Found>, Int> {
        val words = reply.words.map { it.lowercase() }
        val all = texts.filter { text -> reply.holds(text.day) && (listOf(text.title, text.source, text.tldr) + states[text.id]?.tags.orEmpty()).joinToString("\n").lowercase().let { hay -> words.any { it in hay } } }
            .sortedWith(compareByDescending<LibraryText> { it.day }.thenBy { it.id }).map { Found(it, emptyList()) }.once()
        return all.take(DiscussPrompt.MOST_TITLES) to all.size
    }

    /** The latest articles of the topic after those that were found. */
    fun filled(found: List<Found>, texts: List<LibraryText>, reply: DiscussPrompt.Reply): List<Found> {
        val known = found.map { it.source.id }.toSet()
        return (found + texts.take(ReviewPrompt.MOST_WITH_TAG).filter { it.id !in known && it.tldr.isNotEmpty() && reply.holds(it.day) }.map { Found(it, emptyList()) }).once().take(DiscussPrompt.FILLED)
    }

    fun cited(answer: String, found: List<Found>) = DiscussPrompt.cited(answer, found.size).map { found[it - 1].source.copy(number = it) }
}
