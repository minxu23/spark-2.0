package dev.sparkcloud.spark2.core

import java.math.BigDecimal

/** Two positive totals measured under one scope. Only the explicit record format is interpreted. */
class CycleComparison private constructor(val before: Run, val after: Run) {
    data class Run(val compute: BigDecimal, val other: BigDecimal) {
        val total = compute + other
        fun line(label: String) = "$label · 计算${compute.toPlainString()}小时 · 其他${other.toPlainString()}小时"
    }
    enum class Field(val label: String) {
        INITIAL_COMPUTE("原方案计算"), INITIAL_OTHER("原方案其他"),
        NEW_COMPUTE("调整后计算"), NEW_OTHER("调整后其他")
    }
    data class Record(val chart: CycleComparison, val scope: String, val detail: String)

    fun lines() = before.line("原方案") + "\n" + after.line("调整后")
    fun changes(): String {
        fun describe(delta: BigDecimal) = when (delta.signum()) {
            0 -> "不变"
            else -> (if (delta.signum() < 0) "减少" else "增加") + delta.abs().stripTrailingZeros().toPlainString() + "小时"
        }
        return "计算时间" + describe(after.compute - before.compute) + "，其他用时" + describe(after.other - before.other) + "。"
    }
    companion object {
        private val number = Regex("""[0-9]{1,6}(?:\.[0-9]{1,3})?""")
        fun from(inputs: List<String>): CycleComparison? {
            if (inputs.size != Field.entries.size) return null
            val values = inputs.map { number.matchEntire(it.trim())?.value?.toBigDecimal() ?: return null }
            val first = Run(values[Field.INITIAL_COMPUTE.ordinal], values[Field.INITIAL_OTHER.ordinal])
            val second = Run(values[Field.NEW_COMPUTE.ordinal], values[Field.NEW_OTHER.ordinal])
            return if (first.total.signum() == 0 || second.total.signum() == 0) null else CycleComparison(first, second)
        }
        fun explanation(data: CycleComparison?, scope: String, reason: String): String =
            listOfNotNull(data?.lines(), scope.trim().takeIf { it.isNotBlank() }?.let { "测量范围 · $it" }, reason.trim()).joinToString("\n")

        fun read(reason: String): Record? {
            val rows = reason.split('\n', limit = 4)
            if (rows.size != 4 || !rows[2].startsWith("测量范围 · ") || rows[3].isBlank()) return null
            val scope = rows[2].removePrefix("测量范围 · ")
            if (scope.isBlank()) return null
            val lines = (rows[0] + "\n" + rows[1]).replace("计算 ", "计算").replace("其他 ", "其他").replace(" 小时", "小时")
            val data = from(number.findAll(lines).map { it.value }.toList()) ?: return null
            if (data.lines() != lines) return null
            return Record(data, scope, rows[2] + "\n" + rows[3])
        }
    }
}
