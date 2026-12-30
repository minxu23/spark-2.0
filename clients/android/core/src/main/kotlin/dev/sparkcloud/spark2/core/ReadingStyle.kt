package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.doubleOrNull

/** The four colour sets. Their names are those of the Mac. */
enum class Palette(val title: String) {
    CLOUD("云卷天青"), PINE("松风白露"), OCEAN("星河入海"), FOREST("雨过山林");

    val isGreen get() = this == PINE || this == FOREST
}

/** How articles look on this device. The ranges and defaults are those of `ReadingStyle.swift`, the Mac and the Web. */
@Serializable
data class ReadingStyle(
    val body: String = TEXT, val heading: String = SYSTEM, val size: Double = 19.0, val line: Double = 1.88, val width: Double = 666.0, val margin: Double = 21.0,
    val headings: Level = Level.NORMAL, val gaps: Level = Level.NORMAL, val justified: Boolean = false,
    /** Headings in the colour of the theme. */
    val tinted: Boolean = false, val sheet: Sheet = Sheet.THEME, val customGap: Double? = null,
) {
    enum class Sheet(val title: String) { THEME("跟随主题"), CLOUD("云舞白"), WHITE("纯白"), WARM("暖纸"), NIGHT("深色") }
    enum class Level(val title: String, val scale: Double, val gap: Double) { SMALL("小", 0.85, 0.55), NORMAL("标准", 1.0, 1.0), LARGE("大", 1.2, 1.55) }

    val paragraphGap get() = customGap ?: gaps.gap

    fun kept(): String = json.encodeToString(this)

    companion object {
        const val SYSTEM = "system"
        /** 霞鹜文楷, which comes with the app. The face of the text until another one is chosen. */
        const val TEXT = "LXGWWenKai-Regular"
        val sizes = 10.0..24.0
        val lines = 1.35..2.5
        val widths = 480.0..920.0
        val margins = 12.0..48.0
        val paragraphGaps = 0.25..2.0
        private val json = Json { encodeDefaults = true }

        /** A value that is missing or out of range falls back on its own. */
        fun of(kept: String?): ReadingStyle {
            val plain = ReadingStyle()
            val fields = try { kept?.let { json.parseToJsonElement(it) } as? JsonObject } catch (_: IllegalArgumentException) { null } ?: return plain
            fun field(name: String) = fields[name] as? JsonPrimitive
            fun text(name: String, other: String) = field(name)?.takeIf { it.isString }?.content ?: other
            fun number(name: String, range: ClosedFloatingPointRange<Double>, other: Double) = field(name)?.doubleOrNull?.takeIf { it.isFinite() }?.coerceIn(range) ?: other
            fun <T : Enum<T>> choice(name: String, all: List<T>, other: T) = all.firstOrNull { it.name == field(name)?.content } ?: other
            return ReadingStyle(
                text("body", plain.body), text("heading", plain.heading), number("size", sizes, plain.size), number("line", lines, plain.line),
                number("width", widths, plain.width), number("margin", margins, plain.margin),
                choice("headings", Level.entries, plain.headings), choice("gaps", Level.entries, plain.gaps),
                field("justified")?.booleanOrNull ?: plain.justified, field("tinted")?.booleanOrNull ?: plain.tinted, choice("sheet", Sheet.entries, plain.sheet),
                field("customGap")?.doubleOrNull?.takeIf(Double::isFinite)?.coerceIn(paragraphGaps))
        }
    }
}
