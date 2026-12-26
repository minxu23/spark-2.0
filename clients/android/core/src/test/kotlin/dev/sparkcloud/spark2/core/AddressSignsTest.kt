package dev.sparkcloud.spark2.core

import org.junit.Assert.assertEquals
import org.junit.Test

/** The `==` of a WeChat address is no highlight. */
class AddressSignsTest {
    @Test
    fun `the signs of an address are no highlight`() {
        val body = "[一](https://mp.weixin.qq.com/s?__biz=MzA==&mid=1)不过[二](https://mp.weixin.qq.com/s?__biz=MzA==&mid=2)"
        assertEquals("一不过二", ArticleText.plain(body))
    }
}
