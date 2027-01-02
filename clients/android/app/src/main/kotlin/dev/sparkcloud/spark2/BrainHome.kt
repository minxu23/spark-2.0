package dev.sparkcloud.spark2

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*

internal val Place.todaySearchPanel: Boolean
    @Composable get() = Spark.colors.isCloudPalette && tab == Place.Tab.TODAY && shape in listOf(Shape.OPEN, Shape.PHONE) && find != null && !searchingDetail &&
        look == null && tracker == null && focusKey == null && find?.isForTopics == false

@Composable
internal fun Place.brainHome(connection: Connection) = (find == null || todaySearchPanel) && look == null &&
    (tab != Place.Tab.SHELF || part == null && connection.hasFacets)

@Composable
internal fun BrainBrand() {
    Icon(painterResource(R.drawable.spark_mark), null, Modifier.size(20.dp), Spark.colors.control)
    Text("Spark", Modifier.padding(start = 6.dp).semantics { heading() }, color = Spark.colors.ink,
        fontSize = 24.sp, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium, maxLines = 1)
}

internal fun Place.contextHeader(connection: Connection) =
    shape == Shape.OPEN && (look != null || find != null) && canShowOverviewRail(connection)

@Composable
internal fun BrainWindow(connection: Connection, place: Place, content: @Composable () -> Unit) {
    val section = place.shape == Shape.OPEN && place.find == null && place.tab == Place.Tab.SHELF && place.look == null && place.part != null
    if (!Spark.colors.isCloudPalette || !section && !place.brainHome(connection) && !place.contextHeader(connection)) return content()
    val colors = Spark.colors
    val top = if (colors.isDark) Color(0xFF22252C) else Color(0xFFFFFDF8)
    val overview = place.brainHome(connection) && place.tracker == null && place.mineDetail == null && place.focusKey == null
    Column(Modifier.fillMaxSize().background(colors.paper).drawBehind {
        val rows = when (place.tab) {
            Place.Tab.TODAY -> place.todayRows
            Place.Tab.SHELF -> place.shelfRows
            Place.Tab.REVIEW -> place.reviewRows
            Place.Tab.MINE -> null
        }
        val height = 420.dp.toPx()
        val offset = when {
            !overview -> 0f
            rows == null -> place.mineScroll.value.toFloat()
            !rows.canScrollBackward -> 0f
            // The shelf has an empty stable anchor before the search block.
            rows.firstVisibleItemIndex == 0 || rows.layoutInfo.visibleItemsInfo.firstOrNull()?.key == "brain-head" ->
                rows.firstVisibleItemScrollOffset.toFloat()
            else -> height
        }
        if (offset < height) drawRect(Brush.verticalGradient(listOf(top, colors.paper), -offset, height - offset))
    }.statusBarsPadding()) {
        val compact = place.shape == Shape.PHONE && place.find == null && place.focusKey == null && place.tracker == null &&
            (place.tab != Place.Tab.MINE || place.mineDetail == null)
        val tools: @Composable () -> Unit = {
            if (place.find == null && place.tab != Place.Tab.MINE) PictureButton(R.drawable.search, "搜索") {
                place.search(if (section) place.part ?: ShelfFilter() else ShelfFilter())
            }
            if (place.tab == Place.Tab.TODAY || place.tab == Place.Tab.SHELF) PictureButton(R.drawable.add, "收录") { place.over = Place.Over.Add }
            if (place.shape == Shape.OPEN && (!section || place.track == null)) {
                PictureButton(R.drawable.aside, if (place.aside) "收起右栏" else "显示右栏") { place.aside = !place.aside }
            }
        }
        if (!compact) Row(Modifier.fillMaxWidth().padding(start = Blue.margin, end = 10.dp)
            .heightIn(min = 56.dp).testTag("brain-header"), verticalAlignment = Alignment.CenterVertically) {
            BrainBrand()
            Spacer(Modifier.weight(1f))
            tools()
        }
        CompositionLocalProvider(LocalPageTools provides if (compact) tools else null) {
            Box(Modifier.fillMaxWidth().weight(1f)) { content() }
        }
    }
}

@Composable
internal fun BrainBlock(content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = Blue.margin), content = content)
}

private val LocalPageTools = staticCompositionLocalOf<(@Composable () -> Unit)?> { null }

@Composable
internal fun BrainPageTitle(title: String, action: String? = null, focus: (() -> Unit)? = null, run: () -> Unit = {}) = BrainBlock {
    val tools = LocalPageTools.current
    val line = Modifier.testTag("brain-first-line")
    if (tools == null) BrainLine(title, action, line, focus, run = run)
    else BoxWithConstraints(Modifier.fillMaxWidth().testTag("brain-header")) {
        val stacked = maxWidth < 300.dp || androidx.compose.ui.platform.LocalDensity.current.fontScale > 1.2f
        Row(line.fillMaxWidth().heightIn(min = 56.dp), verticalAlignment = Alignment.CenterVertically) {
            if (!Blue.narrow) {
                Icon(painterResource(R.drawable.spark_mark), "Spark", Modifier.size(18.dp), Spark.colors.control)
                Spacer(Modifier.width(8.dp))
            }
            Column(Modifier.weight(1f)) {
                BrainLine(title, action, focus = focus, run = run)
                if (stacked) Row { tools() }
            }
            if (!stacked) tools()
        }
    }
}

@Composable
internal fun BrainLine(title: String, action: String? = null, modifier: Modifier = Modifier, focus: (() -> Unit)? = null, color: Color = Spark.colors.ink, run: () -> Unit = {}) {
    Row(modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f).semantics { heading() }, color, style = Spark.body.copy(fontSize = 15.sp), fontWeight = FontWeight.Medium)
        if (focus != null) {
            FocusLink(focus)
            if (action != null) Spacer(Modifier.width(14.dp))
        }
        if (action != null) PlainLink(action, run)
    }
}

internal const val FOCUS_LIMIT = 5

@Composable
internal fun Modifier.brainSearchSurface(): Modifier = this
    .drawBehindField(Spark.colors.overview.soft, Spark.colors.rule)

// Paint a 46 dp field while keeping a 48 dp touch target at normal font scale.
private fun Modifier.drawBehindField(fill: Color, outline: Color) = drawBehind {
    val stroke = 1.dp.toPx()
    val radius = androidx.compose.ui.geometry.CornerRadius(13.dp.toPx())
    val origin = androidx.compose.ui.geometry.Offset(stroke / 2, stroke * 1.5f)
    val field = androidx.compose.ui.geometry.Size((size.width - stroke).coerceAtLeast(0f), (size.height - 3 * stroke).coerceAtLeast(0f))
    drawRoundRect(fill, origin, field, radius)
    drawRoundRect(outline, origin, field, radius, style = androidx.compose.ui.graphics.drawscope.Stroke(stroke))
}

@Composable
internal fun FocusLink(run: () -> Unit) {
    val tint = Spark.colors.accent
    Row(Modifier.clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp),
        horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(painterResource(R.drawable.brain_focus), null, Modifier.size(16.dp), tint)
        Text("专注阅读", color = tint, style = Spark.status)
    }
}

@Composable
internal fun brainHeadline(place: Place) = if (place.shape == Shape.OPEN)
    Spark.heading.copy(fontSize = 26.sp, lineHeight = 35.88.sp)
else Spark.heading.copy(fontSize = 23.sp, lineHeight = 31.74.sp)

@Composable
internal fun BrainToday(place: Place, edition: Edition?, due: Pair<ResearchAgenda, ResearchDue>?,
                        empty: Boolean, hasPlan: Boolean, status: @Composable () -> Unit) = BrainBlock {
    if (hasPlan && due == null && edition == null) return@BrainBlock
    if (empty && due == null && edition == null) {
        Spacer(Modifier.height(42.dp))
        Text("先放一篇想读的资料", style = brainHeadline(place), color = Spark.colors.ink)
        Spacer(Modifier.height(12.dp))
        Text("可以从订阅中选一篇开读，或随手记下一段想法。", style = Spark.note, color = Spark.colors.muted)
        Spacer(Modifier.height(18.dp))
        Text("开始收录", Modifier.background(Spark.colors.side, RoundedCornerShape(12.dp))
            .clickable(role = Role.Button) { place.over = Place.Over.Add }.padding(horizontal = 16.dp, vertical = 14.dp),
            style = Spark.note, color = Spark.colors.accent, fontWeight = FontWeight.Medium)
        return@BrainBlock
    }
    status()
    Spacer(Modifier.height(20.dp))
    val label = when {
        due != null -> if (place.seenJudgements[due.first.id] == due.second.key) "已阅 · 仍待复核" else "待复核"
        edition?.kind == Edition.Kind.BRIEF -> "今日简报"
        edition?.kind == Edition.Kind.NOTE -> "最近的随手记"
        edition != null -> "最近的划线"
        else -> null
    }
    if (label != null) Text(label, color = Spark.colors.muted, style = Spark.meta, fontWeight = FontWeight.Medium)
    if (empty || label != null) {
        val title = due?.second?.label?.ifBlank { due.first.name } ?: edition?.item?.title ?: "还没有资料"
        val body = due?.first?.name ?: edition?.words ?: "点＋添加订阅、链接或随手记，也可以在别的应用里点「分享」收录。"
        val open = {
            if (due != null) place.look(Side.Judgement(due.first.id, due.second.id))
            else if (edition != null) place.today = edition.item.key
        }
        Column(Modifier.fillMaxWidth().then(if (label == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open))
            .padding(vertical = 12.dp), Arrangement.spacedBy(10.dp)) {
            Text(title, style = brainHeadline(place), color = Spark.colors.ink, maxLines = 3, overflow = TextOverflow.Ellipsis)
            if (body != title) Text(body, style = Spark.body, lineHeight = 27.52.sp, color = Spark.colors.muted,
                fontFamily = if (due == null && edition?.kind == Edition.Kind.HIGHLIGHT) readingQuoteFamily() else null,
                fontWeight = FontWeight.Normal, maxLines = 4, overflow = TextOverflow.Ellipsis)
        }
        if (due != null) PlainLink("变化详情") {
            place.seenJudgements[due.first.id] = due.second.key
            place.over = Place.Over.Evidence(due.first.id, due.second.id, EvidencePage.CHANGE)
        }
        if (label != null) PlainLink(if (due != null) "复核判断" else "查看原文", open)
    }
    HorizontalDivider(Modifier.padding(top = 8.dp), color = Spark.colors.rule)
}

@Composable
internal fun BrainShelfHead(place: Place, facets: ShelfFacets?, local: Boolean, items: List<ShelfItem>) {
    BrainPageTitle(facets?.let { if (it.total == 0) "暂无资料" else "%,d 篇".format(java.util.Locale.CHINA, it.total) } ?: "书架",
        if (local) "选材" else null, focus = if (items.isEmpty()) null else ({ place.startShelfFocus(items) })) { place.over = Place.Over.Materials() }
}

@Composable
internal fun BrainShelfSearch(place: Place, local: Boolean, scope: ShelfFilter = ShelfFilter()) {
    val inset = Blue.margin - 10.dp
    Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = inset).brainSearchSurface().clickable(role = Role.Button) { place.search(scope) }
        .heightIn(min = 48.dp).padding(horizontal = 10.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Icon(painterResource(R.drawable.search), if (scope.category.isNotEmpty() && place.shape != Shape.OPEN) "搜索" else null, Modifier.size(18.dp), Spark.colors.muted)
        Text("搜索标题、正文或来源", Modifier.weight(1f), color = Spark.colors.muted, style = Spark.note)
        if (local) PictureButton(R.drawable.brain_filter, "筛选与排序") { place.search(scope, filtering = true) }
    }
    BrainBlock { ShelfDirectoryTabs(place, scope.category) }
}

internal val shelfCategories = listOf("", "剪藏", "随手记", "播客", "会议", "论文", "信息", "简报")

/** Category-only constraints must not follow a switch to another directory. */
internal fun ShelfFilter.inDirectory(next: String) = if (category == next) this else
    copy(category = next, source = "", paperFormat = null)

internal fun shelfCategoryTitle(category: String) = category.ifEmpty { "全部" }

@Composable
internal fun ShelfDirectoryTabs(place: Place, selected: String) {
    ShelfCategories(selected) { next -> if (next != selected) place.switchShelfCategory(next) }
}

@Composable
internal fun ShelfCategories(selected: String, choose: (String) -> Unit) {
    val first = (shelfCategories.indexOf(selected) - 3).coerceAtLeast(0)
    val tabs = rememberLazyListState(first)
    val width by remember(tabs) { derivedStateOf { tabs.layoutInfo.viewportSize.width } }
    LaunchedEffect(selected, width, androidx.compose.ui.platform.LocalDensity.current.fontScale) {
        val index = shelfCategories.indexOf(selected)
        val layout = tabs.layoutInfo
        if (index >= 0 && width > 0 && layout.visibleItemsInfo.none {
            it.index == index && it.offset >= layout.viewportStartOffset && it.offset + it.size <= layout.viewportEndOffset
        }) tabs.scrollToItem(index)
    }
    LazyRow(Modifier.fillMaxWidth().testTag("sibling-tabs"), state = tabs, horizontalArrangement = Arrangement.spacedBy(18.dp)) {
        items(shelfCategories, key = { it }) { category ->
            BrainTab(shelfCategoryTitle(category), category == selected) { choose(category) }
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
internal fun BrainTab(name: String, active: Boolean, count: Int? = null, run: () -> Unit) {
    Column(Modifier.clickable(role = Role.Button, onClick = run).semantics { selected = active }) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            Text(name, Modifier.padding(vertical = 13.dp), color = if (active) Spark.colors.accent else Spark.colors.ink,
                style = Spark.note, fontWeight = if (active) FontWeight.Medium else FontWeight.Normal)
            if (count != null) Text(count.toString(), color = if (active) Spark.colors.accent else Spark.colors.muted, style = Spark.meta)
        }
        Box(Modifier.height(2.dp).width(30.dp).background(if (active) Spark.colors.control else Color.Transparent))
    }
}

private data class BrainStat(val label: String, val value: Int?, val target: ShelfFilter.Collected, val tint: Color)

@Composable
internal fun BrainStats(place: Place, facets: ShelfFacets?) {
    val counts = facets?.lists
    val stats = listOf(
        BrainStat("资料", facets?.total, ShelfFilter.Collected.ALL, Spark.colors.ink),
        BrainStat("星标", counts?.starred, ShelfFilter.Collected.STARRED, Spark.colors.warm),
        BrainStat("稍后再读", counts?.later, ShelfFilter.Collected.LATER, Spark.colors.accent),
        BrainStat("笔记", counts?.notes, ShelfFilter.Collected.NOTES, Spark.colors.ink)
    )
    HorizontalDivider(color = Spark.colors.rule)
    Row(Modifier.fillMaxWidth().testTag("brain-stats").padding(vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        stats.forEachIndexed { index, (label, value, target, tint) ->
            if (index > 0) VerticalDivider(Modifier.height(26.dp), color = Spark.colors.rule)
            Column(Modifier.weight(1f).clickable(enabled = value != null, role = Role.Button) {
                place.open(ShelfFilter(list = target))
            }.padding(vertical = 6.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(value?.let { "%,d".format(java.util.Locale.CHINA, it) } ?: "—", color = tint,
                    style = Spark.heading.copy(fontSize = 22.sp, fontWeight = FontWeight.Medium), maxLines = 1)
                Meta(label)
            }
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
internal fun BrainRail(place: Place, shelf: @Composable () -> Unit) {
    val tab = place.tab
    val current = if (tab == Place.Tab.TODAY) "关注" else "研究"
    val showShelf = place.shelfRail[tab] == true
    Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp), Arrangement.SpaceBetween) {
        BrainTab(current, !showShelf) { place.shelfRail[tab] = false }
        BrainTab("书架", showShelf) { place.shelfRail[tab] = true }
    }
    HorizontalDivider(color = Spark.colors.rule)
    if (showShelf) return shelf()
    val study = research?.state?.collectAsStateWithLifecycle()?.value
    val due = study?.reviews.orEmpty()
    SideTitle(if (tab == Place.Tab.TODAY) "我的关注" else "研究主题") {
        if (tab == Place.Tab.TODAY) PlainLink("管理") { place.openTracking(TrackPage.FOLLOW) }
        PlainLink("全部") { place.look(Side.Projects) }
    }
    due.take(4).forEach { (project, task) ->
        SideLine(task.label.ifBlank { project.name }, task.date) { place.look(Side.Judgement(project.id, task.id)) }
    }
    study?.projects.orEmpty().filterNot { p -> due.any { it.first.id == p.id } }.take(5).forEach { project ->
        SideLine(project.name) { place.look(Side.Project(project.id)) }
    }
    if (study?.projects?.isEmpty() == true) Meta("还没有研究项目")
    HorizontalDivider(Modifier.padding(vertical = 12.dp), color = Spark.colors.rule)
    if (tab == Place.Tab.TODAY) {
        val subs = session.subscriptions
        val feeds = subs?.state?.collectAsStateWithLifecycle()?.value
        if (feeds != null) {
            SideTitle("来源检查") { PlainLink("检查记录") { place.tracker = Place.Tracker(TrackPage.CHECKS) } }
            feeds.lastChecked?.let { Meta("上次检查 · " + agoText(it)) }
            SideLine("订阅管理", "${feeds.feeds.size}个来源") { place.over = Place.Over.Feeds() }
        }
    } else {
        SideTitle("研究档案")
        SideLine("读书笔记") { place.look(Side.Notes) }
        SideLine("云端研究") { place.look(Side.Cloud) }
        SideLine("复盘报告") { place.look(Side.Reports) }
        SideLine("最近阅读") { place.look(Side.RecentReads) }
        HorizontalDivider(Modifier.padding(vertical = 12.dp), color = Spark.colors.rule)
        SideTitle("跟踪")
        SideLine("管理关注") { place.openTracking(TrackPage.FOLLOW) }
    }
}

@Composable
internal fun FocusReading(place: Place, connection: Connection, items: List<ShelfItem>, close: () -> Unit = { place.focusKey = null }) {
    val index = items.indexOfFirst { it.key == place.focusKey }
    if (index < 0) {
        androidx.activity.compose.BackHandler(enabled = place.open == null && place.over == null && place.find == null) { close() }
        BrainBlock {
            Meta("这篇文章已不在当前列表中。")
            PlainLink("返回列表", close)
        }
        return
    }
    val current = items[index]
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val row = remember(current, stamp) { connection.merged(current) }
    androidx.activity.compose.BackHandler(enabled = place.open == null && place.over == null && place.find == null) { close() }
    val wide = place.shape == Shape.OPEN
    Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(bottom = LocalRoom.current)) {
        BrainBlock {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                PlainLink(if (place.tab == Place.Tab.SHELF) place.part?.title ?: "书架" else "今天", close)
                Text("专注阅读", style = Spark.body)
            }
            Meta(listOfNotNull(row.category, row.source).filter { it.isNotBlank() }.joinToString(" · "))
            Meta("${index + 1} / ${items.size}")
            Spacer(Modifier.height(44.dp))
            Text(row.title, style = Spark.heading.copy(fontSize = if (wide) 32.sp else 28.sp, lineHeight = if (wide) 46.sp else 41.sp))
            key(connection, row.key, row.rev) {
                val excerpt by produceState<String?>(null) { value = connection.focusExcerpt(row) }
                excerpt?.takeIf { it.isNotBlank() }?.let {
                    Text(it, Modifier.padding(top = 18.dp), style = Spark.body, fontFamily = readingQuoteFamily(),
                        fontSize = if (wide) 24.sp else 22.sp, lineHeight = if (wide) 45.sp else 41.sp,
                        maxLines = 5, overflow = TextOverflow.Ellipsis)
                }
            }
            PlainLink("读全文") { place.open = row.key }
            Spacer(Modifier.height(32.dp))
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                if (index > 0) PlainLink("上一篇") { place.focusKey = items[index - 1].key } else Meta("上一篇")
                if (connection.canChoose(row)) PlainLink(if (row.later == true) "移出稍后再读" else "稍后再读") {
                    connection.later(row, row.later != true, place)
                }
                if (index < items.lastIndex) PlainLink("下一篇") { place.focusKey = items[index + 1].key } else Meta("下一篇")
            }
        }
    }
}

/** One rail per scope, inline if it fits or on top of the current list on the cover. */
@Composable
internal fun BoxScope.BrowseRail(place: Place, connection: Connection, title: String, wide: Boolean, expanded: Boolean,
                        dismiss: () -> Unit, railRequest: Int = 0, filters: @Composable (() -> Unit) -> Unit) {
    var shelf by remember(title, railRequest) { mutableStateOf(false) }
    LaunchedEffect(wide) { if (wide) dismiss() }
    val panel: @Composable () -> Unit = {
        Column(Modifier.fillMaxSize().background(Spark.colors.paper).padding(horizontal = 16.dp)) {
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                BrainTab(title, !shelf) { shelf = false }
                BrainTab("书架", shelf) { shelf = true }
            }
            HorizontalDivider(color = Spark.colors.rule)
            if (shelf) OverviewRail(connection, place, Modifier, railBottom())
            else filters(dismiss)
        }
    }
    if (wide) {
        Row(Modifier.align(Alignment.TopEnd).width(detailRailWidth).testTag("browse-rail")) {
            VerticalDivider(color = Spark.colors.rule)
            panel()
        }
    } else if (expanded) {
        DisposableEffect(place) {
            place.filterDrawerVisible = true
            onDispose { place.filterDrawerVisible = false }
        }
        androidx.activity.compose.BackHandler(onBack = dismiss)
        Box(Modifier.matchParentSize().testTag("filter-mask").background(Color.Black.copy(alpha = 0.28f))
            .clickable(onClickLabel = "收起筛选", onClick = dismiss))
        Box(Modifier.align(Alignment.TopEnd).fillMaxHeight().testTag("filter-drawer").widthIn(max = 320.dp).fillMaxWidth(0.82f)) {
            panel()
        }
    }
}

@Composable
internal fun ProjectRail(place: Place, shelf: @Composable () -> Unit) {
    val route = place.look
    val id = route.projectKey() ?: return
    val tab = place.tab
    if (RailTabs(place, "当前主题", RailScope(tab, RailKind.PROJECT, id))) return shelf()
    val file = research?.let { remember(it, id) { it.file(id) } }
    val state = file?.state?.collectAsStateWithLifecycle()?.value ?: return
    SideTitle("研究主题")
    Text(state.project?.name.orEmpty(), style = Spark.body)
    if (state.isOnPhone && state.project?.isOpen == true) SideLine("浏览研究材料") { place.over = Place.Over.Materials(id) }
    SideTitle("主题档案")
    Side.Project.Part.entries.forEach { part ->
        val target = Side.Project(id, part)
        SideLine("查看" + part.title, isNow = route == target) {
            if (route is Side.Project) place.turn(target) else place.look(target)
        }
    }
}

internal enum class RailKind { HOME, SEARCH, PROJECT, MEDIA, EDITIONS, FILTER }
internal data class RailScope(val tab: Place.Tab, val kind: RailKind, val id: String = "", val shelf: Boolean = false)
internal fun Side?.projectKey() = when (this) {
    is Side.Project -> id
    is Side.Judgement -> project
    else -> null
}

@Composable
internal fun RailTabs(place: Place, title: String, scope: RailScope): Boolean {
    val shelf = place.railShelf[scope] == true
    Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp), Arrangement.SpaceBetween) {
        BrainTab(title, !shelf) { place.railShelf.remove(scope) }
        BrainTab("书架", shelf) { place.railShelf[scope] = true }
    }
    HorizontalDivider(color = Spark.colors.rule)
    return shelf
}
