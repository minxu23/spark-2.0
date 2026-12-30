package dev.sparkcloud.spark2

import androidx.activity.compose.LocalActivity
import kotlinx.coroutines.launch
import dev.sparkcloud.spark2.core.ShelfItem
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListLayoutInfo
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.window.layout.FoldingFeature
import androidx.window.layout.WindowInfoTracker
import androidx.window.layout.WindowMetricsCalculator
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ShelfFilter

/** What there is room for. */
enum class Shape {
    PHONE,
    /** The inner screen of a phone that folds: one page with a column at its right. */
    OPEN,
    /** The same, half folded and held like a book. */
    BOOK,
    /** The same, half folded and standing on a table. */
    TABLE,
    /** A tablet: the tabs at the side, and from 840 on the list beside the article. */
    WIDE;

    val isInner get() = this == OPEN || this == BOOK || this == TABLE
    val isHalf get() = this == BOOK || this == TABLE
}

/** Where the screen folds. */
data class Crease(val isUpright: Boolean, val isHalf: Boolean, /** As a part of the width, or of the height. */ val at: Float)

/** Such a screen is nearly square, and no tablet is. The system tells of a crease only a moment after the start. */
internal fun shape(width: Dp, height: Dp, crease: Crease?): Shape = when {
    width < 600.dp -> Shape.PHONE
    crease == null && maxOf(width, height) / minOf(width, height) >= 1.3f -> Shape.WIDE
    crease?.isHalf != true -> Shape.OPEN
    crease.isUpright -> Shape.BOOK
    else -> Shape.TABLE
}

@Composable
internal fun crease(): Crease? {
    val activity = LocalActivity.current ?: return null
    return produceState<Crease?>(null, activity) {
        WindowInfoTracker.getOrCreate(activity).windowLayoutInfo(activity).collect { info ->
            value = info.displayFeatures.filterIsInstance<FoldingFeature>().firstOrNull()?.let {
                val window = WindowMetricsCalculator.getOrCreate().computeCurrentWindowMetrics(activity).bounds
                val isUpright = it.orientation == FoldingFeature.Orientation.VERTICAL
                val at = if (isUpright) it.bounds.exactCenterX() / window.width().coerceAtLeast(1) else it.bounds.exactCenterY() / window.height().coerceAtLeast(1)
                Crease(isUpright, it.state == FoldingFeature.State.HALF_OPENED, at.coerceIn(0.3f, 0.7f))
            }
        }
    }.value
}

/** Nothing to read stands so near to the crease. */
internal val GAP = 40.dp

/** The crease of a half folded screen, as it looks in a book. */
@Composable
internal fun CreaseLine(isUpright: Boolean) {
    val dark = if (Spark.colors.isDark) Color.Black.copy(alpha = 0.3f) else Color(0x12292A28)
    val shades = listOf(Color.Transparent, dark, Color.Transparent)
    Box(if (isUpright) Modifier.width(GAP).fillMaxHeight().background(Brush.horizontalGradient(shades)) else Modifier.height(GAP).fillMaxWidth().background(Brush.verticalGradient(shades)))
}

/** What the top of a page may use beyond its own column, and the button for the column beside it. */
class TopRoom(val more: Dp, val button: (@Composable () -> Unit)?, /** The blue top is a card, also where its page is narrow. */ val isCard: Boolean = false)

val LocalTop = staticCompositionLocalOf { TopRoom(0.dp, null) }

/** Reaches over the column beside the page, so that the buttons stand at the edge of the screen. */
internal fun Modifier.reaching(more: Dp) = if (more <= 0.dp) this else layout { it, room ->
    val shown = it.measure(room.copy(minWidth = 0, maxWidth = room.maxWidth + more.roundToPx()))
    layout(room.maxWidth, shown.height) { shown.place(0, 0) }
}

/** How wide the column beside a page is. */
internal fun asideWidth(whole: Dp) = if (whole < 800.dp) 232.dp else 248.dp

/** Only pages that can display the navigation rail reserve its column. */
internal fun Place.canShowOverviewRail(connection: Connection): Boolean {
    find?.let { return !searchingDetail && !it.filtering && !it.focused && !it.isForTopics }
    if (tab == Place.Tab.MINE) return true
    val page = look
    if (page != null) return page.projectKey() != null || page == Side.Projects || page == Side.Notes || page == Side.RecentReads || page == Side.Reports || page == Side.Topics
    // Exactly one contextual rail. The generic shelf returns on the article list.
    if (tab == Place.Tab.SHELF && connection.isLocal && part == ShelfFilter(category = "信息") &&
        picks["info.mode"] != "articles" && focusKey == null) return false
    return tab != Place.Tab.SHELF || !connection.isLocal || part?.mediaDirectory == null
}

internal fun Place.browseRailVisible(connection: Connection): Boolean {
    if (shape != Shape.OPEN || !aside || !connection.isLocal || tab != Place.Tab.SHELF ||
        find != null || look != null || focusKey != null) return false
    if (part == ShelfFilter(category = "信息")) return picks["info.mode"] != "articles"
    val category = part?.mediaDirectory ?: return false
    if (gathering != null) return track == null && !gathered[category].isNullOrEmpty()
    return !gathered[category].isNullOrEmpty() && listOf("media.collection", "media.featured", "media.archive", "media.directory").none { picks[it] == category }
}

internal fun Place.overviewRailWidth(connection: Connection, whole: Dp): Dp =
    if (shape == Shape.OPEN && aside && canShowOverviewRail(connection)) asideWidth(whole) else 0.dp

/** How far down the buttons at the top reach. */
private val TOP = 64.dp

/** A page with what is recommended and the categories beside it, on the inner screen of a phone that folds. */
@Composable
internal fun Beside(connection: Connection, place: Place, isShelf: Boolean, page: @Composable () -> Unit) =
    BrainWindow(connection, place) { PaneColumns(connection, place, isShelf, page) }

@Composable
private fun PaneColumns(connection: Connection, place: Place, isShelf: Boolean, page: @Composable () -> Unit) {
    val shape = place.shape
    if (!shape.isInner) return page()
    val low = LocalRoom.current
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val home = Spark.colors.isCloudPalette && (place.brainHome(connection) || place.tab == Place.Tab.SHELF && place.look == null || place.contextHeader(connection))
        val whole = maxWidth
        val high = maxHeight
        when (shape) {
            Shape.OPEN -> {
                val hasAside = place.canShowOverviewRail(connection)
                val wide = place.overviewRailWidth(connection, whole)
                val shown = wide > 0.dp
                Row(Modifier.fillMaxSize()) {
                    Box(Modifier.weight(1f)) {
                        CompositionLocalProvider(LocalTop provides TopRoom(if (home) 0.dp else wide, if (hasAside && !home) ({ PictureButton(R.drawable.aside, if (shown) "收起右栏" else "显示右栏") { place.aside = !shown } }) else null, isCard = true), content = page)
                    }
                    if (shown) Row(Modifier.width(wide).background(Spark.colors.paper).testTag("overview-rail")) {
                        VerticalDivider(color = Spark.colors.rule)
                        OverviewRail(connection, place, Modifier.padding(horizontal = 14.dp).padding(top = if (home) 0.dp else WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + TOP), railBottom())
                    }
                }
            }
            Shape.BOOK -> {
                val left = whole * place.crease - GAP / 2
                Row(Modifier.fillMaxSize()) {
                    Box(Modifier.width(left)) { CompositionLocalProvider(LocalTop provides TopRoom(whole - left, null, isCard = true), content = page) }
                    CreaseLine(isUpright = true)
                    Column(Modifier.weight(1f).padding(top = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + TOP)) {
                        HalfFoldSuggestions(connection, place, isShelf, Modifier.padding(start = 8.dp, end = 26.dp), low)
                    }
                }
            }
            else -> Column(Modifier.fillMaxSize()) {
                Box(Modifier.height(high * place.crease - GAP / 2)) { CompositionLocalProvider(LocalRoom provides 21.dp, LocalTop provides TopRoom(0.dp, null, isCard = true), content = page) }
                CreaseLine(isUpright = false)
                HalfFoldSuggestions(connection, place, isShelf, Modifier.padding(horizontal = 28.dp), low, isApart = true)
            }
        }
    }
}

internal val shelfEntries = listOf(
    "剪藏" to R.drawable.link,
    "随手记" to R.drawable.pen,
    "会议" to R.drawable.meeting,
    "播客" to R.drawable.podcast,
    "论文" to R.drawable.report,
    "信息" to R.drawable.contents,
    "报告" to R.drawable.notes,
)

@Composable
internal fun OverviewRail(connection: Connection, place: Place, modifier: Modifier, bottom: Dp) {
    fun openReview(side: Side) {
        place.tab = Place.Tab.REVIEW
        place.open = null
        place.endSearch()
        place.leaveLooks()
        place.look(side)
    }

    val project = place.look.projectKey()
    val base = when {
        place.find != null && !place.todaySearchPanel -> RailScope(place.tab, RailKind.SEARCH)
        project != null -> RailScope(place.tab, RailKind.PROJECT, project)
        else -> RailScope(place.tab, RailKind.HOME, place.look?.saved.orEmpty())
    }
    val scope = base.copy(shelf = if (base.kind == RailKind.HOME) place.shelfRail[place.tab] == true else place.railShelf[base] == true)
    val scroll = place.railScroll.getOrPut(scope) { androidx.compose.foundation.ScrollState(0) }
    Column(modifier.fillMaxSize().verticalScroll(scroll).padding(bottom = bottom)) {
        val shelf: @Composable () -> Unit = { ShelfLinks(connection, place, openReview = ::openReview) }
        val emptyToday = place.tab == Place.Tab.TODAY && place.tracker == null && session.subscriptions?.state?.collectAsStateWithLifecycle()?.value?.feeds.orEmpty().none { !it.paused } && connection.today.state.collectAsStateWithLifecycle().value.let { it.loaded && it.items.isEmpty() && it.problem == null }
        when {
            place.find != null && !place.todaySearchPanel -> {
                val find = place.find ?: return@Column
                if (RailTabs(place, "浏览范围", base)) return@Column shelf()
                SideLine("全部资料", isNow = find.scope == ShelfFilter()) { find.applyScope(find.scope.copy(category = "", source = ""), find.sorting) }
                shelfEntries.forEach { (name, icon) ->
                    SideLine(name, icon = icon, isNow = find.scope.category == name) { find.applyScope(find.scope.copy(category = name, source = ""), find.sorting) }
                }
            }
            project != null -> ProjectRail(place, shelf)
            place.look == Side.Projects -> shelf()
            !emptyToday && (place.tab == Place.Tab.TODAY || place.tab == Place.Tab.REVIEW) -> BrainRail(place, shelf)
            else -> shelf()
        }
    }
}

@Composable
internal fun ShelfLinks(connection: Connection, place: Place, navigate: (ShelfFilter) -> Unit = { place.open(it) }, openReview: (Side) -> Unit) {
        RailHeading("收藏")
        ShelfRailLink(place, ShelfFilter(list = ShelfFilter.Collected.STARRED), R.drawable.star, connection.hasLists, navigate)
        ShelfRailLink(place, ShelfFilter(list = ShelfFilter.Collected.LATER), R.drawable.later, connection.hasLists, navigate)
        val onReview = place.tab == Place.Tab.REVIEW
        SideLine("读书笔记", icon = R.drawable.notes, isNow = onReview && place.look == Side.Notes) { openReview(Side.Notes) }
        SideLine("最近阅读", icon = R.drawable.review_reading, isNow = onReview && place.look == Side.RecentReads) { openReview(Side.RecentReads) }
        HorizontalDivider(Modifier.padding(vertical = 12.dp), color = Spark.colors.rule)
        RailHeading("书架")
        shelfEntries.forEach { (name, icon) -> ShelfRailLink(place, ShelfFilter(category = name), icon, connection.hasFacets, navigate) }
        if (connection.isLocal) {
            HorizontalDivider(Modifier.padding(vertical = 10.dp), color = Spark.colors.rule)
            SideLine("保险箱", icon = R.drawable.lock) { place.over = Place.Over.Vault }
        }
}

@Composable
private fun ShelfRailLink(place: Place, filter: ShelfFilter, icon: Int, enabled: Boolean, navigate: (ShelfFilter) -> Unit) {
    val selected = place.tab == Place.Tab.SHELF && place.part == filter && place.look == null
    SideLine(filter.title, icon = icon, isNow = selected, enabled = enabled) { navigate(filter) }
}

@Composable
private fun RailHeading(title: String) {
    Text(title, Modifier.padding(start = 10.dp, top = 5.dp, bottom = 6.dp).semantics { heading() },
        color = Spark.colors.muted, style = Spark.sub)
}

/** What to read next, and where else there is something. */
@Composable
private fun HalfFoldSuggestions(connection: Connection, place: Place, isShelf: Boolean, modifier: Modifier, low: Dp, /** Both parts beside each other. */ isApart: Boolean = false) {
    val scope = rememberCoroutineScope()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val picks by connection.picks.collectAsStateWithLifecycle()
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val opened by produceState(emptyList<ShelfItem>(), connection, isShelf, stamp, changes) { if (isShelf) value = connection.opened() }
    LaunchedEffect(connection, stamp, changes) {
        connection.pick()
        if (connection.hasFacets) connection.facets.load()
    }
    val chosen: @Composable () -> Unit = {
        val all = picks.orEmpty()
        if (all.isNotEmpty()) {
            SideTitle("推荐") { if ((facets.value?.lists?.unread ?: 0) > 3) PlainLink("换一批") { scope.launch { connection.pick(others = true) } } }
            all.forEach { SideItem(it.item, place) }
        }
    }
    val other: @Composable () -> Unit = {
        if (isShelf) {
            if (opened.isNotEmpty()) { SideTitle("最近打开"); opened.forEach { SideItem(it, place) } }
        } else if (connection.hasFacets) {
            SideTitle("分类")
            val counts = facets.value?.categories.orEmpty().associateBy { it.name }
            // The lower half of the screen is wide and not high.
            (GATHERED + LISTED).chunked(if (isApart) 2 else 1).forEach { names -> Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) { names.forEach { name -> Box(Modifier.weight(1f)) {
                SideLine(name, counts[name]?.unread?.takeIf { it > 0 }?.toString()) { place.tab = Place.Tab.SHELF; place.open = null; place.endSearch(); place.leaveLooks(); place.open(ShelfFilter(category = name)) }
            } }; if (isApart && names.size == 1) Box(Modifier.weight(1f)) } }
        }
    }
    if (isApart) Row(modifier.fillMaxWidth(), Arrangement.spacedBy(48.dp)) {
        for (part in if (isShelf) listOf(other, chosen) else listOf(chosen, other)) Column(Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(bottom = low)) { part() }
    } else Column(modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = low)) {
        if (isShelf) other()
        chosen()
        if (!isShelf) other()
    }
}

@Composable
internal fun SideTitle(title: String, end: @Composable () -> Unit = {}) = Row(Modifier.fillMaxWidth().padding(top = 4.dp).heightIn(min = 44.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
    Text(title, Modifier.semantics { heading() }, Spark.colors.muted, style = Spark.meta)
    end()
}

@Composable
private fun SideItem(item: ShelfItem, place: Place) = Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { place.show(item.key) }.padding(vertical = 9.dp), Arrangement.spacedBy(3.dp)) {
    Text(item.title, style = Spark.note, fontWeight = FontWeight.Medium, maxLines = 3, overflow = TextOverflow.Ellipsis)
    Meta(listOfNotNull(item.category?.ifEmpty { null }, item.source?.ifEmpty { null }).distinct().joinToString("，"))
}

@Composable
internal fun SideLine(title: String, detail: String? = null, isNow: Boolean = false, indent: Int = 0, icon: Int? = null, enabled: Boolean = true, run: () -> Unit) =
    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(9.dp)).background(if (isNow) Spark.colors.chosen else Color.Transparent).clickable(enabled = enabled, role = Role.Button, onClick = run).semantics { selected = isNow }.heightIn(min = 44.dp).padding(horizontal = 10.dp, vertical = 6.dp).padding(start = 10.dp * indent),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        if (icon != null) Icon(painterResource(if (icon == R.drawable.star) R.drawable.star_on else icon), null, Modifier.size(17.dp),
            when (icon) {
                R.drawable.star -> Color(0xFFFFC400)
                R.drawable.podcast -> Color(0xFFA46BE8)
                R.drawable.meeting -> Color(0xFFE65180)
                R.drawable.later -> Spark.colors.control
                R.drawable.notes -> Spark.colors.warm
                else -> if (isNow) Spark.colors.accent else Spark.colors.muted
            })
        val color = if (!enabled) Spark.colors.muted else if (isNow) Spark.colors.accent else Spark.colors.ink
        Text(title, Modifier.weight(1f), color, style = if (icon == null) Spark.note else Spark.body,
            fontWeight = if (isNow) FontWeight.Medium else FontWeight.Normal, maxLines = 2, overflow = TextOverflow.Ellipsis)
        detail?.let { Meta(it) }
    }

/** The chapters beside the article. The one that is being read is marked. */
@Composable
internal fun ContentsBeside(state: ReaderPage.State, language: Bilingual.Language, /** What [Article] says of its place. */ now: ReadingPosition?, hasEnd: Boolean, hasRelated: Boolean, go: (Goal) -> Unit, show: (ReadingSection, Int, Int) -> Unit) {
    val headings = remember(state, language) { state.text.outline(language) }
    val top = headings.minOfOrNull { it.level } ?: 1
    SideTitle("目录")
    if (state.digest != null) SideLine("摘要", isNow = now == ReadingPosition.Summary) { go(Goal(Goal.Kind.SUMMARY)) }
    if (headings.isEmpty()) SideLine("正文", isNow = now == ReadingPosition.Body) { go(Goal(Goal.Kind.TEXT)) }
    headings.forEachIndexed { index, one -> SideLine(one.title, isNow = now == ReadingPosition.Chapter(index + 1), indent = (one.level - top).coerceIn(0, 3)) { show(state.text.section, one.block, 0) } }
    if (hasEnd) SideLine("读后感和笔记", isNow = now == ReadingPosition.End) { go(Goal(Goal.Kind.NOTES)) }
    if (hasRelated) SideLine("相关推荐") { go(Goal(Goal.Kind.RELATED)) }
}

/** What was marked and written, beside the article: the words of the person first, and what they belong to below. */
@Composable
internal fun NotesBeside(page: ReaderPage, state: ReaderPage.State, write: () -> Unit, edit: (String) -> Unit) {
    var open by remember(page) { mutableStateOf<String?>(null) }
    SideTitle("笔记")
    val problem by page.notesProblem.collectAsStateWithLifecycle()
    problem?.let { Note(it) }
    if (state.highlights.isEmpty()) Meta("还没有划线。长按正文里的文字，选「划线」或「写笔记」。", Modifier.padding(bottom = 12.dp))
    state.joined.forEach { joined ->
        val last = joined.last
        val first = state.spots[joined.parts[0].id]
        val asks = last.doubled || last.id in state.moved || last.id in state.stuck
        Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClickLabel = "看原文") {
            open = last.id
            if (first != null) page.go(last.section, first.path.first(), first.start)
        }.padding(vertical = 9.dp), Arrangement.spacedBy(4.dp)) {
            QuoteRecord(joined.quote, last.note)
            if (asks) Text("请核对这一处。", color = Spark.colors.warm, style = Spark.meta)
            if (open == last.id || asks) PlainLink(if (last.note.isEmpty()) "写批注" else "改批注") { edit(last.id) }
        }
    }
    ParagraphPanel(page, state)
    SideTitle("读后感") { PlainLink(if (state.record.reflection.isEmpty()) "写读后感" else "修改", write) }
    if (state.record.reflection.isNotEmpty()) Text(state.record.reflection, style = Spark.row)
}

@Composable
internal fun railBottom() = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding() + 24.dp

/** A column beside the article that scrolls by itself. */
@Composable
internal fun SideColumn(modifier: Modifier, content: @Composable () -> Unit) =
    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = railBottom())) { content() }

/** Turns the pages of an article from outside of it. */
class Turner { var turn: (Int) -> Unit = {} }

/** The first line that does not fit on a page: how far down it stands, and where it is in the list. */
internal data class Cut(val y: Int, val index: Int, val offset: Int, val isEnd: Boolean)

/** Pages end between two lines, and nothing is cut through unless it is higher than a page. */
internal fun cut(info: LazyListLayoutInfo, height: Int, lines: (Int) -> List<Tops.Line>?): Cut? {
    val last = info.visibleItemsInfo.lastOrNull { it.offset < height } ?: return null
    val next = lines(last.index)?.firstOrNull { last.offset + it.foot > height }
    val fits = last.offset + last.size <= height || next == null && lines(last.index)?.isNotEmpty() == true
    return when {
        fits && last.index == info.totalItemsCount - 1 -> Cut(height, last.index, 0, true)
        fits -> Cut(minOf(height, last.offset + last.size), last.index + 1, 0, false)
        next != null && last.offset + next.top > 0 -> Cut(last.offset + next.top, last.index, next.top, false)
        last.offset > 0 -> Cut(last.offset, last.index, 0, false)
        else -> Cut(height, last.index, height - last.offset, false)
    }
}
