package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class QuoteTest {
    @Test fun aQuoteLosesTheSignsOfMarkdownButKeepsBoldAndLists() {
        val blocks = QuoteMarkup.blocks("> ## 小标题\n> - ==第一条==[^2]\n2. 第二条\n![图](a.png)\n**重点**在[这里](https://example.com)")
        assertEquals(listOf(QuoteMarkup.Block("小标题", isHeading = true), QuoteMarkup.Block("第一条", marker = "•"), QuoteMarkup.Block("第二条", marker = "2."),
                            QuoteMarkup.Block("**重点**在[这里](https://example.com)")), blocks)
        assertEquals(listOf(QuoteMarkup.Run("重点", isBold = true), QuoteMarkup.Run("在这里")), QuoteMarkup.runs(blocks.last().text))
        assertEquals(listOf(QuoteMarkup.Run("1986. 那一年")), QuoteMarkup.runs("1986. 那一年"))
    }

    @Test fun whatWasMarkedOnAPhoneStaysAsItWasShown() {
        assertFalse(QuoteMarkup.isMarked("2 * 3 = 6，== 和 # 都是原文"))
        assertEquals("2 * 3 = 6，== 和 # 都是原文", QuoteMarkup.plain("2 * 3 = 6，== 和 # 都是原文"))
        assertTrue(QuoteMarkup.isMarked("有**重点**的一句"))
    }

    @Test fun aLongQuoteIsFolded() {
        val short = QuoteMarkup.literal("字".repeat(280))
        assertEquals(short to false, QuoteMarkup.folded(short))
        val (shown, isCut) = QuoteMarkup.folded(QuoteMarkup.literal("字".repeat(500)))
        assertTrue(isCut)
        assertEquals("字".repeat(240) + "…", shown.single().text)
        assertEquals(6, QuoteMarkup.folded(QuoteMarkup.literal((1..9).joinToString("\n") { "$it" })).first.size)
    }

    @Test fun theListOfSourceAndDaysJoinsTheLineBelowTheTitle() {
        val blocks = ArticleBlock.parse("# 题\n\n- 来源：某刊\n- 发布时间：2026-03-05\n- 收录时间：2025年12月1日\n- 链接：https://example.com\n\n正文。", "题")
        val found = OriginLines.of(blocks, year = 2026)!!
        assertEquals("某刊", found.source)
        assertEquals("3月5日发布", found.published)
        assertEquals("2025年12月1日收录", found.collected)
        assertEquals(3, found.hidden.size)
        // A list that says neither day is an ordinary list, and a marked line stays.
        assertNull(OriginLines.of(ArticleBlock.parse("- 来源：某刊\n\n正文。", "题")))
        assertEquals(2, OriginLines.of(blocks, kept = setOf(found.hidden.min()), year = 2026)!!.hidden.size)
    }
}
