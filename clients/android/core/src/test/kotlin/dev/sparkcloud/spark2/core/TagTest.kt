package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** The rules for tags. The cases are those of `TagTests.swift`. */
class TagTest {
    private fun tags(vararg names: String) = ArticleTags().with(names.toList())

    @Test fun aTagIsAsTheServiceTakesIt() {
        assertEquals("AI 芯片", ArticleTags.cleaned("  AI \n 芯片 "))
        assertEquals("é", ArticleTags.cleaned("e\u0301"))
        assertNull(ArticleTags.cleaned(" \u3000\t"))
        assertNull(ArticleTags.cleaned("\u200b"))
        assertTrue(ArticleTags.cleaned("👨‍👩‍👧".repeat(40))!!.let { it.codePointCount(0, it.length) } <= 64)
        assertEquals(50, ArticleTags.cleaned(List(80) { "$it" } + "1").size)
    }

    @Test fun everyChangeOfBothSidesCounts() {
        fun joined(mine: List<String>, theirs: List<String>, agreed: List<String>?, sent: List<String>? = null): List<String> {
            var tags = ArticleTags().with(agreed.orEmpty())
            if (agreed != null) tags = tags.arrived(agreed)
            tags = tags.with(mine)
            if (sent != null) tags = tags.trying(sent)
            return tags.joined(theirs).names.sorted()
        }
        assertEquals(listOf("a", "b"), joined(listOf("a"), listOf("b"), null))
        assertEquals(listOf("c"), joined(listOf("a", "c"), listOf("b"), listOf("a", "b")))
        assertEquals(emptyList<String>(), joined(listOf("a"), emptyList(), listOf("a")))
        // `b` was sent and arrived, and then the person took it away. Another device added `c` meanwhile.
        assertEquals(listOf("a", "c"), joined(listOf("a"), listOf("a", "b", "c"), listOf("a"), listOf("a", "b")))
        // Taken away, which arrived, and then put back.
        assertEquals(listOf("a"), joined(listOf("a"), emptyList(), listOf("a"), emptyList()))
        // The service was set back, so what is missing there says nothing.
        val tags = tags("a").arrived(listOf("a")).startedOver().joined(emptyList())
        assertEquals(listOf("a"), tags.names)
        assertEquals(listOf("a"), tags.missing)
    }

    @Test fun aModelNeverOverrulesThePerson() {
        var tags = tags("自己的", "共同").giving(listOf("共同", "甲", "乙"))
        assertEquals(listOf("自己的", "共同", "甲", "乙"), tags.names)
        // Another summary: 乙 goes, 甲 stays away, and those of the person stay.
        tags = tags.with(listOf("自己的", "共同", "乙")).giving(listOf("甲", "丙"))
        assertEquals(listOf("自己的", "共同", "丙"), tags.names)
        // Unless the person wants it again.
        assertEquals(listOf("甲"), tags.with(listOf("甲")).giving(listOf("丙")).names)
    }

    @Test fun theLineWithTheTagsIsNoPartOfTheSummary() {
        for (line in listOf("TAGS: 具身智能，AI芯片、#OpenAI, 这一个标签实在是太长了不能要", "**TAGS**：具身智能、AI芯片、`OpenAI`", "- tags：具身智能;AI芯片；OpenAI")) {
            val found = EpisodePrompt.parseArticle("TLDR: 一句话\n$line\n- 要点")
            assertEquals(EpisodePrompt.Summary("一句话", "- 要点", topics = listOf("具身智能", "AI芯片", "OpenAI")), found)
        }
        assertTrue(EpisodePrompt.parseArticle("TLDR: 一句话\n- 要点").topics.isEmpty())
        assertFalse("已经用过的标签" in EpisodePrompt.article("", "", "正文"))
        assertTrue("不合适再起新的）：甲、乙\n\n正文：" in EpisodePrompt.article("", "", "正文", listOf("甲", "乙")))
    }

    /** A file of the version before tags must open, or every note of the person would be out of reach. */
    @Test fun recordsOfTheVersionBeforeAreStillRead() {
        val old = json.decodeFromString<ReadingRecord>("""{"reflection":"读后感"}""")
        assertTrue(old.reflection == "读后感" && old.tags.isEmpty())
    }
}
