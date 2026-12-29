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
import androidx.compose.ui.platform.testTag
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.compositionLocalOf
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
        val base = if (isWide) status + 12.dp else maxOf(status + 8.dp, 54.dp)
        return base + if (Spark.colors.isCloudPalette) 12.dp else 0.dp
    }

    val cardInset = 14.dp
    private val originalTitle = Spark.title.copy(fontWeight = FontWeight.SemiBold, fontSynthesis = FontSynthesis.None)
    val title @Composable get() = if (Spark.colors.isCloudPalette) originalTitle.copy(fontSize = 28.sp, lineHeight = 38.sp) else originalTitle
}

private val blueField: Color @Composable get() = if (Spark.colors.isDark) Spark.colors.bar else Spark.colors.soft

private fun wash(colors: SparkColors): Array<Pair<Float, Color>> {
    val stops = when {
        colors.isCloudPalette && colors.isDark -> listOf(0xFF2C4274, 0xFF222D47, 0xFF1B202E)
        colors.isCloudPalette -> listOf(0xFFDBE8FD, 0xFFE4ECF9, 0xFFE8EEF6)
        colors.isDark -> listOf(0xFF2C4274, 0xFF283557, 0xFF232A3C)
        else -> listOf(0xFFDBE8FD, 0xFFEAF1FC, 0xFFF2F5FA)
    }
    return arrayOf(0f to Color(stops[0]), 0.45f to Color(stops[1]), 0.75f to Color(stops[2]), 1f to colors.paper)
}

// Height already reserved outside the list, including status bars and scaled text.
internal val LocalPinnedHeader = compositionLocalOf { 0.dp }
private fun pinnedGap(isWide: Boolean) = if (isWide) 6.dp else 4.dp

/** LazyListState reports the offset within a row. Keep the measured starts of
 * just the rows under the wash so it scrolls continuously past the first row.
 * The cache lives with the list, including while another tab is open. */
class WashOffsets {
    private val starts = mutableListOf(0)

    fun pixels(rows: LazyListState, height: Float): Float {
        val first = rows.firstVisibleItemIndex
        val start = starts.getOrNull(first) ?: return height
        val offset = start + rows.firstVisibleItemScrollOffset
        for (item in rows.layoutInfo.visibleItemsInfo) {
            val next = offset + item.offset + item.size
            if (next >= height) {
                while (starts.size > item.index + 1) starts.removeAt(starts.lastIndex)
                break
            }
            if (item.index + 1 == starts.size) starts.add(next)
            else if (item.index + 1 < starts.size) starts[item.index + 1] = next
        }
        return offset.toFloat()
    }
}

@Composable
fun BluePage(
    rows: LazyListState, covered: Boolean, title: String, buttons: @Composable RowScope.() -> Unit, modifier: Modifier = Modifier,
    washOffsets: WashOffsets = remember(rows) { WashOffsets() },
    content: @Composable BoxScope.() -> Unit,
) = BoxWithConstraints(modifier.fillMaxSize()) {
    val colors = Spark.colors.overview
    val density = LocalDensity.current
    val bar = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
    val room = LocalTop.current
    val isWide = maxWidth >= 600.dp || room.isCard
    val pageHeight = maxHeight
    val pinned = colors.isCloudPalette
    val fixedLarge = !colors.isCloudPalette && isWide
    val titleTop = Blue.titleTop(isWide)
    val threshold = when {
        fixedLarge -> 0.dp
        else -> headerHeight(isWide, titleTop, density.fontScale) - bar - 4.dp
    }
    val thresholdPx = maxOf(1f, with(density) { threshold.toPx() })
    val passing by remember(rows) { derivedStateOf { rows.firstVisibleItemIndex > 0 || rows.firstVisibleItemScrollOffset > 1 } }
    val showTools by remember(rows, thresholdPx) {
        derivedStateOf {
            rows.firstVisibleItemIndex > 0 || rows.firstVisibleItemScrollOffset > thresholdPx
        }
    }
    // What stands at [from] below the upper edge of the screen. By night the colour there may not have left yet.
    fun Modifier.ground(from: Dp) = background(colors.paper).clipToBounds().drawBehind {
        val height = Blue.WASH.dp.toPx()
        if (rows.firstVisibleItemIndex > 0) return@drawBehind
        val offset = rows.firstVisibleItemScrollOffset.toFloat()
        val top = -offset - from.toPx()
        if (top + height <= 0f) return@drawBehind
        drawRect(Brush.verticalGradient(*wash(colors), startY = top, endY = top + height), Offset(0f, top), Size(size.width, height))
    }
    val backdrop = if (pinned) Modifier.background(colors.paper).clipToBounds() else Modifier.ground(0.dp)
    Box(Modifier.fillMaxSize().then(backdrop)) {
        if (pinned) OverviewColors {
            // One full-height layer behind both the title and the list. Only its
            // translation changes, even in a window shorter than the gradient.
            val brush = remember(colors) { Brush.verticalGradient(*wash(colors)) }
            Box(Modifier.fillMaxWidth().wrapContentHeight(Alignment.Top, unbounded = true)
                .height(Blue.WASH.dp)
                .graphicsLayer { translationY = -washOffsets.pixels(rows, size.height) }
                .testTag("overview-wash")
                .background(brush))
            Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                Box(Modifier.widthIn(max = Blue.widest).fillMaxWidth()
                    .padding(start = Blue.margin, end = Blue.margin, top = titleTop, bottom = pinnedGap(isWide))) {
                    OverviewTitle(title, buttons)
                }
                BoxWithConstraints(Modifier.weight(1f).fillMaxWidth().clipToBounds()) {
                    CompositionLocalProvider(LocalPinnedHeader provides (pageHeight - maxHeight)) { content() }
                }
            }
        } else Box(Modifier.fillMaxSize(), content = content)
        if (!pinned && showTools) Column(Modifier.fillMaxWidth()) {
            Column(Modifier.fillMaxWidth().pointerInput(Unit) { detectTapGestures {} }) {
                Box(Modifier.fillMaxWidth().height(bar).ground(0.dp))
                // The large title of a wide window stands a little lower, as in [BlueTop].
                val lower = if (fixedLarge) 12.dp else 0.dp
                Box(Modifier.fillMaxWidth().ground(bar).padding(top = lower), Alignment.TopCenter) {
                    Row(Modifier.testTag("compact-title-bar").widthIn(max = Blue.widest).fillMaxWidth().heightIn(min = 51.dp).padding(start = Blue.margin + Blue.opticalInset, end = Blue.margin),
                        Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Text(title, Modifier.weight(1f).semantics { heading() }, colors.ink, maxLines = 1, overflow = TextOverflow.Ellipsis,
                             style = if (fixedLarge) Blue.title else Blue.title.copy(fontSize = 18.sp, lineHeight = 24.sp, fontWeight = FontWeight.SemiBold))
                        Buttons(buttons)
                        room.button?.let { Buttons { it() } }
                    }
                }
            }
            if (!colors.isDark) Box(Modifier.fillMaxWidth().height(12.dp).background(Brush.verticalGradient(listOf(colors.paper, colors.paper.copy(alpha = 0f)))))
        } else if (!pinned && passing) Box(Modifier.fillMaxWidth().height(bar).ground(0.dp))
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

private fun headerHeight(isWide: Boolean, top: Dp, fontScale: Float): Dp {
    val grown = growth(fontScale)
    if (isWide) return top + 63.dp + (Blue.WIDE_BODY * grown).dp
    // Keep the space for the shelf summary and tiles when the title moves down.
    return (Blue.PHONE * grown).dp + (top - 54.dp)
}

@Composable
private fun OverviewTitle(title: String, buttons: @Composable RowScope.() -> Unit) {
    val room = LocalTop.current
    Row(Modifier.fillMaxWidth().heightIn(min = 51.dp).padding(start = Blue.opticalInset), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, Spark.colors.ink, style = Blue.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Buttons(buttons)
        room.button?.let { Buttons { it() } }
    }
}

/** A shared header for the three main pages, on the page's continuous wash. */
@Composable
fun BlueTop(
    title: String, buttons: @Composable RowScope.() -> Unit,
    open: (() -> Unit)? = null, openName: String = "",
    tileSummary: (@Composable () -> Unit)? = null, bar: (@Composable () -> Unit)? = null, content: @Composable ColumnScope.() -> Unit,
) = BoxWithConstraints(Modifier.fillMaxWidth()) {
    val room = LocalTop.current
    val isWide = maxWidth >= 600.dp || room.isCard
    val top = Blue.titleTop(isWide)
    val reserved = LocalPinnedHeader.current
    val height = (headerHeight(isWide, top, LocalDensity.current.fontScale) - reserved).coerceAtLeast(0.dp)
    Column(Modifier.align(Alignment.TopCenter).widthIn(max = Blue.widest).fillMaxWidth().height(height)
        .padding(start = Blue.margin, end = Blue.margin, top = if (reserved == 0.dp) top else 0.dp, bottom = Blue.FOOT.dp)) {
        if (reserved == 0.dp) OverviewTitle(title, buttons)
        val taken = if (reserved > 0.dp) pinnedGap(isWide) else 0.dp
        val gap = (if (isWide) 30.dp else 4.dp) - taken
        val inset = if (tileSummary == null) Modifier.padding(start = Blue.opticalInset, top = gap) else Modifier
        Column(Modifier.weight(1f).fillMaxWidth().then(inset).clipToBounds()
            .then(if (open == null) Modifier else Modifier.clickable(onClickLabel = openName, role = Role.Button, onClick = open))) {
            if (tileSummary != null) {
                // Leave extra room below the stats without moving the search field.
                val extra = if (Spark.colors.isCloudPalette) 8.dp else 0.dp
                val space = gap + 30.dp + if (isWide) 0.dp else extra
                Box(Modifier.fillMaxWidth().heightIn(min = space).padding(start = Blue.opticalInset, bottom = extra + taken),
                    Alignment.CenterStart) { tileSummary() }
            }
            content()
        }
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
