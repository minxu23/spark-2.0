package dev.sparkcloud.spark2

import androidx.compose.animation.core.Animatable
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.semantics.contentDescription
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.getValue
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalAccessibilityManager
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch

/** The name of a main page, which stays where it is, with what can be done from there. */
@Composable
fun MainTop(title: String, buttons: (@Composable () -> Unit)? = null) =
    Row(topOfPage().padding(start = 21.dp, end = 21.dp, top = 8.dp).heightIn(min = 52.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, style = Spark.title, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (buttons != null) Buttons { buttons() }
        LocalTop.current.button?.let { Buttons { it() } }
    }

/** The room at the top, which on the inner screen of a phone that folds goes on over the column beside the page. */
@Composable
private fun topOfPage() = LocalTop.current.more.let { more -> if (more > 0.dp) Modifier.reaching(more) else Modifier.widthIn(max = 708.dp) }.fillMaxWidth()

/** One of the pages that stand beside each other. */
class Sibling(val title: String, val isOpen: Boolean, val open: () -> Unit)

/** The top of a page behind a main one. Its siblings stand in a row, and a page without any has its title in the middle. */
@Composable
fun SubTop(title: String, back: () -> Unit, siblings: List<Sibling> = emptyList(), end: (@Composable () -> Unit)? = null) {
    if (siblings.size < 2) return Box(topOfPage()) {
        val more = LocalTop.current.button
        Top(title, { Buttons { BackButton(back) } }, if (end == null && more == null) null else ({ Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) { end?.let { Buttons { it() } }; more?.let { Buttons { it() } } } }))
    }
    Row(topOfPage().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
        Buttons { BackButton(back) }
        val selected = siblings.indexOfFirst { it.isOpen }.coerceAtLeast(0)
        val firstIndex = (selected - 1).coerceAtLeast(0)
        val rows = rememberLazyListState(firstIndex)
        // With large letters the open one may reach beyond the end.
        val edge = with(LocalDensity.current) { 18.dp.roundToPx() }
        LaunchedEffect(rows, selected) {
            if (rows.layoutInfo.visibleItemsInfo.none { it.index == selected })
                rows.scrollToItem(firstIndex)
            val shown = snapshotFlow { rows.layoutInfo }.first { it.visibleItemsInfo.isNotEmpty() }
            val open = shown.visibleItemsInfo.firstOrNull { siblings.getOrNull(it.index)?.isOpen == true } ?: return@LaunchedEffect
            // Its beginning is worth more than its end.
            val more = minOf(open.offset + open.size - (shown.viewportEndOffset - edge), open.offset - (shown.viewportStartOffset + edge))
            if (more > 0) rows.scrollBy(more.toFloat())
        }
        LazyRow(Modifier.weight(1f).testTag("sibling-tabs").selectableGroup().faded(), rows, PaddingValues(horizontal = 18.dp), horizontalArrangement = Arrangement.spacedBy(2.dp), verticalAlignment = Alignment.CenterVertically) {
            itemsIndexed(siblings, { _, one -> one.title }) { _, one ->
                Box(Modifier.heightIn(min = 48.dp).selectable(one.isOpen, role = Role.Tab, onClick = one.open), Alignment.Center) {
                    Text(one.title, Modifier.clip(CircleShape).background(if (one.isOpen) Spark.colors.chosen else Color.Transparent).padding(horizontal = 12.dp, vertical = 7.dp),
                         if (one.isOpen) Spark.colors.accent else Spark.colors.muted, fontSize = 15.5.sp, lineHeight = 22.sp, fontWeight = if (one.isOpen) FontWeight.Medium else FontWeight.Normal)
                }
            }
        }
        if (end != null) Buttons { end() }
        LocalTop.current.button?.let { Box(Modifier.padding(start = 10.dp)) { Buttons { it() } } }
    }
}

/** Both ends of a row become clear, so that nothing is cut off in the middle of a word. */
private fun Modifier.faded() = graphicsLayer(compositingStrategy = CompositingStrategy.Offscreen).drawWithContent {
    drawContent()
    val edge = 18.dp.toPx() / size.width
    drawRect(Brush.horizontalGradient(0f to Color.Transparent, edge to Color.Black, 1 - edge to Color.Black, 1f to Color.Transparent), blendMode = BlendMode.DstIn)
}

/** Whether a judgement waits to be looked at again. */
@Composable
fun hasDueReview(): Boolean {
    val research = research
    RefreshResearch(research)
    return research?.state?.collectAsStateWithLifecycle()?.value?.reviews?.isNotEmpty() == true
}

/** The dot on the tab of 复盘. */
@Composable
fun DueDot(modifier: Modifier) = Box(modifier.size(7.dp).background(Spark.colors.warm, CircleShape).semantics { contentDescription = "有到期的复核" })

internal fun dockBottom(shape: Shape, cloud: Boolean, system: androidx.compose.ui.unit.Dp) =
    maxOf(system, if (cloud && shape == Shape.OPEN) 19.5.dp else 12.dp)

internal fun dockHeight(fold: Boolean) = if (fold) 57.dp else 62.dp

/** The four main pages, over the end of the list. */
@Composable
fun TabBar(place: Place, modifier: Modifier, enabled: Boolean = true, choose: (Place.Tab) -> Unit = place::choose) {
    val isDue = hasDueReview()
    val fold = Spark.colors.isCloudPalette && place.shape == Shape.OPEN
    val width = when { fold -> 294.dp; Spark.colors.isCloudPalette -> 520.dp; else -> 460.dp }
    Row(modifier.widthIn(max = width).fillMaxWidth().testTag("main-dock").floating(9.dp)
            .pointerInput(Unit) { detectTapGestures {} }.heightIn(min = dockHeight(fold)).padding(4.dp).selectableGroup()) {
        // Large letters would push each other out. The picture and the place say the same.
        val small = LocalDensity.current.fontScale.coerceAtMost(1.3f) / LocalDensity.current.fontScale
        val labelSize = if (Spark.colors.isCloudPalette) 10.sp else 10.5.sp
        Place.Tab.entries.forEach { tab ->
            val on = place.tab == tab
            Column(Modifier.weight(1f).clip(CircleShape).background(if (on) Spark.colors.chosen else Color.Transparent)
                       .selectable(on, enabled = enabled, role = Role.Tab) { choose(tab) }.heightIn(min = dockHeight(fold) - 8.dp), Arrangement.spacedBy(2.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
                val color = if (on) Spark.colors.accent else Spark.colors.ink
                Box {
                    Icon(painterResource(if (on) tab.chosen else tab.icon), null, Modifier.size(24.dp), color)
                    if (isDue && tab == Place.Tab.REVIEW) DueDot(Modifier.align(Alignment.TopEnd).offset(x = 5.dp, y = 1.dp))
                }
                Text(tab.title, color = color, fontSize = labelSize * small, lineHeight = 13.sp * small, fontWeight = if (on) FontWeight.Medium else FontWeight.Normal, maxLines = 1)
            }
        }
    }
}

/** Something that was done a moment ago, and the way back. */
class Undo(val words: String, /** Null when there is nothing to take back. */ val run: (() -> Unit)?)

@Composable
fun UndoCapsule(undo: Undo, modifier: Modifier, close: () -> Unit) {
    val access = LocalAccessibilityManager.current
    LaunchedEffect(undo) {
        delay(access?.calculateRecommendedTimeoutMillis(5_000, containsText = true, containsControls = true) ?: 5_000)
        close()
    }
    UndoBar(undo, modifier, close)
}

@Composable
internal fun UndoBar(undo: Undo, modifier: Modifier, close: () -> Unit = {}) {
    Row(modifier.floating(9.dp)
            // A finger beside the words must not reach the article below.
            .pointerInput(Unit) { detectTapGestures {} }.semantics { liveRegion = LiveRegionMode.Polite }.padding(start = 20.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(undo.words, Modifier.weight(1f, fill = false).padding(vertical = 10.dp), style = Spark.note)
        if (undo.run == null) Box(Modifier.size(20.dp)) else Box(Modifier.clip(CircleShape).clickable(role = Role.Button) { close(); undo.run() }.heightIn(min = 48.dp).padding(horizontal = 20.dp), Alignment.Center) {
            Text("撤销", color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium)
        }
    }
}

/** What stands below a row that is moved aside. */
class Swipe(val title: String, val isGrave: Boolean = false, val run: () -> Unit)

private val WIDTH = 76.dp

/** A row that moves aside under the finger. The menu of a long press offers the same, also to a screen reader. */
@Composable
fun Swiped(place: Place, key: Any, start: List<Swipe>, end: List<Swipe>, content: @Composable () -> Unit) {
    if (start.isEmpty() && end.isEmpty()) return content()
    val scope = rememberCoroutineScope()
    val shift = remember(key) { Animatable(0f) }
    val width = with(LocalDensity.current) { WIDTH.toPx() }
    val fast = with(LocalDensity.current) { 400.dp.toPx() }
    // Only one row at a time.
    LaunchedEffect(key, place.swiped) { if (place.swiped != key && shift.value != 0f) shift.animateTo(0f) }
    fun close() {
        if (place.swiped == key) place.swiped = null
        scope.launch { shift.animateTo(0f) }
    }
    Box(Modifier.fillMaxWidth().draggable(rememberDraggableState { by ->
        scope.launch { shift.snapTo((shift.value + by).coerceIn(-width * end.size, width * start.size)) }
    }, Orientation.Horizontal, onDragStarted = { place.swiped = key }, onDragStopped = { speed ->
        val now = shift.value
        val room = if (now > 0) width * start.size else width * end.size
        val opens = if (abs(speed) > fast) speed > 0 == now > 0 else abs(now) > room / 2
        if (opens && now != 0f) shift.animateTo(if (now > 0) room else -room) else close()
    })) {
        if (shift.value != 0f) Row(Modifier.matchParentSize().clearAndSetSemantics {}, if (shift.value > 0) Arrangement.Start else Arrangement.End) {
            (if (shift.value > 0) start else end).forEachIndexed { index, one ->
                Box(Modifier.width(WIDTH).fillMaxHeight().background(if (one.isGrave) Spark.colors.grave else if (index == 0) Spark.colors.swipe else Spark.colors.beside).clickable { close(); one.run() }, Alignment.Center) {
                    Text(one.title, color = Color.White, style = Spark.status, fontWeight = FontWeight.Medium)
                }
            }
        }
        // Paper only while it moves, so that the wash of a page shows through a row at rest.
        Box(Modifier.offset { IntOffset(shift.value.roundToInt(), 0) }.then(if (shift.value == 0f) Modifier else Modifier.background(Spark.colors.paper))) {
            content()
            // The first touch only brings the row back.
            if (shift.value != 0f && !shift.isRunning && place.swiped == key) Box(Modifier.matchParentSize().clickable(remember { MutableInteractionSource() }, null, onClick = ::close))
        }
    }
}
