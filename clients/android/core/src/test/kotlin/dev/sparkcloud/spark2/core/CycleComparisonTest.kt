package dev.sparkcloud.spark2.core

import org.junit.Assert.*
import org.junit.Test

class CycleComparisonTest {
    @Test fun roundTripWithDecimalHours() {
        val data = requireNotNull(CycleComparison.from(listOf("6.0","4.0","3.9","5.7")))
        val why = CycleComparison.explanation(data, "三轮", "分段核对\n原文")
        assertEquals("原方案 · 计算6.0小时 · 其他4.0小时\n调整后 · 计算3.9小时 · 其他5.7小时", data.lines())
        val old = "原方案 · 计算 6.0 小时 · 其他 4.0 小时\n调整后 · 计算 3.9 小时 · 其他 5.7 小时"
        assertEquals(data.lines(), CycleComparison.read(old + "\n测量范围 · 三轮\n原文")?.chart?.lines())
        val record = requireNotNull(CycleComparison.read(why))
        assertEquals("三轮", record.scope)
        assertEquals("9.6", record.chart.after.total.toPlainString())
        assertEquals("计算时间减少2.1小时，其他用时增加1.7小时。", record.chart.changes())
        assertEquals("测量范围 · 三轮\n分段核对\n原文", record.detail)
        assertNull(CycleComparison.read(why.replace("计算", "估计")))
        assertNull(CycleComparison.read(data.lines()))
    }
    @Test fun incompleteOrUnboundedValuesNeverProduceBars() {
        for (bad in listOf("", "1e8", "1.2345", "-1", "NaN", "9999999"))
            assertNull(CycleComparison.from(listOf("0", bad, "1", "1")))
        assertNull(CycleComparison.from(listOf("1","1","0","0")))
        assertNull(CycleComparison.from(listOf("1","2","3")))
        assertEquals("计算时间不变，其他用时不变。", CycleComparison.from(listOf("1","0","1.0","0"))?.changes())
        assertNull(CycleComparison.read("计算减少 2.1 小时，其他用时增加 1.7 小时。"))
        assertEquals("复核", CycleComparison.explanation(null, "", "复核"))
    }
}
