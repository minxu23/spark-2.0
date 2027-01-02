package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PictureRemovalTest {
    @Test fun onlyThePictureGoes() {
        val text = "# 题\n\n第一段==划线==[^note-1]。\n\n![广告](<attachments/a b.png>)\n\n第二段 ![](attachments/%E5%9B%BE.png) 后面。\n\n" +
            "[![](https://example.com/ad.gif)](https://example.com/buy)\n\n![[照片.png|300]]\n<img src=\"x.jpg?a=1&amp;b=2\">\n\n[^note-1]: 记一笔"
        assertEquals(text.replace("![广告](<attachments/a b.png>)\n\n", ""), PictureRemoval.removing("attachments/a%20b.png", text))
        assertEquals(text.replace("![](attachments/%E5%9B%BE.png)", ""), PictureRemoval.removing("attachments/图.png", text))
        assertEquals(text.replace("[![](https://example.com/ad.gif)](https://example.com/buy)\n\n", ""),
            PictureRemoval.removing("https://example.com/ad.gif", text))
        assertEquals(text.replace("![[照片.png|300]]\n", ""), PictureRemoval.removing("照片.png", text))
        assertEquals(text.replace("<img src=\"x.jpg?a=1&amp;b=2\">\n", ""), PictureRemoval.removing("x.jpg?a=1&b=2", text))
        assertNull(PictureRemoval.removing("没有.png", text))
    }

    @Test fun codeOnlySpeaksOfPictures() {
        val text = "```\n![](a.png)\n```\n\n写法是 `![](a.png)`。\n> ~~~~\n> ![](a.png)\n> ~~~~"
        assertTrue(PictureRemoval.references(text).isEmpty())
    }

    @Test fun aPictureInAQuoteOrListLeavesNoEmptySign() {
        assertEquals("> 引用\n> 继续", PictureRemoval.removing("a.png", "> 引用\n> ![](a.png)\n> 继续"))
        assertEquals("- 一\n- 二", PictureRemoval.removing("a.png", "- 一\n- ![](a.png)\n- 二"))
        assertEquals("正文\n", PictureRemoval.removing("a.png", "正文\n\n![](a.png)"))
        assertEquals("正文", PictureRemoval.removing("a.png", "![](a.png)\n\n正文"))
    }

    @Test fun windowsLineEndingsStayIntact() {
        assertEquals("前面\r\n\r\n后面", PictureRemoval.removing("a.png", "前面\r\n\r\n![](a.png)\r\n\r\n后面"))
        val text = "```\r\n![](a.png)\r\n```\r\n![](b.png)"
        assertEquals(listOf("b.png"), PictureRemoval.references(text).map { it.target })
    }

    @Test fun numbersFollowTextOrderEvenForMixedSyntax() {
        val text = "甲![[a.png]]乙[![图[一]](a(1).png \"题\")](https://example.org/x)丙![](a.png)"
        assertEquals(listOf("a.png", "a(1).png", "a.png"), PictureRemoval.references(text).map { it.target })
        assertEquals("甲乙丙![](a.png)", PictureRemoval.removing(setOf(0, 1), text))
        assertEquals("甲乙[![图[一]](a(1).png \"题\")](https://example.org/x)丙", PictureRemoval.removing("a.png", text))
    }
}
