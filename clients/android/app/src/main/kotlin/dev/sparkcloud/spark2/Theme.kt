package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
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
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.intl.LocaleList
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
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
)

private val light = SparkColors(
    accent = Color(0xFF1A4394), control = Color(0xFF2050B0), onControl = Color(0xFFFFFFFF), ink = Color(0xFF292A28),
    muted = Color(0xFF64635E), mark = Color(0xFFF4DFAD), paper = Color(0xFFF0EEE9), rule = Color(0xFFD9D7D2),
    side = Color(0xFFE6E4DE), signal = Color(0xFF155BD7), soft = Color(0xFFFBFAF6), warm = Color(0xFF914B29))
private val dark = SparkColors(
    accent = Color(0xFF8DAEF0), control = Color(0xFF6D93D8), onControl = Color(0xFF202227), ink = Color(0xFFEBEBEE),
    muted = Color(0xFFB6BAC2), mark = Color(0xFF63512D), paper = Color(0xFF202227), rule = Color(0xFF40444B),
    side = Color(0xFF191B20), signal = Color(0xFF779CE0), soft = Color(0xFF363A40), warm = Color(0xFFF3B48C))

private val green = Color(0xFF006E48)
// Darker than on the Mac, because white words stand on it.
private val greenControl = Color(0xFF00704B)

/** The colours in which a palette differs from the first one. The values are those of the Mac and the iPhone. */
fun colors(palette: Palette, isDark: Boolean): SparkColors = when {
    isDark && palette.isGreen -> Color(0xFF74DEB1).let { dark.copy(accent = it, signal = it, control = it) }
    isDark -> dark
    palette == Palette.PINE -> light.copy(accent = green, signal = green, control = greenControl)
    palette == Palette.OCEAN -> light.copy(paper = Color(0xFFF6F8FC), side = Color(0xFFEDF1F8), ink = Color(0xFF172842), muted = Color(0xFF586B84),
                                           rule = Color(0xFFDBE3EF), accent = Color(0xFF184A9D), soft = Color(0xFFE2EBFE))
    palette == Palette.FOREST -> light.copy(paper = Color(0xFFFCFDFD), side = Color(0xFFEFF3F3), ink = Color(0xFF18292C), muted = Color(0xFF576E6A),
                                            rule = Color(0xFFDCE6E3), accent = Color(0xFF155B4E), soft = Color(0xFFDCF1E9), signal = green, control = greenControl)
    else -> light
}

/** The colours of an article. A page with its own colour needs words that can be read on it, whatever the system shows. */
fun colors(palette: Palette, sheet: ReadingStyle.Sheet, isDark: Boolean): SparkColors = when (sheet) {
    ReadingStyle.Sheet.THEME -> colors(palette, isDark)
    ReadingStyle.Sheet.CLOUD -> colors(palette, false).copy(paper = Color(0xFFF0EEE9))
    ReadingStyle.Sheet.WHITE -> colors(palette, false).copy(paper = Color.White)
    ReadingStyle.Sheet.WARM -> colors(palette, false).copy(paper = Color(0xFFF5E8CF))
    ReadingStyle.Sheet.NIGHT -> colors(palette, true).copy(paper = Color(0xFF202227))
}

private val LocalColors = staticCompositionLocalOf { light }

object Spark {
    val colors: SparkColors @Composable get() = LocalColors.current
    val title = TextStyle(fontSize = 29.sp, lineHeight = 36.sp, fontWeight = FontWeight.SemiBold, letterSpacing = 0.sp)
    val heading = TextStyle(fontSize = 22.sp, lineHeight = 29.sp, fontWeight = FontWeight.Bold, letterSpacing = 0.sp)
    val body = TextStyle(fontSize = 16.sp, lineHeight = 24.sp, letterSpacing = 0.sp)
    val meta = TextStyle(fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = 0.sp)
}

@Composable
fun SparkTheme(palette: Palette = (LocalContext.current.applicationContext as SparkApp).appearance.palette, content: @Composable () -> Unit) =
    Themed(colors(palette, isSystemInDarkTheme()), isSystemInDarkTheme(), content)

@Composable
fun Themed(colors: SparkColors, night: Boolean, content: @Composable () -> Unit) {
    val scheme = (if (night) darkColorScheme() else lightColorScheme()).copy(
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
    run, Modifier.fillMaxWidth().heightIn(min = 50.dp), enabled, RoundedCornerShape(8.dp),
    ButtonDefaults.buttonColors(Spark.colors.control, Spark.colors.onControl, Spark.colors.control.copy(alpha = 0.4f), Spark.colors.onControl),
) { Text(text, style = Spark.body, fontWeight = FontWeight.SemiBold) }

@Composable
fun PlainButton(text: String, color: Color = Spark.colors.accent, run: () -> Unit) =
    TextButton(run, Modifier.widthIn(min = 1.dp).heightIn(min = 48.dp), contentPadding = PaddingValues(vertical = 8.dp), shape = RoundedCornerShape(8.dp)) { Text(text, Modifier.widthIn(min = 48.dp), color, style = Spark.body, fontWeight = FontWeight.Medium) }

/** A short message with what to do next. */
@Composable
fun Note(text: String, action: String? = null, run: () -> Unit = {}) = Panel {
    Text(text)
    if (action != null) PlainButton(action, run = run)
}

@Composable
fun Panel(content: @Composable ColumnScope.() -> Unit) = Column(
    Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.soft).padding(12.dp),
    Arrangement.spacedBy(8.dp), content = content)

@Composable
fun Working(text: String) = Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
    CircularProgressIndicator(Modifier.size(20.dp), color = Spark.colors.control, strokeWidth = 2.dp)
    Text(text, color = Spark.colors.muted)
}

/** A page over the others, with one way back. */
@Composable
fun Sheet(title: String, close: String, onClose: () -> Unit, action: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) =
    // Without the pointer input a finger beside the words would reach the page below.
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding().imePadding()) {
        Box(Modifier.fillMaxWidth().padding(horizontal = 21.dp), Alignment.Center) {
            Box(Modifier.align(Alignment.CenterStart)) { PlainButton(close, run = onClose) }
            Text(title, Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold)
            if (action != null) Box(Modifier.align(Alignment.CenterEnd)) { action() }
        }
        Page(content = content)
    }

/** A scrolling column that stays readable on a wide screen. */
@Composable
fun Page(modifier: Modifier = Modifier, content: @Composable ColumnScope.() -> Unit) =
    Box(modifier.fillMaxSize().verticalScroll(rememberScrollState()), Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 562.dp).fillMaxWidth().padding(21.dp), Arrangement.spacedBy(20.dp), content = content)
    }

@Composable
fun BackButton(run: () -> Unit) = IconButton(run, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.back), "返回") }

private fun moment(seconds: Long) = LocalDateTime.ofInstant(Instant.ofEpochSecond(seconds), ZoneId.systemDefault())
private fun formatter(pattern: String) = DateTimeFormatter.ofPattern(pattern, Locale.CHINA)
private val day = formatter("yyyy年M月d日")
private val time = formatter("HH:mm")
private val weekday = formatter("M月d日 EEEE")

fun dayText(seconds: Long): String = moment(seconds).format(day)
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
