package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.verticalScroll
import androidx.compose.ui.platform.testTag
import androidx.compose.runtime.*
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.Text
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.dp

internal val detailRailWidth
    @Composable get() = asideWidth(androidx.compose.ui.platform.LocalConfiguration.current.screenWidthDp.dp)
internal val LocalDetailFoot = staticCompositionLocalOf { 0.dp }

/** Leave the whole list reachable, including when the keyboard replaces the dock. */
@Composable
internal fun BrainDetail(
    place: Place, title: String, close: String, onClose: () -> Unit,
    action: (@Composable () -> Unit)? = null, rail: Boolean = false, enabled: Boolean = true,
    sidebar: (@Composable () -> Unit)? = null, toggle: (() -> Unit)? = null,
    content: @Composable ColumnScope.() -> Unit
) {
    if (!Spark.colors.isCloudPalette) return SheetFrame(title, close, onClose, action, content = content)
    val inset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val bottom = dockBottom(place.shape, true, inset)
    val fold = place.shape == Shape.OPEN
    val showSide = sidebar != null && fold && place.aside
    val hasRail = rail || showSide
    SheetFrame(title, close, onClose, action, edgeBottom = true, header = {
        if (fold) Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(start = 26.dp, end = 10.dp),
            verticalAlignment = Alignment.CenterVertically) {
            BrainBrand()
            Spacer(Modifier.weight(1f))
            PictureButton(R.drawable.search, "全库搜索", enabled, place::searchFromDetail)
            PictureButton(R.drawable.add, "新建或收录", enabled) {
                place.over?.let { place.over = Place.Over.DetailAdd(it) }
            }
            if (toggle != null || sidebar != null) {
                PictureButton(R.drawable.aside, if (hasRail) "收起右栏" else "显示右栏", enabled,
                    toggle ?: { place.aside = !place.aside })
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Row(Modifier.weight(1f).heightIn(min = 48.dp).padding(start = Blue.margin - 12.dp, end = Blue.margin),
                verticalAlignment = Alignment.CenterVertically) {
                if (close == "返回") BackButton(onClose) else PlainButton(close, run = onClose)
                Text(title, Modifier.weight(1f).padding(horizontal = 6.dp).semantics { heading() },
                    color = Spark.colors.accent, style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
                action?.invoke()
            }
            if (hasRail) {
                VerticalDivider(Modifier.height(48.dp), color = Spark.colors.rule)
                Spacer(Modifier.width(detailRailWidth))
            }
        }
    }) {
        val show = WindowInsets.ime.getBottom(LocalDensity.current) == 0
        Box(Modifier.weight(1f).fillMaxWidth()) {
            val breathingRoom = if (fold) 9.5.dp else 0.dp
            val foot = if (show) bottom + dockHeight(fold) + breathingRoom else 0.dp
            CompositionLocalProvider(LocalDetailFoot provides if (rail) foot else 0.dp) {
                Row(Modifier.fillMaxSize()) {
                    Column(Modifier.weight(1f).fillMaxHeight().padding(bottom = if (rail) 0.dp else foot), content = content)
                    if (showSide) {
                        VerticalDivider(Modifier.testTag("detail-divider"), color = Spark.colors.rule)
                        val scroll = place.detailRailScroll(title)
                        Column(Modifier.width(detailRailWidth).fillMaxHeight().testTag("detail-rail")
                            .verticalScroll(scroll).padding(horizontal = 16.dp).padding(bottom = railBottom())) {
                            sidebar?.invoke()
                        }
                    }
                }
            }
            if (show) {
                Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth()
                    .padding(end = if (hasRail) detailRailWidth else 0.dp), Alignment.Center) {
                    TabBar(place, Modifier.padding(start = 21.dp, end = 21.dp, bottom = bottom), enabled, place::switchDetail)
                }
            }
        }
    }
}

internal fun Place.Over.isPreference() = this == Place.Over.Style || this == Place.Over.Spending ||
    this is Place.Over.Assistant && then == null && back == null

@Composable
internal fun PreferencePage(
    place: Place, title: String, close: String, leave: () -> Unit,
    action: (@Composable () -> Unit)? = null, enabled: Boolean = true,
    content: @Composable ColumnScope.() -> Unit
) {
    if (place.tab != Place.Tab.MINE || place.over?.isPreference() != true)
        return Sheet(title, close, leave, action, content)
    val connection = session.openLibrary()
    BrainDetail(place, title, close, leave, action, enabled = enabled, sidebar = if (!enabled || connection == null) null else ({
        ShelfLinks(connection, place, navigate = { filter ->
            place.followPreference(Place.Tab.SHELF)
            place.open(filter)
        }) { destination ->
            place.followPreference(Place.Tab.REVIEW)
            place.look(destination)
        }
    })) { Page(content = content) }
}
