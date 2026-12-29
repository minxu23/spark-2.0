package dev.sparkcloud.spark2

import android.app.Activity
import androidx.compose.foundation.background
import androidx.compose.foundation.border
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
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontSynthesis
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.view.WindowCompat

/** The dimensions shared by 「今天」, 「书架」 and 「复盘」. */
object Blue {
    const val PHONE = 340
    const val WIDE_BODY = 244
    /** The field and the space between it and the list. */
    const val BAR = 52
    const val FOOT = 20
    const val MARGIN = 21
    val wide: Boolean @Composable get() = LocalTop.current.isCard || LocalConfiguration.current.screenWidthDp >= 600
    val margin: Dp @Composable get() = if (wide) 36.dp else MARGIN.dp
    /** How far down the colour reaches. */
    const val WASH = 640
    /** The widest a page gets: 660 between its margins. */
    val widest = 702.dp
    // Text above rounded surfaces starts slightly inside their outer tangent.
    val opticalInset = 6.dp

    @Composable
    fun titleTop(isWide: Boolean): Dp {
        val status = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
        return if (isWide) status + 12.dp else maxOf(status + 8.dp, 54.dp)
    }

    val cardInset = 14.dp
    val title = Spark.title.copy(fontWeight = FontWeight.SemiBold, fontSynthesis = FontSynthesis.None)
}

private val blueField: Color @Composable get() = if (Spark.colors.isDark) Spark.colors.bar else Spark.colors.soft

private fun wash(colors: SparkColors): Array<Pair<Float, Color>> {
    val stops = if (colors.isDark) listOf(0xFF2C4274, 0xFF283557, 0xFF232A3C)
                else listOf(0xFFDBE8FD, 0xFFEAF1FC, 0xFFF2F5FA)
    return arrayOf(0f to Color(stops[0]), 0.45f to Color(stops[1]), 0.75f to Color(stops[2]), 1f to colors.paper)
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
    fun Modifier.ground(from: Dp) = background(colors.paper).clipToBounds().drawBehind {
        if (rows.firstVisibleItemIndex > 0) return@drawBehind
        val top = -rows.firstVisibleItemScrollOffset - from.toPx()
        val height = Blue.WASH.dp.toPx()
        drawRect(Brush.verticalGradient(*wash(colors), startY = top, endY = top + height), Offset(0f, top), Size(size.width, height))
    }
    Box(Modifier.fillMaxSize().background(colors.paper).clipToBounds()) {
        Box(Modifier.fillMaxSize().drawBehind {
            val offset = if (rows.firstVisibleItemIndex > 0) return@drawBehind else rows.firstVisibleItemScrollOffset.toFloat()
            val height = Blue.WASH.dp.toPx()
            drawRect(Brush.verticalGradient(*wash(colors), startY = -offset, endY = height - offset), Offset(0f, -offset), Size(size.width, height))
        })
        content()
        if (gone) Column(Modifier.fillMaxWidth()) {
            // A touch on this row does not reach the row of the list that lies under it.
            Column(Modifier.fillMaxWidth().pointerInput(Unit) { detectTapGestures {} }) {
                Box(Modifier.fillMaxWidth().height(bar).ground(0.dp))
                // The large title of a wide window stands a little lower, as in [BlueTop].
                val lower = if (isCard) 12.dp else 0.dp
                Box(Modifier.fillMaxWidth().ground(bar).padding(top = lower), Alignment.TopCenter) {
                    Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().heightIn(min = 51.dp).padding(start = Blue.margin + Blue.opticalInset, end = Blue.margin),
                        Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Text(title, Modifier.weight(1f).semantics { heading() }, colors.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
                             style = if (isCard) Blue.title else Blue.title.copy(fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold))
                        Buttons(buttons)
                        room.button?.let { Buttons { it() } }
                    }
                }
            }
            if (!colors.isDark) Box(Modifier.fillMaxWidth().height(12.dp).background(Brush.verticalGradient(listOf(colors.paper, colors.paper.copy(alpha = 0f)))))
        } else if (passing) Box(Modifier.fillMaxWidth().height(bar).ground(0.dp))
    }
    // Words of the system must be read on the blue as well as on the page. A page over this one sets its own.
    val view = LocalView.current
    val window = (view.context as? Activity)?.window
    val light = !colors.isDark
    if (window != null && !covered) {
        SideEffect { WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = light }
        DisposableEffect(window, colors.isDark) { onDispose { WindowCompat.getInsetsController(window, view).isAppearanceLightStatusBars = !colors.isDark } }
    }
}

/** How much taller the top grows with very large letters. It depends on their size alone, so that the three pages stay alike. */
private fun growth(scale: Float) = when { scale <= 1.3f -> 1f; scale <= 1.6f -> 1.15f; scale <= 2f -> 1.3f; else -> 1.5f }

/** A shared header for the three main pages, on the page's continuous wash. */
@Composable
fun BlueTop(
    title: String, buttons: @Composable RowScope.() -> Unit,
    open: (() -> Unit)? = null, openName: String = "",
    hasTiles: Boolean = false, bar: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit,
) = BoxWithConstraints(Modifier.fillMaxWidth()) {
    val room = LocalTop.current
    val isWide = maxWidth >= 600.dp || room.isCard
    val grown = growth(LocalDensity.current.fontScale)
    val top = Blue.titleTop(isWide)
    val height = if (isWide) top + 63.dp + (Blue.WIDE_BODY * grown).dp else (Blue.PHONE * grown).dp
    Column(Modifier.align(Alignment.TopCenter).widthIn(max = Blue.widest).fillMaxWidth().height(height)
        .padding(start = Blue.margin, end = Blue.margin, top = top, bottom = Blue.FOOT.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 51.dp).padding(start = Blue.opticalInset), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f).semantics { heading() }, Spark.colors.ink, style = Blue.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Buttons(buttons)
            room.button?.let { Buttons { it() } }
        }
        Column(Modifier.weight(1f).fillMaxWidth().padding(start = if (hasTiles) 0.dp else Blue.opticalInset, top = if (isWide) 30.dp else 4.dp).clipToBounds()
            .then(if (open == null) Modifier else Modifier.clickable(onClickLabel = openName, role = Role.Button, onClick = open)), content = content)
        if (bar != null) bar() else Spacer(Modifier.height(Blue.BAR.dp))
    }
}

/** A button under the categories of the shelf, on the ground of the cards there. Without a network the icon turns grey. */
@Composable
fun PaperTile(title: String, icon: Int, words: String, modifier: Modifier, isOffline: Boolean = false, run: () -> Unit) {
    val colors = Spark.colors
    Row(modifier.clip(RoundedCornerShape(16.dp)).background(colors.soft).clickable(role = Role.Button, onClick = run).heightIn(min = 50.dp).padding(horizontal = Blue.cardInset),
        Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Icon(painterResource(icon), null, Modifier.size(21.dp), if (isOffline) colors.muted else colors.accent)
        Text(title, Modifier.weight(1f), style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (words.isNotEmpty()) Text(words, color = colors.muted, style = Spark.status, maxLines = 1)
    }
}

/** The long box of a page, which opens where the words are written. [send] is what stands at its end. */
@Composable
fun BlueField(words: String, icon: Int? = null, send: Boolean = false, run: () -> Unit) = Row(
    Modifier.fillMaxWidth().clip(CircleShape).background(blueField).border(1.dp, Spark.colors.rule, CircleShape).clickable(role = Role.Button, onClick = run).heightIn(min = Blue.BAR.dp).padding(start = 16.dp, end = if (send) 7.dp else 16.dp),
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
