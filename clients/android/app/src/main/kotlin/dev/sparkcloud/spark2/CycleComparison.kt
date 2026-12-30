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
import dev.sparkcloud.spark2.core.CycleComparison
import androidx.compose.ui.Alignment

@Composable
internal fun CycleChart(data: CycleComparison) {
    val max = maxOf(data.before.total, data.after.total).toFloat()
    val blue = if (Spark.colors.isDark) Color(0xFF8FB6F2) else Color(0xFF2867B8)
    val gold = if (Spark.colors.isDark) Color(0xFFDBAF68) else Color(0xFFE7C489)
    Column(Modifier.fillMaxWidth().testTag("cycle-chart").padding(vertical = 10.dp),
        verticalArrangement = Arrangement.spacedBy(7.dp)) {
        Text("每轮平均用时", style = Spark.row)
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            Spacer(Modifier.size(10.dp).background(blue))
            Meta("计算")
            Spacer(Modifier.size(10.dp).background(gold))
            Meta("其他（排队、重试与验收）")
        }
        for ((label, run) in listOf("原方案" to data.before, "调整后" to data.after)) {
            Text("$label · 合计 ${run.total.toPlainString()} 小时", style = Spark.note)
            Row(Modifier.fillMaxWidth(run.total.toFloat() / max).height(22.dp).clip(RoundedCornerShape(5.dp))) {
                if (run.compute.signum() != 0) Spacer(Modifier.weight(run.compute.toFloat()).fillMaxHeight().background(blue))
                if (run.other.signum() != 0) Spacer(Modifier.weight(run.other.toFloat()).fillMaxHeight().background(gold))
            }
            Meta("计算 ${run.compute.toPlainString()} 小时 · 其他 ${run.other.toPlainString()} 小时")
        }
        Text(data.changes(), style = Spark.note)
    }
}
