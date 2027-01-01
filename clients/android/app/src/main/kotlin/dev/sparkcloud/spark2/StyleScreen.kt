package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.ReadingStyle
import kotlin.math.roundToInt
import kotlinx.coroutines.launch

/** The same choices from the settings, where no article stands behind them. */
@Composable
fun StyleScreen(place: Place, close: () -> Unit) {
    val appearance = (LocalContext.current.applicationContext as SparkApp).appearance
    BackHandler(onBack = close)
    PreferencePage(place, "阅读与外观", "完成", close) {
        val style = appearance.style
        fun family(id: String) = if (id == ReadingStyle.SYSTEM) null else FontFamily(appearance.fonts.typeface(id))
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).padding(16.dp).semantics(mergeDescendants = true) { contentDescription = "版式示例" }, Arrangement.spacedBy(10.dp)) {
            Text("海边书房", style = ReadingLook(style, tablet = place.shape == Shape.WIDE).titleStyle())
            val gap = with(androidx.compose.ui.platform.LocalDensity.current) { ReadingLook(style).gap.sp.toDp() }
            Column(verticalArrangement = Arrangement.spacedBy(gap)) {
                for (sample in listOf("窗外是海，桌上是昨天没读完的那一页。", "风翻过几页，又翻回来。")) {
                    Text(sample, style = Spark.body, fontFamily = family(style.body), fontSize = style.size.sp,
                        lineHeight = (style.size * style.line).sp, fontWeight = FontWeight.Normal)
                }
            }
        }
        StyleChoices(appearance)
        IconChoice()
    }
}

/** The type, the space and the colours of articles. */
@Composable
private fun AppearanceChoices(appearance: Appearance) {
    val style = appearance.style
    Panel {
        Choices("外观", appearance.look.title, DayNight.entries, { it.title }) { appearance.look = it }
        Choices("文章底色", style.sheet.title, ReadingStyle.Sheet.entries, { it.title }) { appearance.style = style.copy(sheet = it) }
    }
}

@Composable
fun StyleChoices(appearance: Appearance) {
    AppearanceChoices(appearance)
    val style = appearance.style
    val fonts = appearance.fonts
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { address ->
        if (address != null) scope.launch { fonts.add(context, address)?.let { appearance.style = appearance.style.copy(body = it) } }
    }
    var removing by remember { mutableStateOf<FontShelf.Face?>(null) }
    @Composable
    fun font(title: String, now: String, choose: (String) -> Unit) =
        Choices(title, fonts.all.firstOrNull { it.id == now }?.title ?: "缺少的字体，先用系统字体", fonts.all, { it.title }) { choose(it.id) }

    Panel {
        font("正文字体", style.body) { appearance.style = style.copy(body = it) }
        font("标题字体", style.heading) { appearance.style = style.copy(heading = it) }
        fonts.added.forEach { face ->
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text(face.title, Modifier.weight(1f))
                PlainButton("删除", Spark.colors.warm) { removing = face }
            }
        }
        fonts.problem?.let { Text(it, color = Spark.colors.warm) }
        PlainButton("加入字体文件") { picker.launch("*/*") }
    }
    Panel {
        Amount("字号", style.size, ReadingStyle.sizes, 1.0, { "${it.roundToInt()}" }) { appearance.style = style.copy(size = it) }
        Amount("行距", style.line, ReadingStyle.lines, 0.05, { "%.2f".format(java.util.Locale.ROOT, it) }) { appearance.style = style.copy(line = it) }
        Amount("段间距", style.paragraphGap, ReadingStyle.paragraphGaps, 0.05,
               { "%.2f 字".format(java.util.Locale.ROOT, it * 1.2) }) { appearance.style = style.copy(customGap = it) }
        Amount("页边距", style.margin, ReadingStyle.margins, 1.0, { "${it.roundToInt()}" }) { appearance.style = style.copy(margin = it) }
        Amount("最大栏宽", style.width, ReadingStyle.widths, 2.0, { "${it.roundToInt()}" }) { appearance.style = style.copy(width = it) }
        Choices("标题大小", style.headings.title, ReadingStyle.Level.entries, { it.title }) { appearance.style = style.copy(headings = it) }
        Turn("两端对齐", style.justified) { appearance.style = style.copy(justified = it) }
        if (style.justified && !canSpreadHan) Meta("这台手机的系统版本只能对齐外文，中文要 Android 15 以上。")
        Turn("标题用主题色", style.tinted) { appearance.style = style.copy(tinted = it) }
    }
    PlainButton("恢复默认版式") { appearance.style = ReadingStyle() }
    Meta("版式只存在这台手机上。文字大小还会跟随系统设置。")
    removing?.let { face ->
        Question({ removing = null }, { PlainButton("删除", Spark.colors.warm) { appearance.remove(face); removing = null } },
                    dismissButton = { PlainButton("取消") { removing = null } }, title = { Text("删除字体「${face.title}」？") }, text = { Text("以后要用，需要重新加入。") })
    }
}

@Composable
private fun <T> Choices(title: String, now: String, all: List<T>, name: (T) -> String, choose: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.DropdownList) { open = true }, Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(title)
            Text(now, color = Spark.colors.accent)
        }
        DropdownMenu(open, { open = false }, containerColor = Spark.colors.bar) { all.forEach { one -> DropdownMenuItem({ Text(name(one)) }, { open = false; choose(one) }) } }
    }
}

@Composable
private fun Turn(title: String, on: Boolean, change: (Boolean) -> Unit) =
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(on, role = Role.Switch, onValueChange = change), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Text(title)
        Switch(on, null, colors = SwitchDefaults.colors(Color.White, Spark.colors.control, uncheckedThumbColor = Color.White, uncheckedTrackColor = Spark.colors.track, uncheckedBorderColor = Color.Transparent))
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun Amount(title: String, value: Double, range: ClosedFloatingPointRange<Double>, step: Double, text: (Double) -> String, change: (Double) -> Unit) = Column {
    Row(Modifier.fillMaxWidth().clearAndSetSemantics {}, Arrangement.SpaceBetween) {
        Text(title)
        Text(text(value), color = Spark.colors.muted)
    }
    val colors = SliderDefaults.colors(
        activeTrackColor = Spark.colors.accent,
        inactiveTrackColor = Spark.colors.track.copy(alpha = 0.65f),
    )
    Slider(value.toFloat(), {
        // In whole steps, without the crowd of dots that the slider would draw for them.
        val new = (range.start + ((it - range.start) / step).roundToInt() * step).coerceIn(range)
        if (new != value) change(new)
    }, Modifier.fillMaxWidth().heightIn(min = 48.dp).semantics {
        contentDescription = title
        stateDescription = text(value)
    }, valueRange = range.start.toFloat()..range.endInclusive.toFloat(),
        colors = colors,
        thumb = {
            Box(Modifier.height(48.dp), contentAlignment = Alignment.Center) {
                Box(Modifier.size(22.dp).shadow(2.dp, CircleShape).background(Color.White, CircleShape)
                    .border(1.dp, Color.Black.copy(alpha = 0.10f), CircleShape))
            }
        },
        track = { state ->
            SliderDefaults.Track(state, Modifier.height(4.dp), colors = colors,
                thumbTrackGapSize = 0.dp, trackInsideCornerSize = 0.dp, drawStopIndicator = null)
        },
    )
}
