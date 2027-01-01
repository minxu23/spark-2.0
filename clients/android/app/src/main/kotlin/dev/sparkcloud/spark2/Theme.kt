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
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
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
import androidx.compose.ui.text.font.FontSynthesis
import androidx.compose.ui.text.font.FontFamily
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

/** The colours of one palette, by day or by night. Each of the four has all of its own. */
@Immutable
data class SparkColors(
    val paper: Color, /** Buttons, what is chosen, and the field of a search. */ val side: Color, /** Cards. */ val soft: Color, /** The bar at the bottom, floating buttons and menus. */ val bar: Color,
    /** What opens over a page. */ val sheet: Color,
    val ink: Color, val muted: Color, val rule: Color, /** Words that can be tapped. */ val accent: Color, /** Progress, and a switch that is on. */ val control: Color,
    /** A switch that is off. */ val track: Color, /** The words of a search. */ val hit: Color, /** What stands below a row that is moved aside. */ val swipe: Color,
    /** The chosen one of a few that stand in a row. */ val segment: Color = Color.White,
    /** Levels show by their colours and not by shadows. */ val isDark: Boolean = false,
    /** A highlight of the person. */ val mark: Color = if (isDark) Color(0xFF63512D) else Color(0xFFF4DFAD), /** Marked words that have a note. */ val noted: Color = if (isDark) Color(0xFF7A6233) else Color(0xFFEBCB85), val warm: Color = if (isDark) Color(0xFFF3B48C) else Color(0xFF914B29),
) {
    /** On what opens over a page. */
    val onSheet get() = copy(paper = sheet)
    /** The ground of the chosen page in a bar. */
    val chosen get() = if (isDark) Color.White.copy(alpha = 0.11f) else accent.copy(alpha = 0.11f)
    /** Below a row that is moved aside: a second choice, and what takes the article away. White words stand on them. */
    val beside get() = if (isDark) Color(0xFF55564F) else Color(0xFF64635E)
    val grave get() = if (isDark) Color(0xFF8F3A2C) else Color(0xFFA33A2A)
}

private val cloud = SparkColors(
    paper = Color(0xFFFAF8F2), side = Color(0xFFEEEAE4), soft = Color(0xFFFFFEFA), bar = Color(0xFFFFFDF8), sheet = Color(0xFFFFFEFA),
    ink = Color(0xFF252521), muted = Color(0xFF67655D), rule = Color(0xFFE3DFD6), accent = Color(0xFF1265D8), control = Color(0xFF1265D8),
    track = Color(0xFFBBC9DE), hit = Color(0xFFD5E3FA), swipe = Color(0xFF254783))
private val cloudNight = SparkColors(
    paper = Color(0xFF1B1D22), side = Color(0xFF232732), soft = Color(0xFF282B31), bar = Color(0xFF22252C), sheet = Color(0xFF282B31),
    ink = Color(0xFFF4F3ED), muted = Color(0xFFC0C2C8), rule = Color(0xFF373A41), accent = Color(0xFF6EAAFF), control = Color(0xFF6EAAFF),
    track = Color(0xFF50545C), hit = Color(0xFF2F3F5E), swipe = Color(0xFF33507F), segment = Color(0xFF4A4E56), isDark = true)
private val pine = SparkColors(
    paper = Color(0xFFF0EEE9), side = Color(0xFFE2E0D9), soft = Color(0xFFFBFAF6), bar = Color(0xFFFBFAF6), sheet = Color(0xFFF0EEE9),
    ink = Color(0xFF292A28), muted = Color(0xFF64635E), rule = Color(0xFFD9D7D2), accent = Color(0xFF006E48), control = Color(0xFF006E48),
    track = Color(0xFFC6C3BB), hit = Color(0xFFD0E4D9), swipe = Color(0xFF006E48))
private val pineNight = SparkColors(
    paper = Color(0xFF202227), side = Color(0xFF363A40), soft = Color(0xFF2B2E34), bar = Color(0xFF363A40), sheet = Color(0xFF2B2E34),
    ink = Color(0xFFEBEBEE), muted = Color(0xFFB6BAC2), rule = Color(0xFF40444B), accent = Color(0xFF74DEB1), control = Color(0xFF4FAE88),
    track = Color(0xFF50545C), hit = Color(0xFF2A4A3D), swipe = Color(0xFF2C6650), segment = Color(0xFF4A4E56), isDark = true)
private val ocean = SparkColors(
    paper = Color(0xFFEDF1F8), side = Color(0xFFDDE5F1), soft = Color(0xFFFFFFFF), bar = Color(0xFFFFFFFF), sheet = Color(0xFFEDF1F8),
    ink = Color(0xFF172842), muted = Color(0xFF53657D), rule = Color(0xFFD3DCEA), accent = Color(0xFF184A9D), control = Color(0xFF155BD7),
    track = Color(0xFFB9C5D8), hit = Color(0xFFCFDDF6), swipe = Color(0xFF184A9D))
private val oceanNight = SparkColors(
    paper = Color(0xFF111A2B), side = Color(0xFF293754), soft = Color(0xFF1C2740), bar = Color(0xFF293754), sheet = Color(0xFF1A253C),
    ink = Color(0xFFE6ECF6), muted = Color(0xFFA8B5CA), rule = Color(0xFF303E5A), accent = Color(0xFF8DAEF0), control = Color(0xFF779CE0),
    track = Color(0xFF485875), hit = Color(0xFF2F4675), swipe = Color(0xFF33507F), segment = Color(0xFF3A4B6D), isDark = true)
private val forest = SparkColors(
    paper = Color(0xFFEFF3F3), side = Color(0xFFDEE8E6), soft = Color(0xFFFFFFFF), bar = Color(0xFFFFFFFF), sheet = Color(0xFFEFF3F3),
    ink = Color(0xFF18292C), muted = Color(0xFF536A66), rule = Color(0xFFD3DFDC), accent = Color(0xFF155B4E), control = Color(0xFF006E48),
    track = Color(0xFFB9C8C4), hit = Color(0xFFCDE6DC), swipe = Color(0xFF155B4E))
private val forestNight = SparkColors(
    paper = Color(0xFF13201F), side = Color(0xFF2A3E3A), soft = Color(0xFF1D2D2B), bar = Color(0xFF2A3E3A), sheet = Color(0xFF1B2A28),
    ink = Color(0xFFE5EEEB), muted = Color(0xFFA6B9B4), rule = Color(0xFF30443F), accent = Color(0xFF74DEB1), control = Color(0xFF4FAE88),
    track = Color(0xFF465C56), hit = Color(0xFF285043), swipe = Color(0xFF2C6650), segment = Color(0xFF3B534D), isDark = true)

// Separate grouped surfaces from the page without changing the reader or sheets.
private val cloudOverview = cloud.copy(soft = Color(0xFFFFFEFA))
internal val SparkColors.minePaper: Color get() = overview.paper
private val nightOverview = cloudNight.copy()
internal val SparkColors.overview: SparkColors get() = when (this) {
    cloud -> cloudOverview
    cloudNight -> nightOverview
    else -> this
}

internal val SparkColors.isCloudPalette: Boolean get() =
    this === cloud || this === cloudNight || this === cloudOverview || this === nightOverview

@Composable
internal fun OverviewColors(content: @Composable () -> Unit) =
    CompositionLocalProvider(LocalColors provides Spark.colors.overview, content = content)

/** The values stand in the tables of 手机版新界面.md, for the iPhone and for Android. */
fun colors(palette: Palette, isDark: Boolean): SparkColors = when (palette) {
    Palette.CLOUD -> if (isDark) cloudNight else cloud
    Palette.PINE -> if (isDark) pineNight else pine
    Palette.OCEAN -> if (isDark) oceanNight else ocean
    Palette.FOREST -> if (isDark) forestNight else forest
}

/** The colours of an article. A page with its own colour needs words that can be read on it, whatever the system shows. */
fun colors(palette: Palette, sheet: ReadingStyle.Sheet, isDark: Boolean): SparkColors = when (sheet) {
    ReadingStyle.Sheet.THEME -> colors(palette, isDark)
    ReadingStyle.Sheet.CLOUD -> colors(palette, false).copy(paper = Color(0xFFF0EEE9))
    ReadingStyle.Sheet.WHITE -> colors(palette, false).copy(paper = Color.White)
    ReadingStyle.Sheet.WARM -> colors(palette, false).copy(paper = Color(0xFFF5E8CF))
    ReadingStyle.Sheet.NIGHT -> colors(palette, true)
}

private val LocalColors = staticCompositionLocalOf { cloud }

object Spark {
    val colors: SparkColors @Composable get() = LocalColors.current
    private val ui = TextStyle(fontFamily = FontFamily.SansSerif, fontSynthesis = FontSynthesis.None, localeList = LocaleList("zh-Hans-CN"))
    /** The four main pages. */
    val title = ui.copy(fontSize = 34.sp, lineHeight = 44.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp)
    /** An article. */
    val article = ui.copy(fontSize = 28.sp, lineHeight = 39.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp)
    /** A page behind a main one. */
    val sub = ui.copy(fontSize = 18.sp, lineHeight = 26.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp)
    val heading = ui.copy(fontSize = 20.sp, lineHeight = 28.sp, fontWeight = FontWeight.Medium, letterSpacing = 0.sp)
    /** The title of an article in a list. */
    val row = ui.copy(fontSize = 17.sp, lineHeight = 26.sp, letterSpacing = 0.sp)
    val strongRow = row.copy(fontWeight = FontWeight.Medium)
    val note = ui.copy(fontSize = 14.5.sp, lineHeight = 22.sp, letterSpacing = 0.sp)
    val status = ui.copy(fontSize = 14.sp, lineHeight = 20.sp, letterSpacing = 0.sp)
    val body = ui.copy(fontSize = 16.sp, lineHeight = 24.sp, letterSpacing = 0.sp)
    val meta = ui.copy(fontSize = 13.sp, lineHeight = 18.sp, letterSpacing = 0.sp)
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
        primary = colors.control, onPrimary = colors.paper, secondary = colors.control, onSecondary = colors.paper,
        secondaryContainer = colors.soft, onSecondaryContainer = colors.accent,
        background = colors.paper, onBackground = colors.ink, surface = colors.paper, onSurface = colors.ink,
        surfaceVariant = colors.side, onSurfaceVariant = colors.muted, surfaceContainer = colors.bar,
        surfaceContainerHigh = colors.sheet, surfaceContainerHighest = colors.side, outline = colors.muted, outlineVariant = colors.rule,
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
    fun TextStyle.simplified() = copy(localeList = language, fontSynthesis = FontSynthesis.None)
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
) { Text(text, style = Spark.body, fontWeight = FontWeight.Medium) }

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
    }, dismissButton = dismissButton, title = title, text = text, containerColor = Spark.colors.sheet)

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
fun SheetFrame(title: String, close: String, onClose: () -> Unit, action: (@Composable () -> Unit)? = null, header: (@Composable () -> Unit)? = null, edgeBottom: Boolean = false, content: @Composable ColumnScope.() -> Unit) =
    // Without the pointer input a finger beside the words would reach the page below.
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).windowInsetsPadding(
        if (edgeBottom) WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)
        else WindowInsets.safeDrawing
    ).imePadding()) {
        if (header != null) header() else Top(title, { if (close == "关闭" || close == "返回") Buttons { BackButton(onClose) } else PlainButton(close, run = onClose) }, action)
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
fun Modifier.floating(height: Dp) = then(if (Spark.colors.isDark) Modifier else Modifier.shadow(height, CircleShape, ambientColor = shade, spotColor = shade)).background(Spark.colors.bar, CircleShape)

@Composable
fun PictureButton(icon: Int, name: String, run: () -> Unit) = PictureButton(icon, name, true, run)

@Composable
internal fun PictureButton(icon: Int, name: String, enabled: Boolean, run: () -> Unit) {
    val size = Modifier.size(48.dp)
    val picture: @Composable () -> Unit = {
        Icon(painterResource(icon), name.takeIf { enabled }, Modifier.size(22.dp), Spark.colors.ink)
    }
    if (enabled) IconButton(run, size, content = picture)
    else Box(size, contentAlignment = Alignment.Center) { picture() }
}

/** What the bar at the bottom covers of a page. */
val LocalRoom = compositionLocalOf { 0.dp }

/** A scrolling column that stays readable on a wide screen. */
@Composable
fun Page(modifier: Modifier = Modifier, scroll: androidx.compose.foundation.ScrollState = rememberScrollState(), content: @Composable ColumnScope.() -> Unit) =
    Box(modifier.fillMaxSize().verticalScroll(scroll), Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 562.dp).fillMaxWidth().padding(horizontal = Blue.margin, vertical = if (Spark.colors.isCloudPalette) 12.dp else 21.dp)
            .padding(bottom = LocalRoom.current), Arrangement.spacedBy(if (Spark.colors.isCloudPalette) 14.dp else 20.dp), content = content)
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
    in 60..3599 -> "${past / 60}分钟前"
    in 3600..86_399 -> "${past / 3600}小时前"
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
