package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.DialogWindowProvider
import dev.sparkcloud.spark2.core.Palette
import dev.sparkcloud.spark2.core.ReadingStyle
import java.time.Instant
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** The colours of design/system, under the same names as in the iPhone app. */
@Immutable
data class SparkColors(
    val accent: Color, val control: Color, val onControl: Color, val ink: Color, val muted: Color, val mark: Color,
    val paper: Color, val rule: Color, val side: Color, val signal: Color, val soft: Color, val warm: Color,
    /** Levels show by their colours and not by shadows. */
    val isDark: Boolean = false,
)

private val light = SparkColors(
    accent = Color(0xFF1A4394), control = Color(0xFF155BD7), onControl = Color(0xFFFFFFFF), ink = Color(0xFF1F201E),
    muted = Color(0xFF686761), mark = Color(0xFFF4DFAD), paper = Color(0xFFF7F6F2), rule = Color(0xFFE3E1DA),
    side = Color(0xFFEAE8E1), signal = Color(0xFF155BD7), soft = Color(0xFFFFFFFF), warm = Color(0xFF914B29))
/** The first look of Spark 2.0, on which the other palettes still stand. */
private val early = light.copy(control = Color(0xFF2050B0), ink = Color(0xFF292A28), muted = Color(0xFF64635E), paper = Color(0xFFF0EEE9),
                               rule = Color(0xFFD9D7D2), side = Color(0xFFE6E4DE), soft = Color(0xFFFBFAF6))
private val dark = SparkColors(
    accent = Color(0xFFA3BDEE), control = Color(0xFFA3BDEE), onControl = Color(0xFF181916), ink = Color(0xFFE8E6DF),
    muted = Color(0xFFA3A198), mark = Color(0xFF57481F), paper = Color(0xFF181916), rule = Color(0xFF34352F),
    side = Color(0xFF2A2B27), signal = Color(0xFFA3BDEE), soft = Color(0xFF232420), warm = Color(0xFFDDA07F), isDark = true)
/** The night of the other palettes. */
private val earlyDark = SparkColors(
    accent = Color(0xFF8DAEF0), control = Color(0xFF6D93D8), onControl = Color(0xFF202227), ink = Color(0xFFEBEBEE),
    muted = Color(0xFFB6BAC2), mark = Color(0xFF63512D), paper = Color(0xFF202227), rule = Color(0xFF40444B),
    side = Color(0xFF191B20), signal = Color(0xFF779CE0), soft = Color(0xFF363A40), warm = Color(0xFFF3B48C), isDark = true)

private val green = Color(0xFF006E48)
// Darker than on the Mac, because white words stand on it.
private val greenControl = Color(0xFF00704B)

/** The colours in which a palette differs from the first one. The values are those of the Mac and the iPhone. */
fun colors(palette: Palette, isDark: Boolean): SparkColors = when {
    isDark && palette.isGreen -> Color(0xFF74DEB1).let { earlyDark.copy(accent = it, signal = it, control = it) }
    isDark -> if (palette == Palette.CLOUD) dark else earlyDark
    palette == Palette.PINE -> early.copy(accent = green, signal = green, control = greenControl)
    palette == Palette.OCEAN -> early.copy(paper = Color(0xFFF6F8FC), side = Color(0xFFEDF1F8), ink = Color(0xFF172842), muted = Color(0xFF586B84),
                                           rule = Color(0xFFDBE3EF), accent = Color(0xFF184A9D), soft = Color(0xFFFFFFFF))
    palette == Palette.FOREST -> early.copy(paper = Color(0xFFFCFDFD), side = Color(0xFFEFF3F3), ink = Color(0xFF18292C), muted = Color(0xFF576E6A),
                                            rule = Color(0xFFDCE6E3), accent = Color(0xFF155B4E), soft = Color(0xFFFFFFFF), signal = green, control = greenControl)
    else -> light
}

/** The colours of an article. A page with its own colour needs words that can be read on it, whatever the system shows. */
fun colors(palette: Palette, sheet: ReadingStyle.Sheet, isDark: Boolean): SparkColors = when (sheet) {
    ReadingStyle.Sheet.THEME -> colors(palette, isDark)
    ReadingStyle.Sheet.CLOUD -> colors(palette, false).copy(paper = Color(0xFFF0EEE9))
    ReadingStyle.Sheet.WHITE -> colors(palette, false).copy(paper = Color.White)
    ReadingStyle.Sheet.WARM -> colors(palette, false).copy(paper = Color(0xFFF5E8CF))
    ReadingStyle.Sheet.NIGHT -> colors(palette, true)
}

private val LocalColors = staticCompositionLocalOf { light }

object Spark {
    val colors: SparkColors @Composable get() = LocalColors.current
    /** The four main pages. */
    val title = TextStyle(fontSize = 34.sp, lineHeight = 44.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.sp)
    /** An article. */
    val article = TextStyle(fontSize = 28.sp, lineHeight = 39.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.sp)
    /** A page behind a main one. */
    val sub = TextStyle(fontSize = 18.sp, lineHeight = 26.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp)
    val heading = TextStyle(fontSize = 20.sp, lineHeight = 28.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.sp)
    /** The title of an article in a list. */
    val row = TextStyle(fontSize = 17.sp, lineHeight = 26.sp, letterSpacing = 0.sp)
    val note = TextStyle(fontSize = 14.5.sp, lineHeight = 22.sp, letterSpacing = 0.sp)
    val status = TextStyle(fontSize = 14.sp, lineHeight = 20.sp, letterSpacing = 0.sp)
    val body = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, letterSpacing = 0.sp)
    val meta = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = 0.sp)
}

@Composable
fun SparkTheme(palette: Palette = (LocalContext.current.applicationContext as SparkApp).appearance.palette, content: @Composable () -> Unit) =
    Themed(colors(palette, isNight()), content)

/** What the person chose for Spark, or else what the system shows. */
@Composable
fun isNight(): Boolean = (LocalContext.current.applicationContext as SparkApp).appearance.look.isNight(isSystemInDarkTheme())

@Composable
fun Themed(colors: SparkColors, content: @Composable () -> Unit) {
    val scheme = (if (colors.isDark) darkColorScheme() else lightColorScheme()).copy(
        primary = colors.control, onPrimary = colors.onControl, secondary = colors.control, onSecondary = colors.onControl,
        secondaryContainer = colors.soft, onSecondaryContainer = colors.accent,
        background = colors.paper, onBackground = colors.ink, surface = colors.paper, onSurface = colors.ink,
        surfaceVariant = colors.side, onSurfaceVariant = colors.muted, surfaceContainer = colors.paper,
        surfaceContainerHigh = colors.soft, surfaceContainerHighest = colors.side, outline = colors.muted, outlineVariant = colors.rule,
        error = colors.warm)
    CompositionLocalProvider(LocalColors provides colors) {
        MaterialTheme(scheme, typography = simplifiedChinese(Typography())) {
            CompositionLocalProvider(LocalContentColor provides colors.ink) { content() }
        }
    }
}

/** Simplified forms of the characters, whatever language the phone uses. */
private fun simplifiedChinese(base: Typography): Typography {
    val language = LocaleList("zh-Hans-CN")
    fun TextStyle.simplified() = copy(localeList = language)
    return Typography(
        base.displayLarge.simplified(), base.displayMedium.simplified(), base.displaySmall.simplified(),
        base.headlineLarge.simplified(), base.headlineMedium.simplified(), base.headlineSmall.simplified(),
        base.titleLarge.simplified(), base.titleMedium.simplified(), base.titleSmall.simplified(),
        base.bodyLarge.simplified().merge(Spark.body), base.bodyMedium.simplified(), base.bodySmall.simplified(),
        base.labelLarge.simplified(), base.labelMedium.simplified(), base.labelSmall.simplified())
}

@Composable
fun Heading(text: String, style: TextStyle = Spark.heading) = Text(text, Modifier.semantics { heading() }, style = style)

@Composable
fun Meta(text: String, modifier: Modifier = Modifier) = Text(text, modifier, color = Spark.colors.muted, style = Spark.meta)

@Composable
fun PrimaryButton(text: String, enabled: Boolean = true, run: () -> Unit) = Button(
    run, Modifier.fillMaxWidth().heightIn(min = 48.dp), enabled, CircleShape,
    ButtonDefaults.buttonColors(Spark.colors.side, Spark.colors.accent, Spark.colors.side, Spark.colors.muted),
) { Text(text, style = Spark.body, fontWeight = FontWeight.SemiBold) }

@Composable
fun PlainButton(text: String, color: Color = Spark.colors.accent, run: () -> Unit) =
    TextButton(run, Modifier.widthIn(min = 1.dp).heightIn(min = 48.dp), contentPadding = PaddingValues(vertical = 8.dp), shape = RoundedCornerShape(8.dp)) { Text(text, Modifier.widthIn(min = 48.dp), color, style = Spark.body, fontWeight = FontWeight.Medium) }

/** One of a few choices: grey with blue words when it is on, and only a thin line around the others. */
@Composable
fun Modifier.chip(on: Boolean, shape: Shape = CircleShape) = clip(shape).then(if (on) Modifier.background(Spark.colors.side) else Modifier.border(1.dp, Spark.colors.rule, shape))

/** A question of the app over the page, which stays easy to see. */
@Composable
fun Question(close: () -> Unit, confirm: @Composable () -> Unit, dismissButton: (@Composable () -> Unit)? = null, title: (@Composable () -> Unit)? = null, text: (@Composable () -> Unit)? = null) =
    AlertDialog(close, {
        (LocalView.current.parent as? DialogWindowProvider)?.window?.let { window -> SideEffect { window.setDimAmount(0.13f) } }
        confirm()
    }, dismissButton = dismissButton, title = title, text = text, containerColor = Spark.colors.paper)

/** A short message with what to do next. */
@Composable
fun Note(text: String, action: String? = null, run: () -> Unit = {}) = Panel {
    Text(text)
    if (action != null) PlainButton(action, run = run)
}

@Composable
fun Panel(content: @Composable ColumnScope.() -> Unit) = Column(
    Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft).padding(14.dp),
    Arrangement.spacedBy(8.dp), content = content)

@Composable
fun Working(text: String) = Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
    CircularProgressIndicator(Modifier.size(20.dp), color = Spark.colors.control, strokeWidth = 2.dp)
    Text(text, color = Spark.colors.muted)
}

/** A page over the others, with one way back. A page that changes nothing by being left has the round button, and the others say what happens. */
@Composable
fun Sheet(title: String, close: String, onClose: () -> Unit, action: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) =
    SheetFrame(title, close, onClose, action) { Page(content = content) }

/** The same for a page that scrolls by itself. */
@Composable
fun SheetFrame(title: String, close: String, onClose: () -> Unit, action: (@Composable () -> Unit)? = null, content: @Composable () -> Unit) =
    // Without the pointer input a finger beside the words would reach the page below.
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding().imePadding()) {
        Top(title, { if (close == "关闭" || close == "返回") Buttons { BackButton(onClose) } else PlainButton(close, run = onClose) }, action)
        content()
    }

/** The top of a page behind a main one. The title stands in the middle and never below the buttons. */
@Composable
fun Top(title: String, start: @Composable () -> Unit, end: (@Composable () -> Unit)? = null) = Layout({
    Box { start() }
    Text(title, Modifier.semantics { heading() }, style = Spark.sub, maxLines = 1, overflow = TextOverflow.Ellipsis)
    Box { end?.invoke() }
}, Modifier.fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp)) { (start, title, end), room ->
    val loose = room.copy(minWidth = 0, minHeight = 0)
    val left = start.measure(loose)
    val right = end.measure(loose.copy(maxWidth = (room.maxWidth - left.width).coerceAtLeast(0)))
    val gap = 8.dp.roundToPx()
    val words = title.measure(loose.copy(maxWidth = (room.maxWidth - left.width - right.width - 2 * gap).coerceAtLeast(0)))
    val height = maxOf(left.height, words.height, right.height, 48.dp.roundToPx())
    layout(room.maxWidth, height) {
        left.placeRelative(0, (height - left.height) / 2)
        right.placeRelative(room.maxWidth - right.width, (height - right.height) / 2)
        val from = left.width + gap
        words.placeRelative(((room.maxWidth - words.width) / 2).coerceIn(from, maxOf(from, room.maxWidth - right.width - gap - words.width)), (height - words.height) / 2)
    }
}

/** Round white ground for one or more buttons with a picture. */
@Composable
fun Buttons(content: @Composable RowScope.() -> Unit) = Row(Modifier.floating(5.dp), content = content)

private val shade = Color(0x66292A28)

/** A capsule that lies over the page. */
@Composable
fun Modifier.floating(height: Dp) = then(if (Spark.colors.isDark) Modifier else Modifier.shadow(height, CircleShape, ambientColor = shade, spotColor = shade)).background(Spark.colors.soft, CircleShape)

@Composable
fun PictureButton(icon: Int, name: String, run: () -> Unit) = IconButton(run, Modifier.size(48.dp)) { Icon(painterResource(icon), name, Modifier.size(22.dp), Spark.colors.ink) }

/** What the bar at the bottom covers of a page. */
val LocalRoom = compositionLocalOf { 0.dp }

/** A scrolling column that stays readable on a wide screen. */
@Composable
fun Page(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Box(modifier.fillMaxSize().verticalScroll(rememberScrollState()), Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 562.dp).fillMaxWidth().padding(21.dp).padding(bottom = LocalRoom.current), Arrangement.spacedBy(20.dp), content = content)
    }

@Composable
fun BackButton(run: () -> Unit) = PictureButton(R.drawable.back, "返回", run)

private fun moment(seconds: Long) = LocalDateTime.ofInstant(Instant.ofEpochSecond(seconds), ZoneId.systemDefault())
private fun formatter(pattern: String) = DateTimeFormatter.ofPattern(pattern, Locale.CHINA)
private val day = formatter("yyyy年M月d日")
private val time = formatter("HH:mm")
private val weekday = formatter("M月d日 EEEE")

fun dayText(seconds: Long): String = moment(seconds).format(day)
/** Without the year while it is this one. */
fun plainDay(seconds: Long): String = moment(seconds).let { if (it.year == LocalDateTime.now().year) it.format(near) else it.format(day) }
fun timeText(seconds: Long): String = moment(seconds).format(time)
fun todayText(): String = LocalDateTime.now().format(weekday)
private val near = formatter("M月d日")

fun isToday(seconds: Long) = moment(seconds).toLocalDate() == LocalDateTime.now().toLocalDate()
fun isThisWeek(seconds: Long) = moment(seconds).toLocalDate() >= LocalDateTime.now().toLocalDate().minusDays(6)

fun agoText(seconds: Long): String = when (val past = System.currentTimeMillis() / 1000 - seconds) {
    in 0..59 -> "刚刚"
    in 60..3599 -> "${past / 60} 分钟前"
    in 3600..86_399 -> "${past / 3600} 小时前"
    else -> shortDay(seconds)
}

fun shortDay(seconds: Long): String {
    val then = moment(seconds)
    val now = LocalDateTime.now()
    return when {
        then.toLocalDate() == now.toLocalDate() -> then.format(time)
        then.toLocalDate() == now.toLocalDate().minusDays(1) -> "昨天"
        then.year == now.year -> then.format(near)
        else -> then.format(day)
    }
}

/** One line at the edge of the screen that leaves by itself. */
fun tell(context: android.content.Context, words: String) = android.widget.Toast.makeText(context.applicationContext, words, android.widget.Toast.LENGTH_LONG).show()
