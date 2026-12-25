package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/** The same cases as in `SourceMapTests.swift`, because every device has to find the same words. */
class SourceMapTest {
    private fun map(paragraph: String): Pair<SourceMap, List<String>> {
        val texts = Passage.all(ArticleBlock.parse(paragraph)).map { it.source }
        return SourceMap.of(paragraph, texts)!! to texts.map(ArticleText::plain)
    }

    /** The Markdown behind the first place where the words stand in one text. */
    private fun quote(words: String, paragraph: String, leaf: Int = 0): String? {
        val (map, texts) = map(paragraph)
        val start = PassageSeal.of(words).places(texts[leaf].points()).first()
        val end = start + words.points().size
        val found = map.source(leaf, start, end) ?: return null
        // Every other device finds the same words again.
        val back = map.shown(found.start, found.end).single()
        assertEquals(paragraph, listOf(leaf, start, end), listOf(back.leaf, back.start, back.end))
        return map.quote(found.start, found.end)
    }

    @Test fun wordsAreFoundInTheMarkdown() {
        assertEquals("两项**安排**", quote("两项安排", "先列出两项**安排**。"))
        assertEquals("安排", quote("安排", "先列出两项**安排**。"))
        assertEquals("bc", quote("bc", "[a](https://bc.example/bc)bc"))
        // What looks like an address inside code is shown as it is.
        assertEquals("example.org", quote("example.org", "写作 `[甲](example.org/abc)` 即可"))
        assertEquals("[甲](https://a.example)乙", quote("甲乙", "[甲](https://a.example)乙"))
        assertEquals("1 个苹果", quote("1 个苹果", "1. 1 个苹果"))
        assertEquals("二", quote("二", "- 一\n- 二", 1))
        assertEquals("同", quote("同", "- 同\n- 同", 1))
        assertEquals("标题", quote("标题", "## 标题"))
        assertEquals("乙", quote("乙", "> 甲\n> 乙"))
        assertEquals("丙", quote("丙", "| 甲 | 乙 |\n|---|---|\n| 乙 | 丙 |", 1))
        assertNotNull(quote("x^2", "设 \$x^2\$ 为正"))
        assertEquals("三口", quote("三口", "👨‍👩‍👧 一家三口出门。"))
        assertEquals("A&amp;B", quote("A&B", "看 A&amp;B 吧"))
    }

    @Test fun theSameWordsAreToldApart() {
        val (map, texts) = map("甲说可以。**乙说**不行。")
        assertEquals(listOf("甲说可以。乙说不行。"), texts)
        assertEquals(8 to 9, map.source(0, 6, 7)!!.let { it.start to it.end })
    }

    @Test fun aRangeMayReachOverSeveralItems() {
        val found = map("- 一二\n- 三四").first.shown(3, 8)
        assertEquals(listOf(listOf(0, 1, 2), listOf(1, 0, 1)), found.map { listOf(it.leaf, it.start, it.end) })
    }

    @Test fun aParagraphThatReadsDifferentlyIsLeftAlone() {
        assertNull(SourceMap.of("甲\n```", listOf("别的")))
        // The article leaves out a first heading that repeats its title.
        val map = SourceMap.of("# 标题\n正文", listOf("正文"))!!
        assertEquals("正文", map.source(0, 0, 2)!!.let { map.quote(it.start, it.end) })
    }
}
