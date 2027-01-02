package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.focusProperties
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.ShelfFacets
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** Where reading stopped, a few articles to begin with, and all others by day. */
@Composable
fun TodayScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
    val look = place.look
    val tracker = place.tracker
    if (look != null) SidePage(connection, place, look, covered)
    else if (tracker != null) TrackScreen(session, place, tracker, connection, covered)
    else Today(connection, place, covered)
}

/** A main page with its articles. A search stands in its place until the person ends it. */
@Composable
fun Listing(connection: Connection, place: Place, covered: Boolean, other: (@Composable () -> Unit)? = null, list: @Composable () -> Unit) =
    Panes(connection, place, place.open?.let(connection::page), covered, place::leave, other) {
        val find = place.find
        if (find == null) {
            val look = place.look
            val shelf = place.tab == Place.Tab.SHELF && look == null
            Beside(connection, place, shelf, list)
        } else key(find) {
            if (find.isForTopics) TopicSearch(connection, place, find, covered)
            else Box(Modifier.fillMaxSize()) {
                val filtering = find.filtering && connection.isLocal
                Box(if (filtering) Modifier.fillMaxSize().clearAndSetSemantics {} else Modifier.fillMaxSize()) {
                    if (place.todaySearchPanel) TodaySearchPanel(connection, place, find, covered || filtering)
                    else Beside(connection, place, isShelf = false) {
                        SearchScreen(connection, place, find, covered || filtering)
                    }
                }
                if (filtering) ShelfOptions(connection, find) { place.endSearch() }
            }
        }
    }

@Composable
private fun TodaySearchPanel(connection: Connection, place: Place, find: Place.Find, covered: Boolean) {
    val wide = place.shape == Shape.OPEN
    Box(Modifier.fillMaxSize(), if (wide) Alignment.Center else Alignment.BottomCenter) {
        Box(Modifier.fillMaxSize().clearAndSetSemantics {}) {
            Beside(connection, place, isShelf = false) { Today(connection, place, true) }
        }
        Box(Modifier.matchParentSize().background(Color(0x550A101E))
            .clickable(onClickLabel = "关闭搜索", onClick = place::endSearch))
        val corners = if (wide) RoundedCornerShape(23.dp) else RoundedCornerShape(topStart = 23.dp, topEnd = 23.dp)
        Column(Modifier.widthIn(max = 510.dp).fillMaxWidth().fillMaxHeight(.91f)
            .background(Spark.colors.paper, corners).safeDrawingPadding()
            .focusProperties { if (!covered) onExit = { cancelFocusChange() } }.focusGroup()
            .pointerInput(Unit) {}.padding(vertical = 12.dp)) {
            BrainBlock { BrainLine("全库搜索", "取消", run = place::endSearch) }
            SearchScreen(connection, place, find, covered, panel = true)
        }
    }
}

/** One line below the title, so that nothing moves when it changes: what keeps Spark from working, what it does, or how much there is to read. */
@Composable
fun Status(connection: Connection, place: Place, count: String?, hasBrief: Boolean = false, showDate: Boolean = true) {
    val app = LocalContext.current.applicationContext as SparkApp
    val session = app.session
    val isOnline by app.isOnline.collectAsStateWithLifecycle()
    val feeds = session.subscriptions
    val episodes = session.episodes
    val service by session.connection.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val lost by session.restoreProblem.collectAsStateWithLifecycle()
    val notice by session.notice.collectAsStateWithLifecycle()
    // Read again whenever the connection changes.
    val guests = remember(service, connection.changes.collectAsStateWithLifecycle().value) { connection.guests }
    val there = guests?.state?.collectAsStateWithLifecycle()?.value
    LaunchedEffect(feeds) { feeds?.open() }
    val feed = feeds?.state?.collectAsStateWithLifecycle()?.value
    val work = episodes?.state?.collectAsStateWithLifecycle()?.value
    val choice = episodes?.assistant?.state?.collectAsStateWithLifecycle()?.value
    // The brief is not a programme, and it has words of its own below.
    val programmes = work?.open.orEmpty().filter { !it.isBrief }
    val brief = if (hasBrief || !connection.isLocal || work == null || choice == null) null else episodes.briefStatus(work, choice)
    val jobs = { place.over = Place.Over.Jobs }
    val news = { place.over = Place.Over.Feeds() }
    val mine = { place.tab = Place.Tab.MINE }
    val now = java.time.LocalDate.now()
    val line: Triple<String, Color, (() -> Unit)?> = when {
        !isOnline -> Triple("离线" + (feed?.lastChecked?.let { SparkText.spaced("，更新于", if (isToday(it)) timeText(it) else shortDay(it)) } ?: ""), Spark.colors.warm, null)
        work?.problem != null || work?.halt != null -> Triple((work.problem ?: work.halt).orEmpty(), Spark.colors.warm, jobs)
        feed?.problem != null -> Triple(feed.problem.orEmpty(), Spark.colors.warm, news)
        there?.problem != null -> Triple("连不上 ${guests.name}", Spark.colors.warm, mine)
        service == null && lost != null -> Triple("连不上之前的服务", Spark.colors.warm, mine)
        service == null && notice != null -> Triple("与服务的连接已结束", Spark.colors.warm, mine)
        restoring -> Triple("正在连接服务", Spark.colors.accent, mine)
        there != null && there.loading && there.last == null -> Triple("正在读取 ${guests.name}", Spark.colors.accent, mine)
        work?.running != null && programmes.isNotEmpty() -> Triple("正在整理${programmes.size}篇", Spark.colors.accent, jobs)
        feed?.progress != null -> Triple("正在检查订阅，${feed.progress!!.done}/${feed.progress!!.total}", Spark.colors.accent, news)
        programmes.isNotEmpty() -> Triple("${programmes.size}篇等待整理", Spark.colors.accent, jobs)
        brief == Episodes.BriefStatus.Writing -> Triple("正在写今日简报", Spark.colors.accent, jobs)
        brief is Episodes.BriefStatus.Waiting -> Triple("简报稍后再写，${brief.why}", Spark.colors.muted, jobs)
        brief is Episodes.BriefStatus.Failed -> Triple("简报没写成，${brief.why}", Spark.colors.warm, jobs)
        brief == Episodes.BriefStatus.NeedsModel -> Triple("选一个模型，才能写今日简报", Spark.colors.muted, { place.over = Place.Over.Assistant() })
        !showDate -> Triple(count ?: return, Spark.colors.muted, null)
        else -> Triple("${now.monthValue}月${now.dayOfMonth}日，${now.format(WEEKDAY)}" + (count?.let { " | $it" } ?: ""), Spark.colors.muted, null)
    }
    val (words, color, open) = line
    // On the blue all words are white. One that tells of trouble has a sign before it.
    val isTrouble = color == Spark.colors.warm
    val shown = if (isTrouble) color else Spark.colors.muted
    Row(Modifier.fillMaxWidth().then(if (open == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open)).heightIn(min = 30.dp),
        Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
        Text((if (isTrouble) "⚠ " else "") + words, Modifier.weight(1f, fill = false), shown, style = Spark.status, maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (open != null) Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), shown)
    }
}

private val WEEKDAY = java.time.format.DateTimeFormatter.ofPattern("EEEE", java.util.Locale.CHINA)

/** The overview of the shelf, one of its parts, and the article. */
@Composable
fun ShelfScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
    val part = place.part
    val look = place.look
    if (look != null) SidePage(connection, place, look, covered) else if (part == null && connection.hasFacets) ShelfOverview(connection, place, covered) else Part(connection, place, part ?: ShelfFilter(), covered)
}

/** Looks like the field that it opens. */
@Composable
fun SearchButton(title: String = "搜索", icon: Int = R.drawable.search, open: () -> Unit) = Row(
    Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 9.dp).clip(CircleShape).background(Spark.colors.side).clickable(role = Role.Button, onClick = open).heightIn(min = 48.dp).padding(horizontal = 16.dp),
    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
    Icon(painterResource(icon), null, Modifier.size(19.dp), Spark.colors.muted)
    Text(title, color = Spark.colors.muted)
}

/** One line that leads to another page. */
@Composable
fun Entry(title: String, icon: Int? = null, detail: String = "", /** What it is, below its name. */ about: String = "", overview: Boolean = false,
          horizontalPadding: Dp = if (overview) Blue.margin else 21.dp, open: () -> Unit) =
    Column(Modifier.widthIn(max = if (overview) Blue.widest else 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = horizontalPadding)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 54.dp), Arrangement.spacedBy(11.dp), Alignment.CenterVertically) {
            if (icon != null) Icon(painterResource(icon), null, Modifier.size(20.dp), Spark.colors.accent)
            Column(Modifier.weight(1f).padding(vertical = if (about.isEmpty()) 0.dp else 9.dp), Arrangement.spacedBy(2.dp)) {
                Text(title, style = Spark.strongRow)
                if (about.isNotEmpty()) Meta(about)
            }
            if (detail.isNotEmpty()) Text(detail, color = Spark.colors.muted, style = Spark.status)
            Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
        }
        HorizontalDivider(color = Spark.colors.rule)
    }

/** The categories that stand as buttons on the shelf: what they hold is gathered by event or programme. */
internal val GATHERED = listOf("会议", "播客")
internal val ShelfFilter.mediaDirectory: String?
    get() = category.takeIf { it in GATHERED && this == ShelfFilter(category = it) }
/** The categories as the card of the shelf lists them, under 「稍后再读」. */
internal val LISTED = listOf("随手记", "剪藏", "论文", "信息", "报告", "简报")

/** The parts of the shelf that stand beside [part]. */
@Composable
private fun siblings(part: ShelfFilter, connection: Connection, place: Place, /** Something is shared with the person. */ hasShared: Boolean): List<Sibling> {
    val brain = Spark.colors.isCloudPalette
    if (brain && connection.hasFacets && part.category in shelfCategories && part == ShelfFilter(category = part.category)) {
        return shelfCategories.map { category ->
            val selected = part.category == category
            Sibling(shelfCategoryTitle(category), selected) {
                if (!selected) place.switchShelfCategory(category)
            }
        }
    }
    val joined = listOfNotNull(ShelfFilter.Collected.CLOUD.takeIf { connection.guests != null || part.list == it },
                               ShelfFilter.Collected.SHARED.takeIf { hasShared || part.list == it })
    val buttons = listOf(ShelfFilter(list = ShelfFilter.Collected.STARRED)) + GATHERED.map { ShelfFilter(category = it) } + joined.map { ShelfFilter(list = it) }
    val listed = listOfNotNull(ShelfFilter(list = ShelfFilter.Collected.LATER).takeIf { connection.hasLists }) + LISTED.map { ShelfFilter(category = it) }
    val all = when {
        part.source.isNotEmpty() || part.fold != null -> emptyList()
        part in buttons -> buttons.filter { it.category.isEmpty() || connection.hasFacets }
        !brain && part in listed && connection.hasFacets -> listed
        else -> emptyList()
    }
    return all.map { one -> Sibling(one.title, one == part) { if (one != part) place.open(one) } }
}

@Composable
private fun Part(connection: Connection, place: Place, part: ShelfFilter, covered: Boolean) {
    val list = connection.list(part)
    val state by list.state.collectAsStateWithLifecycle()
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val rows = place.rows(part)
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val order = look.shelfOrder
    val work = remember(list) { RowWork() }
    if (part.list == ShelfFilter.Collected.CLOUD) return CloudPage(connection, place, covered, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0))
    // Meetings and programmes stand as such, not every text by itself. Only the library of this phone has all of them at once.
    val gathered = part.mediaDirectory.takeIf { connection.isLocal }
    val archive = gathered != null && place.picks["media.archive"] == gathered
    val info = connection.isLocal && part == ShelfFilter(category = "信息")
    val bySource = info && place.picks["info.mode"] != "articles"
    val back = {
        when {
            archive -> place.picks.remove("media.archive")
            place.picks.remove("info.child") != null -> place.part = ShelfFilter(category = "信息")
            else -> place.open(null)
        }
        Unit
    }
    if (gathered != null && !archive) return GatheredPages(connection, place, gathered, covered) {
        SubTop(part.title, { place.open(null) }, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0)) {
            if (place.shape != Shape.OPEN || !Spark.colors.isCloudPalette)
                PictureButton(R.drawable.search, "搜索") { place.search(part) }
        }
    }
    BackHandler(!covered && connection.hasFacets, onBack = back)
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    LaunchedEffect(list, order, bySource) {
        if (bySource) return@LaunchedEffect
        if (list.answers("", order)) {
            if (list.isStale) list.reload()
            return@LaunchedEffect
        }
        list.reload("", order = order)
        rows.scrollToItem(0)
    }
    val focused = state.items.take(FOCUS_LIMIT)
    if (place.focusKey != null && focused.isNotEmpty() && state.filter == part) {
        FocusReading(place, connection, focused)
        return
    }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        val search: @Composable () -> Unit = { if (place.shape != Shape.OPEN || !Spark.colors.isCloudPalette) PictureButton(R.drawable.search, "搜索") { place.search(part) } }
        val categoryPage = Spark.colors.isCloudPalette && connection.isLocal && !archive &&
            part.category.isNotEmpty() && part.category in shelfCategories &&
            part == ShelfFilter(category = part.category, paperFormat = part.paperFormat)
        if (categoryPage) {
            BrainBlock {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    BackButton(back)
                    val label = if (part.paperFormat == null) facets.value?.let { count(part, it) } else null
                    BrainLine(label ?: part.category, "选材", color = Spark.colors.muted,
                        focus = if (bySource || state.filter != part || focused.isEmpty()) null else ({ place.focusKey = focused.first().key })
                    ) { place.over = Place.Over.Materials() }
                }
            }
            if (bySource) {
                BrainBlock {
                    SourceSearch(place)
                    ShelfDirectoryTabs(place, part.category)
                }
            } else BrainShelfSearch(place, local = true, scope = part)
        } else if (archive) SubTop("全部资料", back, end = search)
        else if (connection.hasFacets) key(part.source.isEmpty()) { SubTop(part.title, back, siblings(part, connection, place, (facets.value?.lists?.shared ?: 0) > 0), search) } else MainTop("书架", search)
        if (info) {
            BrainBlock {
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    BrainTab("按来源", bySource) { place.picks.remove("info.mode") }
                    BrainTab("按文章", !bySource) { place.picks["info.mode"] = "articles" }
                }
            }
            if (bySource) return@Column InformationSources(connection, place, showSearch = !categoryPage)
        }
        if (!categoryPage) Row(Modifier.widthIn(max = Blue.listWidth).fillMaxWidth().padding(horizontal = Blue.margin).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(if (state.filter == part && part.paperFormat == null) facets.value?.let { count(part, it) }.orEmpty() else "", color = Spark.colors.muted, style = Spark.status)
            if (state.filter == part && focused.isNotEmpty()) FocusLink { place.focusKey = focused.first().key }
            ListMenu(connection, list, place, work, rows)
        }
        if (categoryPage || connection.isLocal && part.category == "论文") {
            Row(Modifier.widthIn(max = Blue.listWidth).fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = Blue.margin), Arrangement.spacedBy(18.dp)) {
                val counts = if (part.category == "论文" && connection.isLocal) {
                    val changes by connection.changes.collectAsStateWithLifecycle()
                    key(connection, changes, stamp, part) {
                        androidx.compose.runtime.produceState<Pair<Int, Int>?>(null) {
                            value = try { connection.paperCounts(part) } catch (_: dev.sparkcloud.spark2.core.LocalLibrary.Problem) { null }
                        }.value
                    }
                } else null
                if (part.category == "论文") for ((name, format) in listOf("全部" to null, "有 PDF" to ShelfFilter.PaperFormat.PDF, "仅文字" to ShelfFilter.PaperFormat.TEXT)) {
                    val total = counts?.let { (all, pdf) ->
                        when (format) {
                            null -> all
                            ShelfFilter.PaperFormat.PDF -> pdf
                            ShelfFilter.PaperFormat.TEXT -> all - pdf
                        }
                    }
                    BrainTab(name, part.paperFormat == format, total) { place.open(part.copy(paperFormat = format)) }
                }
                if (part.category == "论文") PlainLink("导入") { place.over = Place.Over.PaperImport() }
                if (categoryPage) ListMenu(connection, list, place, work, rows)
            }
        }
        Rows(connection, list, place, rows, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(""); connection.refreshGuests() }, groupByDay = look.shelfByDay, empty = {
            when {
                state.filter.list == ShelfFilter.Collected.UNREAD -> Note("没有未读的文章。")
                part == ShelfFilter() -> Note("资料库还是空的。", "收录第一篇") { place.over = Place.Over.Add }
                else -> Note("这里还没有资料。")
            }
        }, show = { place.shelf = it.key }, above = {
            if (!connection.isLocal) item("offline shelf") { ShelfOfflineEntry(connection, place, unavailable = state.problem != null) }
        })
    }
}

/** How much there is in one part, as the overview says it. */
private fun count(part: ShelfFilter, facets: ShelfFacets): String? {
    val lists = facets.lists
    return when {
        part.fold != null -> return facets.groups.firstOrNull { it.name == part.fold?.id }?.let { "${it.count}篇" + if ((it.unread ?: 0) > 0) "，${it.unread}篇未读" else "" }
        part.source.isNotEmpty() -> facets.sources.firstOrNull { it.name == part.source }?.count
        part.category.isNotEmpty() -> facets.categories.firstOrNull { it.name == part.category || it.name.isEmpty() && part.category == ShelfFilter.UNCATEGORIZED }?.let { one ->
            return "${one.count}篇" + if ((one.unread ?: 0) > 0) "，${one.unread}篇未读" else ""
        }
        part.list == ShelfFilter.Collected.STARRED -> lists?.starred
        part.list == ShelfFilter.Collected.LATER -> lists?.later
        part.list == ShelfFilter.Collected.NOTES -> lists?.notes
        part.list == ShelfFilter.Collected.SHARED -> lists?.shared
        else -> return "${facets.total}篇" + if ((lists?.unread ?: 0) > 0) "，${lists?.unread}篇未读" else ""
    }?.let { "${it}篇" }
}

/** Searches one part of the library or all of it. */
@Composable
private fun SearchScreen(connection: Connection, place: Place, find: Place.Find, covered: Boolean, panel: Boolean = false) {
    val order = find.sorting
    val inShelf = place.tab == Place.Tab.SHELF && connection.isLocal && Spark.colors.isCloudPalette &&
        find.scope.list == ShelfFilter.Collected.ALL && find.scope.fold == null && find.scope.tag.isBlank() && find.scope.paperFormat == null
    val constrained = connection.isLocal && (find.scope.year != null || find.scope.month != null || find.scope.opened != null || find.scope.source.isNotBlank() ||
        order != dev.sparkcloud.spark2.core.ShelfOrder.NEWEST)
    val recent = find.words.isBlank() && !constrained && (!inShelf || find.scope.category.isBlank() && !find.browsing)
    val list = connection.search(find.scope, place.tab.name)
    val state by list.state.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val work = remember(list) { RowWork() }
    val words = find.words.trim()
    var opened by remember { mutableStateOf<List<ShelfItem>>(emptyList()) }
    val focus = state.items.take(FOCUS_LIMIT)
    if (inShelf && find.focused && focus.isNotEmpty()) {
        BackHandler(!covered && place.open == null) { find.focused = false; place.focusKey = null }
        FocusReading(place, connection, focus) { find.focused = false; place.focusKey = null }
        return
    }
    BackHandler(!covered) { place.endSearch() }
    LaunchedEffect(connection, changes) { opened = connection.opened() }
    LaunchedEffect(list, words, order, recent) {
        if (recent || list.answers(words, order) && !list.isStale) return@LaunchedEffect
        val isOther = words != list.state.value.query
        if (isOther) delay(300)
        list.reload(words, order)
        if (isOther) find.rows.scrollToItem(0)
    }
    val container = if (panel) Modifier.fillMaxSize() else Modifier.fillMaxSize().statusBarsPadding()
    Column(container, horizontalAlignment = Alignment.CenterHorizontally) {
        if (inShelf) BrainBlock {
            val count = if (state.loaded && state.query == words) "${state.items.size}篇" +
                if (state.hasMore || state.isCut) "以上" else "" else "书架"
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), Arrangement.spacedBy(16.dp), Alignment.CenterVertically) {
                Text(if (recent) "书架" else count, Modifier.weight(1f), style = Spark.note)
                if (!recent && state.query == words && !state.loading && focus.isNotEmpty()) FocusLink {
                    place.focusKey = focus.first().key
                    find.focused = true
                }
                PlainLink("选材") { place.over = Place.Over.Materials() }
            }
        }
        SearchField(find, showCancel = !panel) { place.endSearch() }
        if (inShelf) BrainBlock {
            ShelfCategories(find.scope.category) { category ->
                find.applyScope(find.scope.inDirectory(category).copy(source = ""), order)
            }
        }
        if (connection.isLocal && !find.filtering) BrainBlock {
            val label = listOfNotNull(find.scope.year?.toString(), find.scope.month?.let { "${it}月" }, find.scope.opened?.let { if (it) "已打开" else "未打开" }, find.scope.source.ifBlank { null },
                find.scope.list.takeIf { it != ShelfFilter.Collected.ALL }?.let { find.scope.title }).joinToString(" · ")
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                PlainLink("筛选与排序") { find.filtering = true }
                if (label.isNotEmpty()) Text(label, Modifier.weight(1f).padding(horizontal = 8.dp), style = Spark.note, maxLines = 1)
                if (constrained) PlainLink("清除筛选") { find.applyScope(find.cleared, dev.sparkcloud.spark2.core.ShelfOrder.NEWEST) }
            }
        }
        if (recent) LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
            if (opened.isNotEmpty()) item("opened") { SectionTitle("最近打开") }
            items(opened, { "opened ${it.key}" }) { ItemRow(connection, it, place = place) { place.show(it.key) } }
            if (look.searches.isNotEmpty()) {
                item("searches") { SectionTitle("最近搜索") { PlainLink("清除") { look.forgetSearches() } } }
                items(look.searches, { "search $it" }) { Entry(it) { find.words = it } }
            }
        } else if (state.query != words || !state.loaded || state.order != order) Box(Modifier.fillMaxWidth().padding(top = 40.dp), Alignment.TopCenter) { state.problem?.let { Inset { Note(it, "重试") { scope.launch { list.reload(words, order) } } } } ?: Working("正在搜索…") }
        else Rows(connection, list, place, find.rows, Modifier.weight(1f), today = false, work = work, covered = covered, head = "found", reload = { list.reload(words, order) }, empty = {
            if (constrained) Note("当前筛选范围没有结果，可清除筛选。") else Note("没有结果。已搜索标题、正文、划线和笔记。")
        }, show = {
            look.searched(state.query)
            place.open = it.key
        }, below = {
            if (find.scope != ShelfFilter()) item("wider") { Entry("搜索全部资料") { find.applyScope(ShelfFilter(), order) } }
        }) {
            item("found") {
                if (!inShelf || changes != state.change) SectionTitle(if (inShelf || state.items.isEmpty()) "" else "${state.items.size}篇" + if (state.hasMore || state.isCut) "以上" else "") {
                    if (!state.loading && changes != state.change) PlainLink("资料库有变化，重新搜索") { scope.launch { list.reload() } }
                }
            }
        }
    }
}

@Composable
fun SearchField(find: Place.Find, showCancel: Boolean = true, end: () -> Unit) {
    val focus = remember { FocusRequester() }
    val keyboard = LocalSoftwareKeyboardController.current
    LaunchedEffect(find) {
        if (!find.isNew) return@LaunchedEffect
        find.isNew = false
        focus.requestFocus()
        keyboard?.show()
    }
    val hint = if (find.isForTopics) "搜索主题" else "搜索" + if (find.scope == ShelfFilter(category = "报告")) "复盘报告" else if (find.scope == ShelfFilter()) "" else find.scope.title.let { if (it[0] < '\u0080') " $it" else it }
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp, vertical = 6.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        SearchCapsule(find.words, { find.words = it }, hint, Modifier.weight(1f).focusRequester(focus))
        if (showCancel) PlainLink("取消", end)
    }
}

@Composable
internal fun SearchCapsule(words: String, change: (String) -> Unit, hint: String, modifier: Modifier = Modifier) {
    val keyboard = LocalSoftwareKeyboardController.current
    BasicTextField(
        value = words, onValueChange = change,
        modifier = modifier.semantics { contentDescription = hint },
        singleLine = true, textStyle = Spark.body.copy(color = Spark.colors.ink),
        cursorBrush = SolidColor(Spark.colors.accent),
        keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search),
        keyboardActions = KeyboardActions(onSearch = { keyboard?.hide() }),
    ) { input ->
        val empty = words.isEmpty()
        val compact = Spark.colors.isCloudPalette
        val field = if (compact) Modifier.brainSearchSurface()
        else Modifier.clip(CircleShape).background(Spark.colors.side)
        Row(Modifier.fillMaxWidth().then(field)
            .heightIn(min = if (compact) 48.dp else Blue.BAR.dp).padding(start = if (compact) 10.dp else 16.dp, end = if (!empty) 0.dp else if (compact) 10.dp else 16.dp),
            Arrangement.spacedBy(if (compact) 8.dp else 10.dp), Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.search), null, Modifier.size(if (compact) 18.dp else 21.dp), Spark.colors.muted)
            Box(Modifier.weight(1f), contentAlignment = Alignment.CenterStart) {
                if (empty) Text(hint, color = Spark.colors.muted, style = Spark.body, maxLines = 1, overflow = TextOverflow.Ellipsis)
                input()
            }
            if (!empty) IconButton({ change("") }) {
                Icon(painterResource(R.drawable.clear), "清空", Modifier.size(18.dp), Spark.colors.muted)
            }
        }
    }
}

/** Blue words that do something, beside a title. */
@Composable
fun PlainLink(text: String, run: () -> Unit) =
    Box(Modifier.clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp), Alignment.CenterEnd) { Text(text, color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium) }

@Composable
fun Choice(title: String, on: Boolean, choose: () -> Unit) =
    Box(Modifier.heightIn(min = 48.dp).selectable(on, role = Role.Tab, onClick = choose).padding(vertical = 5.dp).chip(on).heightIn(min = 38.dp).padding(horizontal = 14.dp), Alignment.Center) {
        Text(title, color = if (on) Spark.colors.accent else Spark.colors.ink, style = Spark.note, fontWeight = if (on) FontWeight.Medium else FontWeight.Normal)
    }

/** A small round button. */
@Composable
fun Pill(title: String, name: String = title, run: () -> Unit) =
    Box(Modifier.clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp).semantics { contentDescription = name }, Alignment.Center) {
        Box(Modifier.chip(true).heightIn(min = 38.dp).padding(horizontal = 16.dp), Alignment.Center) { Text(title, color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium) }
    }

@Composable
fun Inset(content: @Composable () -> Unit) = Box(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp, vertical = 8.dp)) { content() }

@Composable
fun SectionTitle(title: String, end: @Composable () -> Unit = {}) =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 14.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Text(title, Modifier.semantics { heading() }, style = Spark.heading)
        end()
    }
