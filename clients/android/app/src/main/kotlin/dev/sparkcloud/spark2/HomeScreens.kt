package dev.sparkcloud.spark2

import dev.sparkcloud.spark2.core.hasDiscussions

import androidx.compose.runtime.DisposableEffect
import androidx.activity.compose.BackHandler
import dev.sparkcloud.spark2.core.Research
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import dev.sparkcloud.spark2.core.ResourceKind
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.statusBars
import androidx.compose.ui.layout.layout
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.foundation.text.appendInlineContent
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontSynthesis
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import androidx.compose.ui.text.style.LineBreak
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import dev.sparkcloud.spark2.core.Arrival
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Edition
import dev.sparkcloud.spark2.core.ShelfFacets
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.arrivals
import dev.sparkcloud.spark2.core.edition
import dev.sparkcloud.spark2.core.topicCount
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.RowScope
import androidx.compose.runtime.key
import dev.sparkcloud.spark2.core.ResearchProject

/** A row of a page below its blue top, at most as wide as the others. */
@Composable
private fun Modifier.row() = widthIn(max = Blue.widest).fillMaxWidth()

@Composable
private fun sectionStyle() = if (Spark.colors.isCloudPalette) Spark.heading.copy(fontSize = 18.sp, lineHeight = 24.sp) else Spark.heading

private fun LazyListScope.section(
    rows: LazyListState, key: String, title: String, first: Boolean = false, count: Int? = null, end: @Composable () -> Unit = {},
) = item(key) {
    val gap = if (first) 20.dp else 14.dp
    val edge = if (LocalPinnedHeader.current > 0.dp) 0 else WindowInsets.statusBars.getTop(LocalDensity.current)
    // The pinned title reserves its own space. Hide the label and action as a
    // unit if only a fragment of the row remains at the viewport edge.
    val wholeRow = if (!Spark.colors.isCloudPalette) Modifier else Modifier.layout { measurable, constraints ->
        val row = measurable.measure(constraints)
        layout(row.width, row.height) {
            val position = rows.layoutInfo.visibleItemsInfo.firstOrNull { it.key == key }
            if (position != null && position.offset + gap.roundToPx() >= edge) row.placeRelative(0, 0)
        }
    }
    Row(Modifier.row().padding(start = Blue.margin + Blue.opticalInset, end = Blue.margin)
        .padding(top = gap).then(wholeRow).heightIn(min = 40.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Row(horizontalArrangement = Arrangement.spacedBy(7.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.semantics { heading() }, style = sectionStyle())
            if (count != null) Text(count.toString(), color = Spark.colors.muted, style = Spark.status)
        }
        end()
    }
}

/** One rounded ground for a few lines. */
@Composable
private fun Card(content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.row().padding(horizontal = Blue.margin).clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft), content = content)

@Composable
private fun CardRow(title: String, detail: String = "", isLast: Boolean = false, open: () -> Unit) = Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = Blue.cardInset)) {
    Row(Modifier.fillMaxWidth().heightIn(min = 50.dp), Arrangement.spacedBy(11.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = Spark.strongRow, maxLines = 2, overflow = TextOverflow.Ellipsis)
        if (detail.isNotEmpty()) Text(detail, color = Spark.colors.muted, style = Spark.status)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
    }
    if (!isLast) HorizontalDivider(color = Spark.colors.rule)
}

// The same article and research rows also appear on full-width lists outside Today.
internal enum class RowSurface {
    LIST, CARD, CARD_END;

    val inset: androidx.compose.ui.unit.Dp
        @Composable get() = when {
            this == LIST -> if (Spark.colors.isCloudPalette) Blue.margin else 21.dp
            Spark.colors.isCloudPalette -> Blue.opticalInset
            else -> Blue.cardInset
        }
}

internal val LocalRowSurface = staticCompositionLocalOf { RowSurface.LIST }

@Composable
internal fun RowDivider() {
    if (LocalRowSurface.current != RowSurface.CARD_END) HorizontalDivider(color = Spark.colors.rule)
}

/** Keep each item lazy and independently keyed, rounding only the two ends of the group. */
private fun <T> LazyListScope.cardRows(rows: List<T>, key: (T) -> Any, content: @Composable (T) -> Unit) {
    itemsIndexed(rows, key = { _, row -> key(row) }) { index, row ->
        val top = if (index == 0) 16.dp else 0.dp
        val last = index == rows.lastIndex
        val bottom = if (last) 16.dp else 0.dp
        Box(Modifier.row().padding(horizontal = Blue.margin)
            .then(if (Spark.colors.isCloudPalette) Modifier else Modifier.clip(RoundedCornerShape(top, top, bottom, bottom)).background(Spark.colors.soft))) {
            CompositionLocalProvider(LocalRowSurface provides if (last) RowSurface.CARD_END else RowSurface.CARD) {
                content(row)
            }
        }
    }
}

// 今天

@OptIn(ExperimentalMaterial3Api::class, ExperimentalFoundationApi::class)
@Composable
fun Today(connection: Connection, place: Place, covered: Boolean) {
    val session = session
    val taskService by session.connection.collectAsStateWithLifecycle()
    val list = connection.today
    val scope = rememberCoroutineScope()
    val work = remember(connection) { RowWork() }
    val picked = work.picked
    DisposableEffect(place, picked != null) {
        place.picking = picked != null
        onDispose { place.picking = false }
    }
    BackHandler(!covered && picked != null) { work.picked = null }
    val folded = connection.folded
    val names = folded?.names?.collectAsStateWithLifecycle()?.value.orEmpty()
    val rules = folded?.rules?.collectAsStateWithLifecycle()?.value.orEmpty()
    // While several are chosen, every row is an article of its own.
    val folds = picked == null && (names.isNotEmpty() || rules.isNotEmpty())
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val picks by connection.picks.collectAsStateWithLifecycle()
    val later by connection.list(LATER).state.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val shown by list.state.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val asksLibrary = asksForLibrarySync(session)
    var begun by remember(connection) { mutableStateOf<List<ShelfItem>>(emptyList()) }
    var arrived by remember(connection) { mutableStateOf(connection.lately) }
    var edition by remember(connection) { mutableStateOf<Edition?>(null) }
    val brain = Spark.colors.isCloudPalette
    val hasInlinePicks = brain || place.isRoomy || place.shape == Shape.OPEN
    // It may have been read to its end or moved to the trash.
    LaunchedEffect(connection, stamp, changes, shown.items, place.today, hasInlinePicks, names, rules) {
        begun = connection.begun().ifEmpty { listOfNotNull(connection.resumed()) }
        arrived = connection.arrivals()
        edition = connection.edition()
        if (hasInlinePicks) connection.pick()
    }
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    LaunchedEffect(list) { if (!list.state.value.loaded) list.reload() }
    val unread = facets.value?.lists?.unread
    // The unfolded menu leaves room for recommendations in the main list.
    val tracking = trackStore()
    val watch = if (connection.isLocal) session.library?.watch else null
    val follows = tracking.topics.filterNot { tracking.flag("off/$it") }.toSet()
    val watched = watch?.state?.collectAsStateWithLifecycle()?.value
    val owner = LocalLifecycleOwner.current
    LaunchedEffect(owner, watch, changes, follows, java.time.LocalDate.now()) {
        owner.repeatOnLifecycle(Lifecycle.State.RESUMED) { watch?.check(follows) }
    }
    var allFound by remember(connection) { mutableStateOf(false) }
    val found = watched?.rows.orEmpty().filterNot { it.material == edition?.item?.id }
    val watching = found.map { ShelfItem.Key(ResourceKind.DOC, it.material) }.toSet()
    val resumes = begun.filterNot { it.key in watching }
    val laterRows = later.items.filterNot { it.key in watching }.take(3)
    val recommendations = if (hasInlinePicks) picks.orEmpty().filter { !brain || tracking.allows(it.item) } else emptyList()
    val chosen = recommendations.filterNot { it.item.key in watching }
    val swap: @Composable () -> Unit = {
        if (recommendations.isNotEmpty() && (unread ?: 0) > 3) PlainLink("换一批") { scope.launch { connection.pick(others = true) } }
    }
    val isDone = unread == 0 && (facets.value?.total ?: 0) > 0
    LaunchedEffect(isDone, stamp) { if (isDone) connection.list(LATER).let { if (!it.state.value.loaded || it.isStale) it.reload() } }
    val isEmpty = shown.loaded && shown.items.isEmpty()
    val focusItems = remember(begun, edition, shown.items) {
        (begun + listOfNotNull(edition?.item) + shown.items).distinctBy { it.key }.take(FOCUS_LIMIT)
    }
    // A library of its own is read at once. Its rows are not shown one by one first.
    val news: List<Arrival> = (arrived ?: if (connection.isLocal) emptyList() else shown.items.map { Arrival.Article(it) })
        .filterNot { it is Arrival.Article && it.item.key in watching }
    val asks = session.episodes != null && connection.isLocal
    val research = research
    RefreshResearch(research)
    val researchState = research?.state?.collectAsStateWithLifecycle()?.value
    val reviews = researchState?.reviews.orEmpty()
    val feeds = session.subscriptions?.state?.collectAsStateWithLifecycle()?.value
    val hasPlan = feeds?.feeds.orEmpty().any { !it.paused } || researchState?.tasks.orEmpty().isNotEmpty() ||
        researchState?.projects.orEmpty().any { tracking.watching(it.id) }
    var pulled by remember { mutableStateOf(false) }
    val buttons: @Composable RowScope.() -> Unit = {
        PictureButton(R.drawable.search, "搜索") { place.search() }
        PictureButton(R.drawable.add, "收录") { place.over = Place.Over.Add }
    }
    if (brain && place.focusKey != null && focusItems.isNotEmpty()) {
        FocusReading(place, connection, focusItems)
        return
    }
    BluePage(place.todayRows, covered, "今天", buttons, pageTitle = {
        val date = java.time.LocalDate.now()
        BrainPageTitle("${date.monthValue} 月 ${date.dayOfMonth} 日", focus = focusItems.firstOrNull()?.let { item -> { place.focusKey = item.key } })
    }) {
        PullToRefreshBox(pulled, {
            pulled = true
            // Goes on by itself when the person leaves the page.
            session.work { session.subscriptions?.check() }
            scope.launch {
                try { list.reload(); connection.refreshGuests(); research?.load(); arrived = connection.arrivals(); watch?.check(follows) } finally { pulled = false }
            }
        }, Modifier.fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), place.todayRows, contentPadding = PaddingValues(bottom = if (picked == null) LocalRoom.current else 100.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                item("top") {
                    if (brain) {
                        BrainToday(place, edition, reviews.firstOrNull(), isEmpty, hasPlan) {
                            Status(connection, place, unread?.takeUnless { isEmpty }?.let { if (it > 0) "${it}篇未读" else "全部已读" }, hasBrief = edition?.kind == Edition.Kind.BRIEF, showDate = false)
                        }
                        TrackingToday(place, session, tracking, shown.items.filterNot { it.key in watching }, edition != null || reviews.isNotEmpty())
                        ReviewReminder(place)
                        RecentReceipt(place)
                        if (asks && !isEmpty) BrainBlock { PlainLink("提问，或交代一件事") { place.tidy() } }
                    } else BlueTop("今天", buttons, bar = if (asks) ({ BlueField("提问，或交代一件事", send = true) { place.tidy() } }) else null) {
                        Status(connection, place, if (isEmpty) "暂无资料" else unread?.let { if (it > 0) "${it}篇未读" else "全部已读" }, hasBrief = edition?.kind == Edition.Kind.BRIEF)
                        Box(Modifier.weight(1f).fillMaxWidth().padding(top = 8.dp, bottom = 8.dp).clipToBounds()) {
                            if (isEmpty) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Text("还没有资料", color = Spark.colors.ink, style = Spark.heading)
                                Text("点＋添加订阅、链接或随手记，也可以在别的应用里点「分享」收录。", color = Spark.colors.muted, style = Spark.status)
                            } else edition?.let { found ->
                                val kind = when (found.kind) {
                                    Edition.Kind.BRIEF -> "今日简报"
                                    Edition.Kind.HIGHLIGHT -> "最近的划线"
                                    Edition.Kind.NOTE -> "最近的随手记"
                                }
                                CardWords(found.words.ifEmpty { found.item.title }, found.kind == Edition.Kind.BRIEF, Modifier.fillMaxWidth()
                                    .clickable(onClickLabel = if (found.kind == Edition.Kind.BRIEF) "打开今日简报" else "打开这一篇", role = Role.Button) { place.today = found.item.key }
                                    .semantics { stateDescription = kind })
                            }
                        }
                    }
                }
                taskService?.takeIf { it.tasks.available }?.let { remote -> item("serviceJobs") { TaskProgress(remote, place, covered) } }
                shown.problem?.let { item("problem") { Inset { Note(it, "重新读取") { scope.launch { list.reload() } } } } }
                if (asksLibrary) item("sync") { Inset { LibrarySyncQuestion(session) } }
                if (isEmpty && !brain) {
                    section(place.todayRows, "begin", "开始", first = true)
                    item("begin feed") { Entry("添加订阅", R.drawable.feed, overview = true) { place.want = Place.Want.FEED; place.over = Place.Over.Feeds() } }
                    item("begin link") { Entry("粘贴链接", R.drawable.link, overview = true) { place.want = Place.Want.LINK; place.over = Place.Over.Add } }
                    item("begin note") { Entry("新建随手记", R.drawable.pen, overview = true) { place.want = Place.Want.NOTE; place.over = Place.Over.Add } }
                }
                if (resumes.isNotEmpty()) {
                    section(place.todayRows, "begun title", "继续阅读", first = true)
                    cardRows(resumes, { "begun ${it.key}" }) { item -> Resumed(connection, item) { place.today = item.key } }
                }
                val count = found.size + chosen.size
                if (brain || found.isNotEmpty() || watched?.problem != null) {
                    section(place.todayRows, "picks", "值得关注", count = count) {
                        Row(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                            swap()
                            PlainLink("管理关注") { place.openTracking(TrackPage.FOLLOW) }
                        }
                    }
                    if (shown.loaded && count == 0) item("watch empty") { Inset { Meta("还没有关注项。可从「管理关注」恢复。") } }
                    if (watch != null) cardRows(if (allFound) found else found.take(3), { "watch ${it.id}" }) { row ->
                        var menu by remember { mutableStateOf(false) }
                        Column(Modifier.fillMaxWidth().combinedClickable(role = Role.Button, onLongClickLabel = "更多操作", onLongClick = { menu = true }) {
                            session.work { watch.decide(row) }
                            place.today = ShelfItem.Key(ResourceKind.DOC, row.material)
                        }.padding(horizontal = LocalRowSurface.current.inset, vertical = 14.dp), Arrangement.spacedBy(6.dp)) {
                            Meta(if (row.correction) "有更正" else "新资料")
                            Text(row.title, style = Spark.strongRow)
                            Meta(row.words)
                            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                                DropdownMenuItem(text = { Text("已阅") }, onClick = {
                                    menu = false
                                    session.work { watch.decide(row) }
                                })
                                DropdownMenuItem(text = { Text("明天再看") }, onClick = {
                                    menu = false
                                    val zone = java.time.ZoneId.systemDefault()
                                    val until = java.time.LocalDate.now(zone).plusDays(1).atStartOfDay(zone).toEpochSecond()
                                    session.work { watch.decide(row, until) }
                                })
                            }
                        }
                    }
                    if (found.size > 3) item("watch more") {
                        Inset { PlainLink(if (allFound) "收起" else "全部${found.size}条") { allFound = !allFound } }
                    }
                    watched?.problem?.let { item("watch problem") { Inset { Note(it) } } }
                } else if (chosen.isNotEmpty()) section(place.todayRows, "picks", "推荐", end = swap)
                if (chosen.isNotEmpty()) {
                    cardRows(chosen, { "pick ${it.item.key}" }) { pick -> ItemRow(connection, pick.item, Listed(reason = pick.reason), work, place) { place.today = pick.item.key } }
                }
                if ((brain || place.isRoomy) && reviews.isNotEmpty()) {
                    section(place.todayRows, "reviews", "研究复核")
                    cardRows(reviews, { "review ${it.first.id}" }) { (project, due) -> ReviewRow(project.name, due, project.reviews.size) { place.look(Side.Judgement(project.id, due.id)) } }
                }
                if (isDone && laterRows.isNotEmpty()) {
                    section(place.todayRows, "later title", "稍后再读", first = resumes.isEmpty()) { PlainLink("全部") { place.open(LATER) } }
                    cardRows(laterRows, { "later ${it.key}" }) { ItemRow(connection, it, work = work, place = place) { place.today = it.key } }
                }
                if (news.isNotEmpty()) {
                    section(place.todayRows, "new title", "新到", first = resumes.isEmpty()) { PlainLink("全部") { place.open(ShelfFilter()) } }
                    cardRows(news, { "new ${it.id}" }) { one ->
                        when (one) {
                            is Arrival.Article -> if (folds && folded?.holds(one.item) == true) folded.rule(one.item).let { rule ->
                                FoldedRow(connection, one.item, rule, place) { place.open(if (rule != null) ShelfFilter(fold = rule) else ShelfFilter(source = one.item.source.orEmpty())) }
                            } else ItemRow(connection, one.item, Listed(), work, place) { place.today = one.item.key }
                            is Arrival.Batch -> BatchRow(one) { if (connection.isLocal) place.gather(one.category, one.name) else place.open(ShelfFilter(category = one.category, source = one.name)) }
                        }
                    }
                }
            }
        }
        if (picked != null) {
            val rows = chosen.map { it.item } + laterRows + news.mapNotNull { (it as? Arrival.Article)?.item }
            Box(Modifier.align(Alignment.BottomCenter)) { PickedBar(connection, rows.distinctBy { it.key }.map(connection::merged), work, place) }
        }
    }
}

private val DISC = Regex("\\[(\\d{1,3})\\]")

/** Four lines on the blue. The numbers of the sources of a brief, [hasSources], stand as small discs, and where the lines do not fit, the letters shrink a little first. */
@Composable
private fun CardWords(words: String, hasSources: Boolean, modifier: Modifier) {
    var small by remember(words) { mutableStateOf(false) }
    // Brackets with a number in the person's own words stay as they are.
    val marks = if (hasSources) DISC.findAll(words).toList() else emptyList()
    val text = buildAnnotatedString {
        var at = 0
        for (found in marks) {
            append(words.substring(at, found.range.first))
            appendInlineContent(found.groupValues[1], found.groupValues[1])
            at = found.range.last + 1
        }
        append(words.substring(at))
    }
    val size = if (small) 15.sp else 17.sp
    val discs = marks.map { it.groupValues[1] }.distinct().associateWith { number ->
        InlineTextContent(Placeholder(1.25.em, 1.em, PlaceholderVerticalAlign.TextCenter)) {
            Box(Modifier.padding(horizontal = 1.dp).fillMaxSize().background(Spark.colors.ink.copy(alpha = 0.22f), CircleShape), Alignment.Center) {
                Text(number, color = Spark.colors.ink, fontSize = 10.sp, lineHeight = 10.sp, fontWeight = FontWeight.Medium)
            }
        }
    }
    Text(text, modifier, Spark.colors.ink, fontSize = size, lineHeight = if (small) 22.sp else 25.sp, maxLines = 4, overflow = TextOverflow.Ellipsis, inlineContent = discs,
         onTextLayout = { if (it.hasVisualOverflow) small = true })
}

private val LATER = ShelfFilter(list = ShelfFilter.Collected.LATER)

/** What one meeting or programme brought stands as one line, which opens it. */
@Composable
private fun BatchRow(batch: Arrival.Batch, open: () -> Unit) = Column(Modifier.row().clickable(role = Role.Button, onClick = open).padding(horizontal = LocalRowSurface.current.inset)) {
    Column(Modifier.padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(6.dp)) {
        Text(batch.name + "，新增" + batch.count + if (batch.category == "会议") "个议题" else "期", style = Spark.strongRow, maxLines = 4, overflow = TextOverflow.Ellipsis)
        Row { Text(batch.category, Modifier.weight(1f), Spark.colors.muted, style = Spark.meta); Meta(shortDay(batch.updated)) }
    }
    RowDivider()
}

/** An article that was left in the middle, and how far it was read. */
@Composable
private fun Resumed(connection: Connection, item: ShelfItem, show: () -> Unit) {
    val part = (connection.part(item) * 100).toInt().let { if (connection.part(item) > 0) it.coerceIn(1, 100) else 0 }
    Column(Modifier.row().clickable(role = Role.Button, onClick = show).padding(horizontal = LocalRowSurface.current.inset).semantics(mergeDescendants = true) {}) {
        Row(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(vertical = 10.dp),
            Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            Text(item.title, Modifier.weight(1f), style = Spark.row, maxLines = 4, overflow = TextOverflow.Ellipsis)
            if (part > 0) Meta("读到$part%")
        }
        RowDivider()
    }
}

// 书架

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ShelfOverview(connection: Connection, place: Place, covered: Boolean) {
    val session = session
    val state by connection.facets.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    LaunchedEffect(connection, stamp) { connection.facets.load() }
    val square = publicSquare
    val vault = (LocalContext.current.applicationContext as SparkApp).vault
    val locked by vault.state.collectAsStateWithLifecycle()
    LaunchedEffect(vault) { vault.look() }
    var topics by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(connection, stamp) { topics = connection.topicCount() }
    var pulled by remember { mutableStateOf(false) }
    val facets = state.value
    val lists = facets?.lists?.takeIf { connection.hasLists }
    val buttons: @Composable RowScope.() -> Unit = { PictureButton(R.drawable.add, "收录") { place.over = Place.Over.Add } }
    val cloud = cloudWords(connection)
    val brain = Spark.colors.isCloudPalette
    val list = connection.shelf
    val order = (LocalContext.current.applicationContext as SparkApp).look.shelfOrder
    val work = remember(list) { RowWork() }
    LaunchedEffect(list, order, stamp, brain) {
        if (brain && (!list.answers("", order) || list.isStale)) list.reload("", order)
    }
    val shelfState by list.state.collectAsStateWithLifecycle()
    val candidates = if (brain && shelfState.loaded && shelfState.query.isEmpty()) shelfState.items else emptyList()
    if (brain && place.shelfQueue.isNotEmpty() && place.focusKey != null) {
        if (shelfState.loading || !shelfState.loaded && shelfState.problem == null) {
            BackHandler(!covered && place.open == null) { place.focusKey = null }
            Working("正在读取…")
        }
        else FocusReading(place, connection, place.shelfQueue.mapNotNull { key -> candidates.firstOrNull { it.key == key } })
        return
    }
    BluePage(place.shelfRows, covered, "书架", buttons, pageTitle = { BrainShelfHead(place, facets, connection.isLocal, candidates) }) {
        if (brain) {
            Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
                Rows(connection, list, place, place.shelfRows, Modifier.weight(1f), today = false, work = work,
                    covered = covered, reload = { list.reload("", order); connection.facets.load(); connection.refreshGuests() },
                    empty = {
                        if (facets?.total == 0) Note("资料库还是空的。", "收录第一篇") { place.over = Place.Over.Add }
                        else Note("暂无可展示的文章。节目总结和大会总结可在播客或会议中查看。")
                    },
                    show = { place.shelf = it.key }, groupByDay = (LocalContext.current.applicationContext as SparkApp).look.shelfByDay,
                    above = {
                        item("brain-head") {
                            BrainShelfSearch(place, connection.isLocal)
                            BrainBlock {
                                Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                                    PlainLink("全部资料") { place.open(ShelfFilter()) }
                                    PlainLink("收藏与分类") { place.libraryExpanded = !place.libraryExpanded }
                                    ListMenu(connection, list, place, work, place.shelfRows)
                                }
                            }
                        }
                        if (place.libraryExpanded || facets?.total == 0) item("library-links") {
                            Card {
                                if (lists != null) {
                                    CardRow("星标", "${lists.starred}篇") { place.open(ShelfFilter(list = ShelfFilter.Collected.STARRED)) }
                                    CardRow("稍后再读", "${lists.later}篇") { place.open(ShelfFilter(list = ShelfFilter.Collected.LATER)) }
                                }
                                if (connection.isLocal) {
                                    CardRow("保险箱", if (locked.isOpen) "已打开" else "已锁定") { place.over = Place.Over.Vault }
                                    CardRow("主题", topics?.toString().orEmpty()) { place.look(Side.Topics) }
                                }
                                facets?.categories?.filter { it.name !in LISTED + GATHERED }?.forEach { entry ->
                                    val filter = ShelfFilter(category = entry.name.ifEmpty { ShelfFilter.UNCATEGORIZED })
                                    CardRow(filter.title, "${entry.count}篇") { place.open(filter) }
                                }
                                CardRow("报告") { place.open(ShelfFilter(category = "报告")) }
                                if (cloud != null) CardRow("云端", cloud) { place.open(ShelfFilter(list = ShelfFilter.Collected.CLOUD)) }
                                if (cloud != null || (lists?.shared ?: 0) > 0) CardRow("别人分享") { place.open(ShelfFilter(list = ShelfFilter.Collected.SHARED)) }
                                if (square != null) CardRow("公共订阅与广场") { place.look(Side.Public.LATEST) }
                                CardRow("废纸篓", isLast = true) { place.over = Place.Over.Trash }
                            }
                        }
                        if (!connection.isLocal) item("offline") { ShelfOfflineEntry(connection, place, state.problem != null) }
                    })
            }
        } else PullToRefreshBox(pulled, {
            pulled = true
            scope.launch { try { connection.facets.load(); connection.refreshGuests() } finally { pulled = false } }
        }, Modifier.fillMaxSize()) {
            LazyColumn(Modifier.fillMaxSize(), place.shelfRows, contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
                item("top") {
                    BlueTop("书架", buttons, tileSummary = {
                        if (facets != null && Spark.colors.isCloudPalette) {
                            val summary = remember(facets.total, lists?.unread) {
                                shelfSummary(facets.total, lists?.unread)
                            }
                            Text(summary, color = Spark.colors.muted, style = Spark.status,
                                maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                    }, bar = { BlueField("搜索", R.drawable.search) { place.search() } }) {
                        val tiles = buildList {
                            if (connection.hasLists) add(TileData("星标", R.drawable.star, lists?.starred?.toString().orEmpty()) { place.open(ShelfFilter(list = ShelfFilter.Collected.STARRED)) })
                            if (connection.isLocal) add(TileData("保险箱", R.drawable.lock, if (locked.isOpen) "${locked.count ?: 0}" else if (locked.count != null) "已锁定" else "") { place.over = Place.Over.Vault })
                            // Meetings and programmes are parts of their own.
                            GATHERED.zip(listOf(R.drawable.meeting, R.drawable.podcast)).forEach { (name, icon) ->
                                val filter = ShelfFilter(category = name)
                                add(TileData(name, icon, facets?.let { words(it, filter) }.orEmpty()) { place.open(filter) })
                            }
                        }
                        val rowGap = if (Spark.colors.isCloudPalette && !Blue.wide) 10.dp else 14.dp
                        Column(verticalArrangement = Arrangement.spacedBy(rowGap)) {
                            tiles.chunked(2).forEach { pair ->
                                Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(10.dp)) {
                                    pair.forEach { PaperTile(it.title, it.icon, it.words, Modifier.weight(1f), run = it.open) }
                                    if (pair.size < 2) Spacer(Modifier.weight(1f))
                                }
                            }
                        }
                    }
                }
                if (!connection.isLocal) item("offline shelf") { ShelfOfflineEntry(connection, place, unavailable = state.problem != null) }
                state.problem?.let { item("problem") { Inset { Note(it, "重试") { scope.launch { connection.facets.load() } } } } }
                if (facets != null) {
                    section(place.shelfRows, "categories", "分类", first = true) {
                        if (!Spark.colors.isCloudPalette) Meta("共${facets.total}篇")
                    }
                    // These always stand at the same place. Others come only when there is something in them.
                    val names = LISTED + facets.categories.filter { it.name !in LISTED && it.name !in GATHERED }.sortedBy { it.name.isEmpty() }.map { it.name }
                    item("card") {
                        Card {
                            // What was put aside stands first among them.
                            if (lists != null) CardRow("稍后再读", "${lists.later}篇") { place.open(ShelfFilter(list = ShelfFilter.Collected.LATER)) }
                            names.forEach { name ->
                                val filter = ShelfFilter(category = name.ifEmpty { ShelfFilter.UNCATEGORIZED })
                                CardRow(filter.title, words(facets, filter)) { place.open(filter) }
                            }
                            CardRow("全部资料", "${facets.total}篇", isLast = true) { place.open(ShelfFilter()) }
                        }
                    }
                }
                // What a service adds lies under the categories.
                val shared = lists?.shared ?: 0
                if (cloud != null || shared > 0) item("joined") {
                    Pair2 {
                        if (cloud != null) PaperTile("云端", R.drawable.cloud, cloud, Modifier.weight(1f), isOffline = cloud == "离线") { place.open(ShelfFilter(list = ShelfFilter.Collected.CLOUD)) }
                        PaperTile(ShelfFilter(list = ShelfFilter.Collected.SHARED).title, R.drawable.people, "$shared", Modifier.weight(1f)) { place.open(ShelfFilter(list = ShelfFilter.Collected.SHARED)) }
                        if (cloud == null) Spacer(Modifier.weight(1f))
                    }
                }
                if (square != null) item("more") {
                    Box(Modifier.padding(top = 16.dp)) { Card { CardRow("公共订阅与广场", isLast = true) { place.look(Side.Public.LATEST) } } }
                }
                // At the bottom, what is not a part of the shelf.
                item("others") {
                    Pair2 {
                        if (connection.isLocal) PaperTile("主题", R.drawable.review_topic, topics?.toString().orEmpty(), Modifier.weight(1f)) { place.look(Side.Topics) }
                        PaperTile("废纸篓", R.drawable.trash, "", Modifier.weight(1f)) { place.over = Place.Over.Trash }
                        if (!connection.isLocal) Spacer(Modifier.weight(1f))
                    }
                }
            }
            if (state.loading && facets == null) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
}

internal fun shelfSummary(total: Int, unread: Int?): String {
    if (total == 0) return "暂无资料"
    val format = java.text.NumberFormat.getIntegerInstance(java.util.Locale.CHINA)
    val count = "共${format.format(total)}篇资料"
    return when (unread) {
        null -> count
        0 -> "$count · 全部已读"
        else -> "$count · ${format.format(unread)}篇未读"
    }
}

private class TileData(val title: String, val icon: Int, val words: String, val open: () -> Unit)

/** What is said of a category: what is unread in it, else how much it holds. */
private fun words(facets: ShelfFacets, filter: ShelfFilter): String {
    val count = facets.categories.firstOrNull { it.name == if (filter.category == ShelfFilter.UNCATEGORIZED) "" else filter.category }
    val unread = count?.unread ?: 0
    return if (unread > 0) "${unread}篇未读" else if (count == null) "无" else "${count.count}篇"
}

/** Two buttons beside each other, under the card of the categories. */
@Composable
private fun Pair2(content: @Composable RowScope.() -> Unit) =
    Row(Modifier.row().padding(horizontal = Blue.margin).padding(top = 16.dp), Arrangement.spacedBy(10.dp), content = content)

// 复盘

/** What stands on the blue of 「复盘」: a name, what is to be said of it, and the large words. */
private class Lead(val name: String, val note: String, val words: String, val below: String = "", val isDue: Boolean = false, val open: (() -> Unit)? = null)

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ReviewOverview(connection: Connection, place: Place, covered: Boolean) {
    DisposableEffect(place, connection) { onDispose { place.verdict = null } }
    val session = session
    val research = research
    RefreshResearch(research)
    val scope = rememberCoroutineScope()
    val study = research?.state?.collectAsStateWithLifecycle()?.value
    val service by session.connection.collectAsStateWithLifecycle()
    val back = rememberLookBack(connection)
    val projects = study?.projects
    val firstProject = projects?.firstOrNull()
    val newProject = { place.over = Place.Over.NewProject() }
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val reports = connection.list(ShelfFilter(category = "报告"))
    val written by reports.state.collectAsStateWithLifecycle()
    LaunchedEffect(reports, stamp) { if (!reports.state.value.loaded || reports.isStale) reports.reload() }
    val rows = place.reviewRows
    val lead = when {
        research == null && service == null -> Lead("研究项目", "去连接 ›", "写下一个判断，用读过的文章检验它") { place.tab = Place.Tab.MINE }
        research == null -> Lead("研究项目", "暂不可用", "写下一个判断，用读过的文章检验它")
        study?.reviews?.isNotEmpty() == true -> study.reviews.first().let { (project, due) ->
            val waiting = study.agenda.sumOf { it.reviews.size }
            Lead(project.name, if (waiting > 1) "今天复核1/$waiting" else "今天复核", due.label, isDue = true) { place.look(Side.Judgement(project.id, due.id)) }
        }
        firstProject != null -> Lead(firstProject.name, "${shortDay(firstProject.updated)}更新", firstProject.topic) { place.look(Side.Project(firstProject.id)) }
        projects != null -> Lead("本机研究", "", "想查证什么问题？")
        study?.problem != null -> Lead("研究项目", "重试", study.problem.orEmpty()) { scope.launch { research.load() } }
        else -> Lead("研究项目", "", "正在读取…")
    }
    // How much speaks for and against the judgement that waits.
    val counts = study?.reviews?.firstOrNull()?.let { (project, due) -> research?.let { evidenceLine(it, project.id, due.id) } }.orEmpty()
    val brain = Spark.colors.isCloudPalette
    val buttons: @Composable RowScope.() -> Unit = {
        if (!brain && firstProject != null) PlainLink("新建", newProject)
        PictureButton(R.drawable.search, "搜索") { place.search() }
    }
    BluePage(rows, covered, "复盘", buttons, pageTitle = {
        BrainPageTitle("研究主题", if (firstProject != null) "新建" else null, run = newProject)
    }) {
        LazyColumn(Modifier.fillMaxSize(), rows, contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
            item("top") {
                if (brain) BrainBlock {
                    if (lead.isDue) Text("待复核", color = Spark.colors.warm, style = Spark.meta)
                    Column(Modifier.fillMaxWidth().then(lead.open?.let { Modifier.clickable(role = Role.Button, onClick = it) } ?: Modifier)
                        .padding(vertical = 12.dp), Arrangement.spacedBy(8.dp)) {
                        Text(lead.name, color = Spark.colors.muted, style = Spark.note)
                        Text(lead.words, style = if (lead.isDue) brainHeadline(place) else Spark.heading, color = Spark.colors.ink)
                        if (lead.isDue && counts.isNotEmpty()) Meta(counts)
                    }
                    study?.reviews?.firstOrNull()?.let { (project, due) ->
                        val result = place.verdict?.takeIf { it.first.project == project.id && it.first.due == due }?.second
                        if (result != null) Meta("本次选择 · $result")
                        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                            Text("复核判断", Modifier.clip(RoundedCornerShape(12.dp)).background(Spark.colors.accent)
                                .clickable(role = Role.Button) { place.over = Place.Over.QuickReview(project.id, due) }
                                .padding(horizontal = 16.dp, vertical = 14.dp), color = Spark.colors.paper, style = Spark.note)
                            PlainLink("打开研究主题") { place.look(Side.Project(project.id)) }
                        }
                    }
                    HorizontalDivider(color = Spark.colors.rule)
                } else BlueTop("复盘", buttons, open = lead.open, openName = "打开${lead.name}") {
                    Column(Modifier.fillMaxWidth()) {
                        Row(Modifier.fillMaxWidth().padding(top = 12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                            Text(lead.name, Modifier.weight(1f), Spark.colors.ink, fontWeight = FontWeight.Medium,
                                style = Spark.status.copy(fontSynthesis = FontSynthesis.None), maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (lead.isDue) Box(Modifier.size(7.dp).background(dueDot, CircleShape))
                            Text(lead.note, color = Spark.colors.ink, style = Spark.status, maxLines = 1)
                            if (lead.isDue) Icon(painterResource(R.drawable.chevron), null, Modifier.size(12.dp), Spark.colors.ink)
                        }
                        val isLong = lead.words.length > 26
                        val size = when {
                            isLong -> 21
                            Blue.wide -> 24
                            else -> 22
                        }
                        Text(lead.words, Modifier.padding(top = 6.dp), Spark.colors.ink,
                             style = Blue.title.copy(fontSize = size.sp, lineHeight = (size + 8).sp, lineBreak = LineBreak.Heading),
                             maxLines = if (isLong) 3 else 2, overflow = TextOverflow.Ellipsis)
                        if (lead.isDue && counts.isNotEmpty()) Text(counts, Modifier.padding(top = 14.dp), Spark.colors.muted, style = Spark.meta)
                    }
                }
                if (projects?.isEmpty() == true) BrainBlock {
                    Meta("写下问题，查找书架原文，再核对判断。", Modifier.padding(vertical = 14.dp))
                    PrimaryButton("新建研究主题", run = newProject)
                }
            }
            service?.takeIf { it.hasDiscussions }?.let { remote ->
                item("syncedReviews") { SyncedDiscussions(remote, place) }
            }
            item("research") {
                Recent(if (firstProject != null) "继续研究" else "从资料开始") {
                    if (research == null) RecentNone(if (service == null) "连接 Spark 服务后可以使用" else "当前服务还不支持研究项目")
                    else if (study?.problem != null) RecentNone(study.problem.orEmpty())
                    // The judgement on the blue is not said again below.
                    val leadReview = study?.reviews?.firstOrNull()
                    if (research != null) projects?.take(2)?.forEach { one ->
                        key(one.id) { ProjectRow(research, one, leadReview?.takeIf { it.first.id == one.id }?.second?.id) { place.look(Side.Project(one.id)) } }
                    }
                    AllRow("全部研究项目", projects?.size) { place.look(Side.Projects) }
                    if (brain && research != null) AllRow("待查证", study?.tasks?.size) { place.openTracking(TrackPage.DUE) }
                    RecentRow("从书架选材", "其他研究", "在本机查证，再加入研究框架") {
                        place.over = Place.Over.Materials()
                    }
                }
                Recent("研究档案") {
                    RecentRow("读书笔记", back?.noted?.let { "${it}篇" }.orEmpty(), "") { place.look(Side.Notes) }
                    RecentRow("云端研究", "", "") { place.look(Side.Cloud) }
                    RecentRow("复盘报告", back?.reports?.let { "${it}篇" }.orEmpty(), "") { place.look(Side.Reports) }
                    RecentRow("阅读回顾与批注", "", "") { place.look(Side.Overview) }
                }
                if (session.episodes != null) BrainBlock {
                    RecentRow("讨论", "", "向整个资料库提问，回答注明出处") { place.talk() }
                }
            }
            item("reports") {
                Recent("最近的报告", "生成报告", { place.look(Side.Reports) }) {
                    if (written.items.isEmpty()) RecentNone("写好的复盘会列在这里")
                    written.items.take(2).forEach { one -> RecentRow(one.title, shortDay(one.updated), "") { place.open = one.key } }
                    AllRow("全部复盘报告", back?.reports) { place.look(Side.Reports) }
                }
            }
        }
    }
}

private val dueDot = Color(0xFFF2A097)

/** 「支持2，反驳1」 of one judgement, empty until its project was read. */
@Composable
private fun evidenceLine(research: Research, project: String, thesis: String): String {
    val file = remember(research, project) { research.file(project) }
    val state by file.state.collectAsStateWithLifecycle()
    LaunchedEffect(file) { file.load() }
    if (!state.loaded) return ""
    val relations = state.proofs("thesis", thesis).groupingBy { it.relation }.eachCount()
    return listOfNotNull(relations["supports"]?.let { "支持$it" }, relations["opposes"]?.let { "反驳$it" }).joinToString("，").ifEmpty { "暂无证据" }
}

/** A card of the latest few, with the way to all of them below. */
@Composable
private fun Recent(title: String, add: String? = null, onAdd: () -> Unit = {}, content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.row().padding(horizontal = Blue.margin).padding(top = 12.dp).then(
        if (Spark.colors.isCloudPalette) Modifier else Modifier.clip(RoundedCornerShape(18.dp)).background(Spark.colors.soft).padding(horizontal = Blue.cardInset)
    )) {
        Row(Modifier.fillMaxWidth().heightIn(min = 46.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f).semantics { heading() }, fontWeight = FontWeight.Medium, style = if (Spark.colors.isCloudPalette) sectionStyle() else Spark.row)
            if (add != null) Box(Modifier.size(44.dp).clickable(role = Role.Button, onClick = onAdd), Alignment.Center) { Icon(painterResource(R.drawable.add), add, Modifier.size(20.dp), Spark.colors.accent) }
        }
        HorizontalDivider(color = Spark.colors.rule)
        content()
    }

/** One project: what is to be done about it, and a judgement of it that is not the one in [except]. */
@Composable
internal fun ProjectRow(research: Research, project: ResearchProject, except: String?, open: () -> Unit) {
    val file = remember(research, project.id) { research.file(project.id) }
    val state by file.state.collectAsStateWithLifecycle()
    // What is due depends on the day, which may change while the project does not.
    LaunchedEffect(file, project.updated, java.time.LocalDate.now()) { file.load() }
    if (!state.loaded) return RecentRow(project.name, "", project.topic, open = open)
    val glance = remember(state, except) { state.glance(except) }
    val note = when {
        glance.isDue -> "今天复核"
        glance.fresh > 0 -> "新增${glance.fresh}条证据"
        glance.day.isNotEmpty() -> "${dayText(glance.day)}复核"
        else -> ""
    }
    val about = glance.statement ?: if (glance.judgements == 0) "还没有判断" else "${glance.judgements}个判断，${glance.evidence}条证据"
    RecentRow(project.name, note, about, isNew = glance.isDue || glance.fresh > 0, open = open)
}

@Composable
private fun RecentRow(title: String, note: String, about: String, isNew: Boolean = false, open: () -> Unit) = Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open)) {
    // With very large letters what is said of a row goes below its name, and both may take more lines.
    val isLarge = LocalDensity.current.fontScale >= 1.6f
    @Composable
    fun Name(modifier: Modifier) = Text(title, modifier, style = Spark.body, fontWeight = FontWeight.Medium, maxLines = if (isLarge) 3 else 1, overflow = TextOverflow.Ellipsis)
    @Composable
    fun Note() = if (isNew) Text(note, color = Spark.colors.accent, style = Spark.meta, fontWeight = FontWeight.Medium) else Meta(note)
    Column(Modifier.heightIn(min = 70.dp).padding(vertical = 12.dp), Arrangement.spacedBy(4.dp)) {
        if (isLarge) { Name(Modifier); if (note.isNotEmpty()) Note() }
        else Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { Name(Modifier.weight(1f)); Note() }
        if (about.isNotEmpty()) Text(about, color = Spark.colors.muted, style = Spark.status, maxLines = if (isLarge) 3 else 1, overflow = TextOverflow.Ellipsis)
    }
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
private fun RecentNone(words: String) = Column {
    Text(words, Modifier.fillMaxWidth().padding(vertical = 14.dp), Spark.colors.muted, style = Spark.status)
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
private fun AllRow(title: String, count: Int?, open: () -> Unit) = Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open).heightIn(min = 50.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
    Text(title, Modifier.weight(1f), Spark.colors.accent, style = Spark.body, fontWeight = FontWeight.Medium)
    if (count != null) Text("$count", color = Spark.colors.accent, style = Spark.status)
    Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.accent)
}
