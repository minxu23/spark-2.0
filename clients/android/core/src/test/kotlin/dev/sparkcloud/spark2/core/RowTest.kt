package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Texts that share one view, translations below their paragraphs, and the look of articles. */
class RowTest {
    @Test fun onlyTheInsertedSpaceBetweenDigitsAndHanIsOmitted() {
        assertEquals("由 甲2根据", SparkText.spaced("由", "甲2", "根据"))
        assertEquals("由2号 根据", SparkText.spaced("由", "2号", "根据"))
        assertEquals("已选2 / 3篇 · 10 MB", SparkText.spaced("已选", "2 / 3", "篇 · 10 MB"))
        assertEquals("注释 A", SparkText.spaced("注释", "A"))
    }

    private fun rows(text: String, start: Int? = null, isApart: Boolean = false): List<ReadingRow> {
        val blocks = ArticleBlock.parse(text)
        return ReadingRow.rows(blocks.indices.map { ReaderPage.Row(it) }, blocks, start, isApart)
    }

    private fun texts(row: ReadingRow) = row.pieces.orEmpty().map { it.text }

    @Test fun neighboursShareAViewUntilSomethingElseComes() {
        val rows = rows("一\n\n二\n\n- 三\n- 四\n\n> 五\n>\n> 六\n\n## 七\n\n八\n\n![图](a.png)\n\n九\n\n十")
        assertEquals(listOf(listOf("一", "二", "三", "四", "五", "六"), emptyList(), emptyList(), emptyList(), listOf("九", "十")), rows.map(::texts))
        val pieces = rows[0].pieces!!
        assertEquals(ReadingRow.Style.Quote, pieces[4].style)
        assertEquals(ReadingRow.Style.Item("•", 0), pieces[2].style)
        // The same names that a highlight uses.
        assertEquals(Passage.all(ArticleBlock.parse("一\n\n二\n\n- 三\n- 四\n\n> 五\n>\n> 六")).map { it.path }, pieces.map { it.path })
        assertTrue(rows("一\n\n二", isApart = true).all { it.pieces == null })
    }

    @Test fun aRowBeginsWhereTheReaderGoesAndHasItsLimits() {
        assertEquals(listOf(listOf("一", "二"), listOf("三", "四")), rows("一\n\n二\n\n三\n\n四", start = 2).map(::texts))
        assertEquals(listOf(0, 2, 0), rows("## 题\n\n> 一\n>\n> 二\n\n## 题").map { texts(it).size })
        assertEquals(listOf(0, 0), rows("## 题\n\n" + (0 until 100).joinToString("\n>\n") { "> 第${it}段" }).map { texts(it).size })
        assertEquals(listOf(40, 40, 20), rows((0 until 100).joinToString("\n\n") { "第${it}段" }).map { texts(it).size })
        val long = "长".repeat(5000)
        assertEquals(listOf(0, 2), rows(listOf(long, long, "短").joinToString("\n\n")).map { texts(it).size })
        assertEquals(listOf(0, 2), rows("> 引\n>\n> ## 题\n\n一\n\n二").map { texts(it).size })
    }

    private val both = "# A title of it\n\n> 它的标题\n\nThe first paragraph.\n\n> 第一段。\n\nThe second paragraph.\n\n> 第二段。\n\n- One\n- Two\n\n> - 一\n> - 二\n\nThe end."

    @Test fun translationsAreRecognizedAndEitherCanBeHidden() {
        val blocks = ArticleBlock.parse(both)
        val found = Bilingual.of(blocks)!!
        fun shown(language: Bilingual.Language) = blocks.indices.filter { found.shows(it, language) }
        assertEquals(blocks.indices.toList(), shown(Bilingual.Language.BOTH))
        assertEquals(listOf(1, 3, 5, 8, 9), shown(Bilingual.Language.CHINESE))
        assertEquals(listOf(0, 2, 4, 6, 7, 9), shown(Bilingual.Language.ORIGINAL))
        // The translation alone has the form of its original.
        assertEquals(ArticleBlock.Kind.Heading(1, "它的标题"), found.body(1)!!.single().kind)
        assertEquals(3, found.visible(2, Bilingual.Language.CHINESE))
        assertEquals(2, found.visible(3, Bilingual.Language.ORIGINAL))
        assertEquals(8, found.visible(6, Bilingual.Language.CHINESE))
        assertNull(found.body(0))
        val lines = blocks.indices.map { ReaderPage.Row(it) }
        val rows = ReadingRow.rows(lines, blocks, null, shows = { found.shows(it, Bilingual.Language.CHINESE) }) { found.body(it) }
        assertEquals(listOf(emptyList(), listOf("第一段。", "第二段。", "一", "二", "The end.")), rows.map(::texts))
        assertEquals(listOf(3, 0), rows[1].pieces!![0].path)
    }

    @Test fun quotesOfAnArticleAreNoTranslations() {
        assertNull(Bilingual.of(ArticleBlock.parse("第一段。\n\n> 引用一句。\n\n第二段。\n\n第三段。")))
        assertNull(Bilingual.of(ArticleBlock.parse("One.\n\n> 一。\n\nTwo.\n\nThree.\n\nFour.")))
        assertNull(Bilingual.of(ArticleBlock.parse("これは日本語です。\n\n> A quote.\n\n終わりです。")))
        // Only names that the original has too stand beside the Chinese words.
        assertNotNull(Bilingual.of(ArticleBlock.parse("OpenAI and Anthropic talk to DeepMind.\n\n> OpenAI、Anthropic 和 DeepMind 谈。")))
        assertNull(Bilingual.of(ArticleBlock.parse("They talk.\n\n> Somebody Else wrote this down here 说")))
        // What a model wrote above does not count.
        assertNotNull(Bilingual.of(ArticleBlock.parse("## 小结\n\n一。\n\n二。\n\n三。\n\n## 原文\n\nOnly one.\n\n> 只有一段。")))
    }

    @Test fun reportChaptersOnlyUseUniqueMatchingHeadings() {
        val blocks = ArticleBlock.parse("""
            | 章 | 主题 | 核心张力 |
            | --- | --- | --- |
            | 第 1 章 | 一 | 甲 |
            | 第 2 章 | 二 | 乙 |
            | 第 3 章 | 三 | 丙 |

            ## 第 1 章 第一节

            ## 第 2 章 重号

            ## 第 2 章 重号

            ### 第 3 章 层级不符

            ## 第 30 章 编号不符
        """.trimIndent())
        val section = ReadingSection.BODY
        val state = ReaderPage.State(blocks = mapOf(section to blocks), rows = mapOf(section to blocks.indices.map { ReaderPage.Row(it) }))
        val at = blocks.indexOfFirst { it.kind is ArticleBlock.Kind.Table }
        val table = blocks[at].kind as ArticleBlock.Kind.Table
        assertEquals(listOf(1, null, null), state.reportChapters(listOf(at), table))
        val compact = table.copy(rows = listOf(listOf("第1章", "一", "甲")))
        assertEquals(listOf(1), state.reportChapters(listOf(at), compact))
        val repeated = table.copy(rows = listOf(table.rows.first(), table.rows.first()))
        assertEquals(listOf<Int?>(null, null), state.reportChapters(listOf(at), repeated))
        assertTrue(state.reportChapters(listOf(at), table.copy(rows = listOf(emptyList()))).isEmpty())
        assertTrue(state.reportChapters(listOf(at), table.copy(rows = List(41) { table.rows.first() })).isEmpty())
        assertTrue(state.reportChapters(listOf(0, at), table).isEmpty())
    }

    @Test fun legacySpacingAndCustomSpacingBothRestore() {
        assertEquals(1.55, ReadingStyle.of("""{"gaps":"LARGE"}""").paragraphGap, 0.0)
        assertEquals(0.25, ReadingStyle.of("""{"customGap":-100}""").paragraphGap, 0.0)
        assertEquals(1.55, ReadingStyle.of("""{"customGap":"NaN","gaps":"LARGE"}""").paragraphGap, 0.0)
        val custom = ReadingStyle(customGap = 0.75)
        assertEquals(custom, ReadingStyle.of(custom.kept()))
        assertEquals(2.0, ReadingStyle.of("""{"customGap":9}""").paragraphGap, 0.0)
        assertEquals(0.55, ReadingStyle.of("""{"customGap":null,"gaps":"SMALL"}""").paragraphGap, 0.0)
    }

    @Test fun aStyleSurvivesWhatIsMissingOrWrong() {
        val style = ReadingStyle(size = 24.0, sheet = ReadingStyle.Sheet.WARM, justified = true, body = "serif")
        assertEquals(style, ReadingStyle.of(style.kept()))
        assertEquals(ReadingStyle(), ReadingStyle.of(null))
        assertEquals(ReadingStyle(), ReadingStyle.of("nonsense"))
        assertEquals(ReadingStyle(size = 24.0, justified = true), ReadingStyle.of("""{"size": 99, "line": "x", "sheet": "PINK", "justified": true, "gaps": 3, "body": null}"""))
        assertFalse(Palette.CLOUD.isGreen)
    }
}
