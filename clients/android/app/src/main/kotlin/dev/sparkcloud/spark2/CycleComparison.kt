package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.CycleComparison

private data class Segment(val amount: java.math.BigDecimal, val fill: Color, val ink: Color)

@Composable
internal fun CycleChart(data: CycleComparison, barHeight: androidx.compose.ui.unit.Dp = 24.dp) {
    val max = maxOf(data.before.total, data.after.total).toFloat()
    val blue = if (Spark.colors.isDark) Color(0xFF8FB6F2) else Color(0xFF2867B8)
    val gold = if (Spark.colors.isDark) Color(0xFFDBAF68) else Color(0xFFE7C489)
    val rows = listOf("原方案" to data.before, "调整后" to data.after)
    val darkInk = Color(0xFF182235)
    val computeInk = if (Spark.colors.isDark) darkInk else Color.White
    val segments = rows.map { (_, run) ->
        listOf(Segment(run.compute, blue, computeInk), Segment(run.other, gold, darkInk))
    }
    val measure = rememberTextMeasurer()
    val density = LocalDensity.current
    val scale = density.fontScale
    val style = Spark.meta
    fun width(value: String) = with(density) { measure.measure(value, style).size.width.toDp() + 4.dp }
    val caption = rows.maxOf { width(it.first) }
    val totals = rows.map { "合计 ${it.second.total.toPlainString()} 小时" }
    val end = totals.maxOf { width(it) }
    BoxWithConstraints(Modifier.fillMaxWidth().testTag("cycle-chart").padding(vertical = 8.dp)) {
        val track = maxWidth - caption - end - 16.dp
        // Reserve identical label columns for both bars. Never widen a short segment to fit its number.
        val inline = scale <= 1.15f && track >= 128.dp && segments.all { parts ->
            parts.all { (amount) ->
                amount.signum() > 0 && track * (amount.toFloat() / max) >= width(amount.toPlainString()) + 6.dp
            }
        }
        Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(7.dp)) {
            val title = "每轮平均用时"
            val legend: @Composable () -> Unit = {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Spacer(Modifier.size(10.dp).background(blue))
                    Meta("计算")
                    Spacer(Modifier.size(10.dp).background(gold))
                    Meta("其他（排队、重试与验收）")
                }
            }
            val titleWidth = with(density) { measure.measure(title, Spark.row).size.width.toDp() }
            if (this@BoxWithConstraints.maxWidth >= titleWidth + width("计算") + width("其他（排队、重试与验收）") + 48.dp) {
                Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                    Text(title, style = Spark.row)
                    legend()
                }
            } else {
                Text(title, style = Spark.row)
                legend()
            }
            rows.forEachIndexed { index, (label, run) ->
                val total = totals[index]
                val bars: @Composable () -> Unit = {
                    Row(Modifier.fillMaxWidth(run.total.toFloat() / max).height(barHeight).clip(RoundedCornerShape(5.dp))
                        .clearAndSetSemantics { if (inline) contentDescription = run.line(label) }) {
                        segments[index].forEach { (amount, color, ink) ->
                            if (amount.signum() > 0) Box(Modifier.weight(amount.toFloat()).fillMaxHeight().background(color),
                                contentAlignment = Alignment.Center) {
                                if (inline) Text(amount.toPlainString(), style = style,
                                    color = ink)
                            }
                        }
                    }
                }
                if (inline) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Meta(label, Modifier.width(caption))
                    Box(Modifier.weight(1f)) { bars() }
                    Text(total, Modifier.width(end), style = style)
                } else {
                    Text("$label · $total", style = Spark.note)
                    bars()
                    Meta("计算 ${run.compute.toPlainString()} 小时 · 其他 ${run.other.toPlainString()} 小时")
                }
            }
            Text(data.changes(), style = Spark.note)
        }
    }
}
