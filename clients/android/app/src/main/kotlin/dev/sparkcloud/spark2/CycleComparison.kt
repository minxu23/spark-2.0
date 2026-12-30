package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import java.math.BigDecimal

/** Exact hours for two runs sharing a measurement scope. No inference from prose. */
internal class CycleComparison private constructor(val before: Run, val after: Run) {
    data class Run(val compute: BigDecimal, val other: BigDecimal) {
        val total = compute + other
        fun line(label: String) = "$label · 计算 ${compute.toPlainString()} 小时 · 其他 ${other.toPlainString()} 小时"
    }

    // Human-readable on clients that only understand the existing revision reason.
    fun lines() = before.line("原方案") + "\n" + after.line("调整后")
    companion object {
        val fields = listOf("原方案计算", "原方案其他", "调整后计算", "调整后其他")
        private val number = Regex("""[0-9]{1,6}(?:\.[0-9]{1,3})?""")
        fun from(inputs: List<String>): CycleComparison? {
            if (inputs.size != fields.size) return null
            val values = inputs.map { number.matchEntire(it.trim())?.value?.toBigDecimal() ?: return null }
            val first = Run(values[0], values[1])
            val second = Run(values[2], values[3])
            return if (first.total.signum() == 0 || second.total.signum() == 0) null else CycleComparison(first, second)
        }
        fun read(reason: String): CycleComparison? {
            val lines = reason.split('\n', limit = 3)
            if (lines.size != 3 || !lines[2].startsWith("测量范围 · ") || lines[2].lineSequence().first().removePrefix("测量范围 · ").isBlank()) return null
            val parsed = from(lines.take(2).flatMap { row -> row.split(" · ").drop(1).map { it.substringAfter(" ").substringBefore(" ") } })
            return parsed?.takeIf { it.lines() == lines[0] + "\n" + lines[1] }
        }
    }
}

@Composable
internal fun CycleChart(data: CycleComparison) {
    val max = maxOf(data.before.total, data.after.total).toFloat()
    val blue = if (Spark.colors.isDark) Color(0xFF8FB6F2) else Color(0xFF2867B8)
    val gold = if (Spark.colors.isDark) Color(0xFFDBAF68) else Color(0xFFE7C489)
    Column(Modifier.fillMaxWidth().testTag("cycle-chart").padding(vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Text("每轮平均用时", style = Spark.row)
        for ((label, run) in listOf("原方案" to data.before, "调整后" to data.after)) {
            Text("$label · 合计 ${run.total.toPlainString()} 小时", style = Spark.note)
            Row(Modifier.fillMaxWidth(run.total.toFloat() / max).height(22.dp).clip(RoundedCornerShape(5.dp))) {
                if (run.compute.signum() != 0) Spacer(Modifier.weight(run.compute.toFloat()).fillMaxHeight().background(blue))
                if (run.other.signum() != 0) Spacer(Modifier.weight(run.other.toFloat()).fillMaxHeight().background(gold))
            }
            Meta("计算 ${run.compute.toPlainString()} 小时 · 其他 ${run.other.toPlainString()} 小时")
        }
    }
}
