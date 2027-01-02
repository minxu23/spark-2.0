package dev.sparkcloud.spark2.core

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class DigestTest {
    private val episode = listOf(
        "发表于：2026-12-25 · 时长：12:00", "> 节目的介绍", "原网页：https://a.example/1", "## 小结", "**一句话说完**", "嘉宾：小林", "### 要点", "- 第一点", "- 第二点", "最后一段。",
        "*由 某模型 根据字幕写成，可能有误。*", "## 整理稿", "### 开头", "正文一。", "正文二。", "## 节目简介", "简介。").joinToString("\n\n")

    private fun blocks(body: String, summary: String = "") = mapOf(ReadingSection.SUMMARY to ArticleBlock.parse(summary), ReadingSection.BODY to ArticleBlock.parse(body))
    private fun digest(body: String, summary: String = "") = Digest.of(blocks(body, summary))

    private fun said(body: String, digest: Digest?) = Digest.said(ArticleBlock.parse(body), digest, ArticleFacts.of(body), ReaderPage.original(body))

    @Test fun onlyWhatThePageShowsElsewhereIsLeftOut() {
        fun left(first: String) = said("$first\n\n正文。\n\n再一段。", null)
        assertEquals(setOf(0), left("发表于：2026-12-25 · 时长：12:00 · 作者：小林"))
        assertEquals(setOf(0), left("原网页：https://a.example/1"))
        for (line in listOf("作者：[小林](https://a.example)", "发表于：昨天", "时长：约两小时", "作者：小林\n一行别的话", "发表于：2026-12-25 上午修订过")) assertEquals(line, emptySet<Int>(), left(line))
        // What is told about the author at the end of a long article is known from nowhere else.
        assertEquals(emptySet<Int>(), said((1..30).joinToString("\n\n") { "第${it}段。" } + "\n\n作者：小林，某大学教授。", null))
    }

    @Test fun aSummaryWithoutPlainWordsIsStillThere() {
        val found = digest("正文。", "| 甲 | 乙 |\n|---|---|\n| 1 | 2 |")!!
        assertEquals(null to "", found.sentence to found.rest)
        assertEquals(6, found.left)
        assertEquals(2, digest(episode)!!.left)
    }

    @Test fun numberedModelCreditsStayOutsideTheSummary() {
        for (credit in listOf("由 2号 根据", "由2号 根据")) {
            val body = episode.replace("由 某模型 根据", credit)
            assertEquals(4..9, digest(body)!!.blocks)
        }
    }

    @Test fun theSummaryStandsInFrontAndTheTextBelowIt() {
        val found = digest(episode)!!
        assertEquals("一句话说完", found.sentence)
        assertEquals("第一点\n第二点\n最后一段。", found.rest)
        assertEquals(4..9, found.blocks)
        // The facts, the two names of the parts and the signature. The introduction of the source stays.
        assertEquals(setOf(0, 2, 3, 10, 11), said(episode, found))
    }

    @Test fun aChapterOfTheAuthorIsNoSummary() {
        assertNull(digest("开头。\n\n## 小结\n\n作者自己的小结。"))
        assertNull(digest("## 原文\n\n一。\n\n## 小结\n\n二。\n\n## 原文\n\n三。"))
        // Nothing would be left below it.
        assertNull(digest("## 小结\n\n一。\n\n## 原文"))
        assertNull(digest("", "只有小结。"))
        assertNull(digest("只有正文。"))
        assertEquals(emptySet<Int>(), said("原网页：https://a.example/1", null))
    }

    @Test fun aSummaryOfItsOwnIsTheSame() {
        val found = digest("正文。", "## 小结\n\n**很短**\n\n第一段。")!!
        assertEquals(ReadingSection.SUMMARY, found.section)
        assertEquals("很短" to "第一段。", found.sentence to found.rest)
        assertNull(digest("正文。", "第一段。\n\n第二段。")!!.sentence)
    }

    @Test fun theSameWordsFindTheSameArticlesAsOnTheService() {
        fun text(id: String, title: String, opening: String = "") = Related.Text(id, title, opening)
        val focus = text("a", "数据中心的液冷方案", "机柜功率越来越高，Meta 和 Google 都在换液冷。")
        val others = listOf(text("b", "Liquid cooling at Meta", "The racks get hotter."), text("c", "液冷方案怎么选", "冷板与浸没。"), text("d", "早晨的咖啡", "今天天气很好。"), text("e", "数据中心用电", "电力是瓶颈。"))
        val found = Related.find(focus, others) { words ->
            val tokenizer = com.ibm.icu.text.BreakIterator.getWordInstance(java.util.Locale.SIMPLIFIED_CHINESE)
            tokenizer.setText(words)
            generateSequence(tokenizer.first()) { tokenizer.next().takeIf { it >= 0 } }.toSet()
        }
        assertEquals(listOf("c", "e", "b"), found.map { it.first })
        assertEquals(listOf("液冷方案"), found[0].second)
        assertEquals(listOf("数据中心"), found[1].second)
        assertEquals(listOf("meta"), found[2].second)
        assertTrue(Related.find(text("a", "今天的文章"), others).isEmpty())
        assertTrue(Related.find(text("a", "港口潮汐计怎样校准"), listOf(text("b", "怎样过早晨"), text("c", "晚饭吃什么"))).isEmpty())
    }
    @Test fun relatedReasonsKeepNamesAndDropServiceNoise() {
        val focus = Related.Text("a", "Acme Labs 研发", "example.com")
        val other = Related.Text("b", "Acme Labs 新方案", "www.example.com")
        assertTrue("Acme Labs" in Related.find(focus, listOf(other)).single().second)
        val row = Related.Row(ResourceKind.DOC, "a", "标题", 1, 1,
            words = listOf("  公司网站.cn ", "12亿美元", "行业之", " www ", " Acme Labs "))
        assertEquals(listOf("Acme Labs"), row.kin.words)
    }

}
