package dev.sparkcloud.spark2.core

import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class AdPicturesTest {
    private val page = "https://news.example.com/a"
    private val image = "https://images.example.com/a.png"
    private val offer = "https://event.example.org/?utm_campaign=x"
    private val bytes = byteArrayOf(1)
    private val banner = PictureFitter.Answer.Picture(bytes, "png", 300 to 250)

    @Test fun aBannerNeedsAPaidOfferOnAnotherSite() {
        val offered = "正文。\n\n![]($image)\n\n活动名称\n\n[报名]($offer)\n"
        fun ads(text: String, picture: PictureFitter.Answer.Picture = banner) =
            AdPictures.places(text, page, mapOf(image to picture)) { error("No code expected") }
        assertEquals(setOf(image), ads(offered))
        assertEquals(setOf(image), ads("[![]($image)](https://example.org/?a=1&utm_medium=x)"))
        assertTrue(ads("正文。\n\n![]($image)\n\n图说。").isEmpty())
        assertTrue(ads(offered, PictureFitter.Answer.Picture(bytes, "png", 301 to 250)).isEmpty())
        assertTrue(ads(offered.replace("event.example.org", "www.example.com")).isEmpty())
        assertTrue(ads(offered.replace("utm_campaign", "utm_source")).isEmpty())
        assertEquals(setOf(image), ads(offered.replace("活动名称", "一\n二\n三")))
        assertTrue(ads(offered.replace("活动名称", "一\n二\n三\n四")).isEmpty())
        assertTrue(AdPictures.places(offered, null, mapOf(image to banner)) { emptyList() }.isEmpty())
    }

    @Test fun networkNamesMustMatchTheHostOrASubdomainEvenWithoutBytes() {
        val ad = "https://tpc.googlesyndication.com/x.png"
        val text = "![]($ad)\n\n[![](b.png)](https://ad.doubleclick.net/c)\n\n![]($image)\n![](https://doubleclick.net.example.com/a)"
        assertEquals(setOf(ad, "b.png"), AdPictures.places(text, page, emptyMap()) { emptyList() })
    }

    @Test fun onlyAFollowCodeAtTheEndOfAnAccountArticleGoes() {
        val account = "https://${WeChatPage.hosts.single()}/s/sample"
        val body = "一段正文。\n\n".repeat(20)
        val text = body + "![]($image)"
        val data = mapOf(image to banner)
        val follow = listOf("http://weixin.qq.com/r/sample")
        assertEquals(setOf(image), AdPictures.places(text, account, data) { follow })
        assertEquals(setOf(image), AdPictures.places(text, account, data) { listOf("https://u.wechat.com/sample") })
        assertTrue(AdPictures.places(text, account, data) { listOf("https://example.org/paper") }.isEmpty())
        val large = PictureFitter.Answer.Picture(bytes, "png", 5000 to 5000)
        assertTrue(AdPictures.places(text, account, mapOf(image to large)) { error("Too large") }.isEmpty())
        assertTrue(AdPictures.places("![]($image)\n\n$body", account, data) { error("Too early") }.isEmpty())
        assertTrue(AdPictures.places(text, page, data) { error("Another site") }.isEmpty())
    }

    @Test fun newTextSkipsAdsButAnExistingArticleKeepsThem() = runTest {
        val collector = PagePictures({ _, _ -> bytes }, { banner })
        val text = "正文。\n\n![](https://tpc.googlesyndication.com/x.png)\n\n[![]($image)]($offer)\n\n![图](https://example.com/chart.png)"
        val fresh = collector.take(text, emptyList(), isNew = true, article = page)
        assertEquals(1, fresh.files.size)
        assertTrue("![图](<图片-1.png>)" in fresh.text)
        assertFalse("![](" in fresh.text)
        assertNull(fresh.note)
        val existing = collector.take(text, emptyList(), isNew = false, article = page)
        assertEquals(3, existing.files.size)
        assertNull(existing.note)
    }
}
