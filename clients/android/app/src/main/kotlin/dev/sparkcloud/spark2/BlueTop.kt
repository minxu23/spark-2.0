package dev.sparkcloud.spark2

import android.app.Activity
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.layout.size
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat
import dev.sparkcloud.spark2.core.Palette
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.pow
import kotlin.math.sin

/** The measures of the design that 「今天」, 「书架」 and 「复盘」 share. `手机版新界面.md`, 「三页共用的蓝色顶部」. */
object Blue {
    /** Of a phone, from the upper edge of the screen. The card of a wider window is [CARD] high. */
    const val PHONE = 340
    const val CARD = 244
    /** The long white box of the three pages, and what lies below it, so that it stands 268 below the upper edge. */
    const val BAR = 52
    const val FOOT = 20
    const val MARGIN = 21
    /** How far down the colour of the dark reaches. */
    const val WASH = 640
    /** The widest a page gets: 660 between its margins. */
    val widest = 702.dp
}

/** Words on the blue: white by day, and those of the page by night. */
val onBlue: Color @Composable get() = if (Spark.colors.isDark) Spark.colors.ink else Color.White
/** Words of less weight there. */
val onBlueFaint: Color @Composable get() = if (Spark.colors.isDark) Spark.colors.muted else Color.White.copy(alpha = 0.78f)
/** The long box to write or search in: white by day. */
val blueField: Color @Composable get() = if (Spark.colors.isDark) Spark.colors.bar else Color.White

/** The colours of the dark appearance, from the upper edge of the screen down into the page. */
private fun wash(palette: Palette, paper: Color): Array<Pair<Float, Color>> {
    val top = when (palette) {
        Palette.CLOUD -> listOf(0xFF2C4274, 0xFF283557, 0xFF232A3C)
        Palette.PINE -> listOf(0xFF1F5240, 0xFF20423A, 0xFF212F30)
        Palette.OCEAN -> listOf(0xFF23457F, 0xFF1C335F, 0xFF162342)
        Palette.FOREST -> listOf(0xFF1D5B4D, 0xFF1A453C, 0xFF162D2A)
    }.map { Color(it) }
    return arrayOf(0f to top[0], 0.45f to top[1], 0.75f to top[2], 1f to paper)
}

/**
 * The ground of one of the three pages, around its list. By night the colour starts at the upper edge of the screen and goes with
 * the list. While the top passes under the words of the system, its colour keeps them apart from what moves below. Once it has
 * left, the title with its buttons stays on the page colour, smaller, and the rows pass below. In a wide window the large title
 * itself stays where it stands.
 */
@Composable
fun BluePage(
    rows: LazyListState, covered: Boolean, title: String, buttons: @Composable RowScope.() -> Unit, modifier: Modifier = Modifier,
    content: @Composable BoxScope.() -> Unit,
) = BoxWithConstraints(modifier.fillMaxSize()) {
    val colors = Spark.colors
    val palette = (androidx.compose.ui.platform.LocalContext.current.applicationContext as SparkApp).appearance.palette
    val density = LocalDensity.current
    val bar = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val room = LocalTop.current
    // As [BlueTop] decides it.
    val isCard = maxWidth >= 600.dp || room.isCard
    // How far the list moves until the whole blue of a phone has left. A wide window has its title stay from the first.
    val away = if (isCard) 0.dp else (Blue.PHONE * growth(density.fontScale)).dp - bar - 4.dp
    val passing by remember(rows) { derivedStateOf { rows.firstVisibleItemIndex > 0 || rows.firstVisibleItemScrollOffset > 1 } }
    val gone by remember(rows, density, away) {
        derivedStateOf { rows.firstVisibleItemIndex > 0 || rows.firstVisibleItemScrollOffset > maxOf(1f, with(density) { away.toPx() }) }
    }
    // What stands at [from] below the upper edge of the screen. By night the colour there may not have left yet.
    fun Modifier.ground(from: Dp) = background(colors.paper).then(if (!colors.isDark) Modifier else Modifier.clipToBounds().drawBehind {
        if (rows.firstVisibleItemIndex > 0) return@drawBehind
        val top = -rows.firstVisibleItemScrollOffset - from.toPx()
        val height = Blue.WASH.dp.toPx()
        drawRect(Brush.verticalGradient(*wash(palette, colors.paper), startY = top, endY = top + height), Offset(0f, top), Size(size.width, height))
    })
    Box(Modifier.fillMaxSize().background(colors.paper).clipToBounds()) {
        if (colors.isDark) Box(Modifier.fillMaxSize().drawBehind {
            val offset = if (rows.firstVisibleItemIndex > 0) return@drawBehind else rows.firstVisibleItemScrollOffset.toFloat()
            val height = Blue.WASH.dp.toPx()
            drawRect(Brush.verticalGradient(*wash(palette, colors.paper), startY = -offset, endY = height - offset), Offset(0f, -offset), Size(size.width, height))
        })
        content()
        if (gone) Column(Modifier.fillMaxWidth()) {
            // A touch on this row does not reach the row of the list that lies under it.
            Column(Modifier.fillMaxWidth().pointerInput(Unit) { detectTapGestures {} }) {
                Box(Modifier.fillMaxWidth().height(bar).ground(0.dp))
                // The large title of a wide window stands a little lower, as in [BlueTop].
                val lower = if (isCard) 12.dp else 0.dp
                Box(Modifier.fillMaxWidth().ground(bar).padding(top = lower), Alignment.TopCenter) {
                    Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().heightIn(min = 51.dp).padding(horizontal = Blue.MARGIN.dp),
                        Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Text(title, Modifier.weight(1f).semantics { heading() }, colors.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
                             style = if (isCard) Spark.title else Spark.title.copy(fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold))
                        Buttons(buttons)
                        room.button?.let { Buttons { it() } }
                    }
                }
            }
            if (!colors.isDark) Box(Modifier.fillMaxWidth().height(12.dp).background(Brush.verticalGradient(listOf(colors.paper, colors.paper.copy(alpha = 0f)))))
        } else if (passing) Box(Modifier.fillMaxWidth().height(bar).then(
            // The card of a wide window starts below, on the page.
            if (!colors.isDark && !isCard) Modifier.background(colors.accent) else Modifier.ground(0.dp)))
    }
    // Words of the system must be read on the blue as well as on the page. A page over this one sets its own.
    val view = LocalView.current
    val window = (view.context as? Activity)?.window
    // Where the window is wide, the blue starts below those words, or an article stands beside it on paper.
    val light = !colors.isDark && (gone || isCard || LocalConfiguration.current.screenWidthDp >= 600)
    if (window != null && !covered) {
        SideEffect { WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = light }
        DisposableEffect(window, colors.isDark) { onDispose { WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = !colors.isDark } }
    }
}

/** How much taller the top grows with very large letters. It depends on their size alone, so that the three pages stay alike. */
private fun growth(scale: Float) = when { scale <= 1.3f -> 1f; scale <= 1.6f -> 1.15f; scale <= 2f -> 1.3f; else -> 1.5f }

/**
 * The top that 「今天」, 「书架」 and 「复盘」 share: the title with its buttons, [content] in the height that is left, and the
 * long white box [bar] at the lower edge, which so never moves between the pages. A wide window has the title above a card.
 */
@Composable
fun BlueTop(
    title: String, buttons: @Composable RowScope.() -> Unit, texture: (DrawScope.(isCard: Boolean, top: Float) -> Unit)? = null,
    /** What makes the whole blue one button. */ open: (() -> Unit)? = null, openName: String = "",
    bar: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit,
) = BoxWithConstraints(Modifier.fillMaxWidth()) {
    val colors = Spark.colors
    val room = LocalTop.current
    // Beside a column, or on half of a screen that folds, the card stands as it does on the whole screen.
    val isCard = maxWidth >= 600.dp || room.isCard
    val status = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val grown = growth(LocalDensity.current.fontScale)
    // The design starts the title 54 below the edge, also where the status bar ends sooner.
    val top = maxOf(status + 8.dp, 54.dp)

    @Composable
    fun Heading(color: Color) = Row(Modifier.fillMaxWidth().heightIn(min = 51.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, color, style = Spark.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Buttons(buttons)
        room.button?.let { Buttons { it() } }
    }

    @Composable
    fun Face(modifier: Modifier, inset: Dp, above: Dp, heading: Boolean) = Box(modifier) {
        if (!colors.isDark) {
            Box(Modifier.matchParentSize().background(colors.accent))
            if (texture != null) Canvas(Modifier.matchParentSize().clipToBounds().clearAndSetSemantics {}) { texture(isCard, above.toPx()) }
        }
        if (open != null) Box(Modifier.matchParentSize().clickable(onClickLabel = openName, role = Role.Button, onClick = open).semantics { this.heading() })
        Column(Modifier.matchParentSize().padding(start = inset, end = inset, top = above, bottom = Blue.FOOT.dp)) {
            if (heading) Heading(onBlue)
            Column(Modifier.weight(1f).fillMaxWidth().clipToBounds(), content = content)
            if (bar != null) bar() else Spacer(Modifier.height(Blue.BAR.dp))
        }
    }

    if (!isCard) Face(Modifier.fillMaxWidth().height((Blue.PHONE * grown).dp), Blue.MARGIN.dp, top, true)
    else Column(Modifier.align(Alignment.TopCenter).widthIn(max = Blue.widest).fillMaxWidth().padding(top = status + 12.dp, start = Blue.MARGIN.dp, end = Blue.MARGIN.dp, bottom = 8.dp)) {
        Box(Modifier.padding(bottom = 12.dp)) { Heading(colors.ink) }
        // The dark wash belongs to the whole page, so its content uses the title's margin.
        val inset = if (colors.isDark) 0.dp else 22.dp
        Face(Modifier.fillMaxWidth().height((Blue.CARD * grown).dp).clip(RoundedCornerShape(26.dp)), inset, 20.dp, false)
    }
}

/** Five wide rings around a point below the buttons, fainter outwards, for 「今天」. */
fun DrawScope.rings(isCard: Boolean, top: Float) {
    val centre = Offset(size.width - 95.dp.toPx(), if (isCard) 143.dp.toPx() else top + 89.dp.toPx())
    listOf(15.75f to 0.40f, 45f to 0.33f, 74.25f to 0.27f, 103.5f to 0.20f, 127f to 0.14f).forEach { (radius, strength) ->
        drawCircle(Color.White.copy(alpha = strength * 0.3f), radius.dp.toPx(), centre, style = Stroke(12.4.dp.toPx()))
    }
}

/** Three bands that hang from the upper edge at the right, for 「书架」. */
fun DrawScope.drapes(isCard: Boolean, top: Float) {
    val paint = Brush.verticalGradient(listOf(Color.White.copy(alpha = 0.13f), Color.White.copy(alpha = 0f)), startY = -12.dp.toPx(), endY = 220.dp.toPx())
    // How far left of the right edge, how wide, and where each ends.
    listOf(Triple(168, 30, 128), Triple(122, 50, 228), Triple(58, 34, 168)).forEach { (right, width, foot) ->
        drawRoundRect(paint, Offset(size.width - right.dp.toPx(), -20.dp.toPx()), Size(width.dp.toPx(), (foot + 20).dp.toPx()), CornerRadius(10.dp.toPx()))
    }
}

/** Fine pale threads of one bundle, from the lower left to the upper right, for 「复盘」. They are quiet where the words stand. */
fun DrawScope.silk(isCard: Boolean, top: Float) {
    val width = size.width
    val height = size.height
    val rise = atan2(height * 0.62f, width)
    val length = hypot(width, height) * 1.12f
    val thread = Color(0xFFA9C4F5)
    // Thinner towards the words, which stand in an oval at the upper left.
    val centre = if (isCard) Offset(minOf(230.dp.toPx(), width * 0.4f), 62.dp.toPx()) else Offset(130.dp.toPx(), 165.dp.toPx())
    val radius = if (isCard) minOf(330.dp.toPx(), width * 0.62f) else 200.dp.toPx()
    val quiet = Brush.radialGradient(0f to thread.copy(alpha = 0.23f), 0.6f to thread.copy(alpha = 0.29f), 1f to thread, center = centre, radius = radius)
    for (index in 0 until 46) {
        val u = index / 45f * 2 - 1
        val path = Path()
        for (step in 0..64) {
            val t = step / 64f
            val angle = rise + 0.16f * sin(t * 3.1f)
            val wide = (9.dp.toPx() + height * 0.62f * t.pow(1.35f)) * (u + 0.34f * sin(t * 5.4f + u * 2.6f))
            val x = -26.dp.toPx() + cos(angle) * length * t - sin(angle) * wide
            val y = height + 14.dp.toPx() - sin(angle) * length * t - cos(angle) * wide
            if (step == 0) path.moveTo(x, y) else path.lineTo(x, y)
        }
        drawPath(path, quiet, alpha = 0.2f + 0.46f * abs(sin(index * 0.33f + 0.4f)), style = Stroke(1.dp.toPx()))
    }
}

/** A button that is always there, on the blue: a little lighter than it. It is opaque by day, so that the bands pass behind. */
@Composable
fun BlueTile(title: String, icon: Int, words: String, modifier: Modifier, run: () -> Unit) {
    val colors = Spark.colors
    val ground = if (colors.isDark) Color.White.copy(alpha = 0.12f) else lerp(colors.accent, Color.White, 0.17f)
    Row(modifier.clip(RoundedCornerShape(16.dp)).background(ground).clickable(role = Role.Button, onClick = run).heightIn(min = 50.dp).padding(horizontal = 14.dp),
        Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Icon(painterResource(icon), null, Modifier.size(21.dp), if (colors.isDark) colors.accent else Color.White)
        Text(title, Modifier.weight(1f), onBlue, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (words.isNotEmpty()) Text(words, color = onBlueFaint, style = Spark.status, maxLines = 1)
    }
}

/** A button under the categories of the shelf, on the ground of the cards there. Without a network the icon turns grey. */
@Composable
fun PaperTile(title: String, icon: Int, words: String, modifier: Modifier, isOffline: Boolean = false, run: () -> Unit) {
    val colors = Spark.colors
    Row(modifier.clip(RoundedCornerShape(16.dp)).background(colors.soft).clickable(role = Role.Button, onClick = run).heightIn(min = 50.dp).padding(horizontal = 14.dp),
        Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Icon(painterResource(icon), null, Modifier.size(21.dp), if (isOffline) colors.muted else colors.accent)
        Text(title, Modifier.weight(1f), style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (words.isNotEmpty()) Text(words, color = colors.muted, style = Spark.status, maxLines = 1)
    }
}

/** The long box of a page, which opens where the words are written. [send] is what stands at its end. */
@Composable
fun BlueField(words: String, icon: Int? = null, send: Boolean = false, run: () -> Unit) = Row(
    Modifier.fillMaxWidth().clip(CircleShape).background(blueField).clickable(role = Role.Button, onClick = run).heightIn(min = Blue.BAR.dp).padding(start = 17.dp, end = if (send) 7.dp else 16.dp),
    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    if (icon != null) Icon(painterResource(icon), null, Modifier.size(21.dp), Spark.colors.muted)
    Text(words, Modifier.weight(1f), Spark.colors.muted, style = Spark.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
    if (send) Box(Modifier.size(38.dp).background(Spark.colors.accent, CircleShape), Alignment.Center) {
        Icon(painterResource(R.drawable.send), null, Modifier.size(21.dp), if (Spark.colors.isDark) Spark.colors.paper else Spark.colors.soft)
    }
}

/** Light that falls from above on the middle of a blue card. None by night. */
fun DrawScope.topLight() {
    val radius = size.width * 1.3f
    if (radius <= 0f) return
    withTransform({ scale(1f, size.height * 1.1f / radius, Offset(size.width / 2, 0f)) }) {
        drawRect(Brush.radialGradient(0f to Color.White.copy(alpha = 0.24f), 0.55f to Color.White.copy(alpha = 0.08f), 1f to Color.Transparent, center = Offset(size.width / 2, 0f), radius = radius),
                 Offset(size.width / 2 - radius, 0f), Size(radius * 2, radius * 2))
    }
}
