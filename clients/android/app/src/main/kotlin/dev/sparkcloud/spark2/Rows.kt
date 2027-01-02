package dev.sparkcloud.spark2

import android.content.Context
import android.content.SharedPreferences
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.FoldRule
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ReadingFlag
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.Review
import dev.sparkcloud.spark2.core.SearchWords
import dev.sparkcloud.spark2.core.ShelfDays
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfHit
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ShelfList
import dev.sparkcloud.spark2.core.ShelfOrder
import dev.sparkcloud.spark2.core.Subscriptions
import dev.sparkcloud.spark2.core.archive
import dev.sparkcloud.spark2.core.canArchive
import dev.sparkcloud.spark2.core.discarding
import dev.sparkcloud.spark2.core.putBack
import java.time.LocalDate
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** How the person wants lists to be sorted. It stays on this phone. */
class ListLook(private val kept: SharedPreferences) {
    private var shelf by mutableStateOf(ShelfOrder.entries.firstOrNull { it.name == kept.getString("shelf", null) } ?: ShelfOrder.NEWEST)
    private var dayGrouping by mutableStateOf(
        kept.getBoolean("shelf by day", shelf != ShelfOrder.NAME && shelf != ShelfOrder.UNREAD)
    )
    var shelfByDay: Boolean
        get() = dayGrouping
        set(new) { dayGrouping = new; kept.edit().putBoolean("shelf by day", new).apply() }

    private var feeds by mutableStateOf(Subscriptions.Order.entries.firstOrNull { it.name == kept.getString("feeds", null) } ?: Subscriptions.Order.NEWEST)

    private var updates by mutableStateOf(kept.getBoolean("meetings by update", false))
    private var times by mutableStateOf(kept.getBoolean("podcasts by time", false))
    var meetingsByUpdate: Boolean
        get() = updates
        set(new) { updates = new; kept.edit().putBoolean("meetings by update", new).apply() }
    var podcastsByTime: Boolean
        get() = times
        set(new) { times = new; kept.edit().putBoolean("podcasts by time", new).apply() }

    var shelfOrder: ShelfOrder
        get() = shelf
        set(new) { shelf = new; kept.edit().putString("shelf", new.name).apply() }
    /** What the person looked for last, the newest first. */
    var searches by mutableStateOf(kept.getString("searches", null)?.split('\n').orEmpty())
        private set

    fun searched(words: String) = words.replace('\n', ' ').let { new -> keep((listOf(new) + (searches - new)).take(8)) }
    fun forgetSearches() = keep(emptyList())

    private fun keep(new: List<String>) {
        searches = new
        kept.edit().run { if (new.isEmpty()) remove("searches") else putString("searches", new.joinToString("\n")) }.apply()
    }

    var feedOrder: Subscriptions.Order
        get() = feeds
        set(new) { feeds = new; kept.edit().putString("feeds", new.name).apply() }
}

/** What a list does with several of its rows at once. */
class RowWork {
    /** Set while the person chooses. */
    var picked by mutableStateOf<Set<ShelfItem.Key>?>(null)
    var moving by mutableStateOf(false)

    fun toggle(key: ShelfItem.Key) { picked = picked?.let { if (key in it) it - key else it + key } }
}

/** How a list is sorted and narrowed, and what is done with it, behind the words that say how it stands now. */
@Composable
fun ListMenu(connection: Connection, list: ShelfList, place: Place, work: RowWork, rows: LazyListState) {
    val state by list.state.collectAsStateWithLifecycle()
    val app = LocalContext.current.applicationContext as SparkApp
    val look = app.look
    val scope = rememberCoroutineScope()
    var open by remember { mutableStateOf(false) }
    var asks by remember { mutableStateOf(false) }
    val base = list.base
    val filter = state.filter
    val isUnread = filter.list == ShelfFilter.Collected.UNREAD
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val sources = facets.value?.sources.orEmpty()
    val canChooseSource = connection.hasFacets && base.source.isEmpty() && sources.isNotEmpty()
    val canChooseUnread = connection.hasLists && base.list == ShelfFilter.Collected.ALL
    val words = listOfNotNull("未读".takeIf { isUnread }, filter.source.take(12).takeIf { it.isNotEmpty() && base.source.isEmpty() }, look.shelfOrder.title)
    Box {
        Row(Modifier.clickable(role = Role.Button) { open = true }.heightIn(min = 48.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
            Text(words.joinToString("，"), color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium)
            Icon(painterResource(R.drawable.down), null, Modifier.size(15.dp), Spark.colors.accent)
        }
        DropdownMenu(open, { open = false }, containerColor = Spark.colors.bar) {
            OrderItems(ShelfOrder.entries, look.shelfOrder, { it.title }) { look.shelfOrder = it; open = false }
            DropdownMenuItem({ Text(if (look.shelfByDay) "取消按日期分组" else "按日期分组") }, {
                open = false
                scope.launch {
                    if (look.shelfByDay) {
                        val visible = rows.layoutInfo.visibleItemsInfo
                        if (visible.firstOrNull()?.key.toString().startsWith("day ")) {
                            visible.firstOrNull { it.key.toString().startsWith("row ") }?.let { rows.scrollToItem(it.index) }
                        }
                    }
                    look.shelfByDay = !look.shelfByDay
                }
            }, enabled = state.hasDays)
            HorizontalDivider(color = Spark.colors.rule)
            if (canChooseUnread) DropdownMenuItem({ Text(if (isUnread) "显示全部" else "只看未读") }, { open = false; scope.launch { list.choose(filter.copy(list = if (isUnread) base.list else ShelfFilter.Collected.UNREAD)) } })
            if (canChooseSource) DropdownMenuItem({ Text("来源：" + filter.source.ifEmpty { "全部" }) }, { open = false; asks = true })
            DropdownMenuItem({ Text("选择多篇") }, { open = false; work.picked = emptySet() }, enabled = state.items.isNotEmpty())
            val source = filter.source
            val folded = connection.folded
            if (source.isNotEmpty() && app.session.subscriptions != null)
                DropdownMenuItem({ Text("整理没读过的…") }, { open = false; place.wish.ask(app.session, place) { app.session.subscriptions?.unread(setOf(source)).orEmpty() } })
            base.fold?.let { rule ->
                val near = state.items.filter { it.away == null }.take(Review.MOST_PICKED)
                if (app.session.episodes != null && near.size > 1) DropdownMenuItem({ Text("综合小结：最近${near.size}篇…") }, {
                    open = false
                    place.over = Place.Over.Write(ReviewWish(Review.Kind.PICKED, near.map { it.id }) { tell(app, "已开始写，进度和结果在「复盘」里") })
                })
                DropdownMenuItem({ Text("不再折成一行") }, { open = false; if (folded?.remove(rule.id) == true) place.open(null) })
            }
            if (source.isNotEmpty() && folded != null) {
                val names by folded.names.collectAsStateWithLifecycle()
                DropdownMenuItem({ Text(if (source in names) "不再折成一行" else "在「今天」和「全部资料」里折成一行") }, { open = false; folded.set(source, source !in names) })
            }
        }
        DropdownMenu(asks, { asks = false }, containerColor = Spark.colors.bar) {
            OrderItems(listOf("") + sources.map { it.name }, filter.source, { it.ifEmpty { "全部来源" } }) { asks = false; scope.launch { list.choose(filter.copy(source = it)) } }
        }
    }
}

@Composable
fun <T> OrderItems(all: List<T>, chosen: T, title: (T) -> String, choose: (T) -> Unit) = all.forEach { order ->
    DropdownMenuItem({ Text(title(order), color = if (order == chosen) Spark.colors.accent else Spark.colors.ink, fontWeight = if (order == chosen) FontWeight.Medium else FontWeight.Normal) },
                     { choose(order) }, Modifier.semantics { selected = order == chosen })
}

/** The rows of one list, by days where time decides their order. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Rows(connection: Connection, list: ShelfList, place: Place, rows: LazyListState, modifier: Modifier, today: Boolean, work: RowWork, covered: Boolean, head: Any? = null, /** Stands under the title in the place of the summary. */ note: ((ShelfItem) -> String)? = null,
         /** Those that stand above the list already. */ without: Set<ShelfItem.Key> = emptySet(),
         reload: suspend () -> Unit, empty: @Composable () -> Unit, show: (ShelfItem) -> Unit, below: LazyListScope.() -> Unit = {}, groupByDay: Boolean = today || connection.hasFacets, above: LazyListScope.() -> Unit = {}) {
    val state by list.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val app = LocalContext.current.applicationContext as SparkApp
    val session = app.session
    var pulled by remember { mutableStateOf(false) }
    val folded = connection.folded
    val names = folded?.names?.collectAsStateWithLifecycle()?.value.orEmpty()
    val rules = folded?.rules?.collectAsStateWithLifecycle()?.value.orEmpty()
    val picked = work.picked
    DisposableEffect(place, picked != null) {
        place.picking = picked != null
        onDispose { place.picking = false }
    }
    // The titles of the days change at midnight.
    var date by remember { mutableStateOf(LocalDate.now()) }
    LaunchedEffect(Unit) { while (true) { delay(60_000); date = LocalDate.now() } }
    // While several are chosen, nothing stands above the list.
    val rest = remember(state.items, without, picked == null) { if (without.isEmpty() || picked != null) state.items else state.items.filter { it.key !in without } }
    fun daysOf(items: List<ShelfItem>, current: ShelfList.State) =
        if (current.hasDays && groupByDay) ShelfDays.of(items, moment = current::moment) else emptyList()
    val days = remember(rest, state.order, state.query, date, groupByDay) { daysOf(rest, state) }
    // Where everything stands together, a folded source is one row.
    val folds = state.query.isEmpty() && picked == null && (today || list.base == ShelfFilter()) && state.filter.source.isEmpty() && (names.isNotEmpty() || rules.isNotEmpty())
    val closed = place.closed[list].orEmpty()
    fun visibleDays(items: List<ShelfItem>, groups: List<ShelfDays>) =
        if (groups.isEmpty() || closed.isEmpty()) items else groups.filter { it.id !in closed }.flatMap { it.items }
    val open = remember(rest, days, closed) { visibleDays(rest, days) }
    val lines = remember(open, folds, names, rules) { if (folds && folded != null) folded.fold(open) else open }
    // The last page brought only rows that a folded source or a closed day hides, so nobody sees that it came.
    var hides by remember(list, state.query, state.filter, state.order, closed, names, rules, groupByDay) { mutableStateOf(false) }
    val more: suspend () -> Unit = {
        fun visible(): Int {
            val now = list.state.value
            val shown = if (closed.isEmpty()) now.items else visibleDays(now.items, daysOf(now.items, now))
            return if (folds && folded != null) folded.fold(shown).size else shown.size
        }
        val old = list.state.value.items.size
        val before = visible()
        list.loadMore()
        hides = list.state.value.items.size > old && visible() == before
    }
    val words = remember(state.query) { if (state.query.isEmpty()) null else SearchWords(state.query) }
    BackHandler(!covered && picked != null) { work.picked = null }

    // The list would hold on to the row that was the first one, and hide what is new above it.
    val first = head ?: state.problem?.let { "problem" } ?: state.items.firstOrNull()?.key
    val before = place.tops[rows]
    if (before != first) {
        if (before != null && Snapshot.withoutReadObservation { rows.firstVisibleItemIndex == 0 && rows.firstVisibleItemScrollOffset == 0 }) rows.requestScrollToItem(0)
        if (first == null) place.tops.remove(rows) else place.tops[rows] = first
    }

    fun LazyListScope.lines(shown: List<ShelfItem>, isUnderDay: Boolean) = items(shown, { "row ${it.key}" }) { item ->
        if (folds && folded?.holds(item) == true) folded.rule(item).let { rule -> FoldedRow(connection, item, rule, place) { place.open(if (rule != null) ShelfFilter(fold = rule) else ShelfFilter(source = item.source.orEmpty())) } }
        else ItemRow(connection, item, Listed(isUnderDay, state.order, words, state.hits[item.key], hasNote = !today, isCategorized = !today && list.base.category.isNotEmpty(), note = note?.invoke(item)), work, place) {
            if (words != null) session.work { connection.page(item).seek(state.query, state.hits[item.key]) }
            show(item)
        }
    }
    fun LazyListScope.following(isClosed: Boolean) {
        if (!state.hasMore || state.problem != null) return
        // Under a closed day the next page would come at once, and the next one after it.
        if (isClosed || hides) item("further") { Inset { PlainButton("再往前看", if (state.loading) Spark.colors.muted else Spark.colors.accent) { if (!state.loading) scope.launch { more() } } } }
        else item("more ${state.items.size}") {
            LaunchedEffect(state.loading) { if (!state.loading) scope.launch { more() } }
            Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) { CircularProgressIndicator(Modifier.size(24.dp), strokeWidth = 2.dp) }
        }
    }

    Column(modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
        PullToRefreshBox(pulled, {
            pulled = true
            scope.launch { try { reload() } finally { pulled = false } }
        }, Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), rows, PaddingValues(bottom = if (picked == null) LocalRoom.current else 21.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                // Whoever stands at the top stays there when something new appears above the articles.
                item("top") { if (!Spark.colors.isCloudPalette) Box(Modifier.size(1.dp)) }
                if (picked == null) above()
                state.problem?.let { problem ->
                    item("problem") {
                        Inset { Note(problem, "重试") { scope.launch { if (state.loaded && state.hasMore && !list.isBehind) list.loadMore() else reload() } } }
                    }
                }
                if (state.loaded && state.items.isEmpty() && !state.loading) item("empty") { Inset { empty() } }
                if (state.isCut) item("cut") { Inset { Meta("只列前${state.items.size}条，多写几个字可以缩小范围。") } }
                if (days.isEmpty()) {
                    lines(lines, false)
                    following(false)
                } else {
                    val kept = lines.mapTo(HashSet()) { it.key }
                    days.forEach { day ->
                        val isClosed = day.id in closed
                        val isLast = day === days.last()
                        val shown = if (isClosed) emptyList() else day.items.filter { it.key in kept }
                        if (!isClosed && shown.isEmpty() && !isLast) return@forEach
                        item("day ${day.id}") {
                            FoldingTitle(if (today && day.id == "$date") "最新" else day.title, if (isLast && state.hasMore) "" else "${day.items.size}篇", !isClosed, compactDate = Spark.colors.isCloudPalette) { place.closed[list] = if (isClosed) closed - day.id else closed + day.id }
                        }
                        lines(shown, true)
                        if (isLast) following(isClosed)
                    }
                }
                if (picked == null) below()
            }
            if (state.loading && !state.loaded && !pulled) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
        if (picked != null) {
            val visible = open.mapTo(HashSet()) { it.key }
            val hiddenPicked = rest.filter { it.key in picked && it.key !in visible }
            PickedBar(connection, (open + hiddenPicked).map(connection::merged), work, place)
        }
    }
}

/** A title that opens and closes what stands under it. */
@Composable
fun FoldingTitle(title: String, detail: String, isOpen: Boolean, modifier: Modifier = Modifier, compactDate: Boolean = false, turn: () -> Unit) =
    Row(modifier.widthIn(max = Blue.listWidth).fillMaxWidth().clickable(onClickLabel = if (isOpen) "收起" else "展开", role = Role.Button, onClick = turn)
            .semantics(mergeDescendants = true) { heading(); stateDescription = if (isOpen) "已展开" else "已收起" }.padding(horizontal = if (Spark.colors.isCloudPalette) Blue.margin else 21.dp).padding(top = if (compactDate) 2.dp else 14.dp).heightIn(min = 48.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = if (compactDate) Spark.note else Spark.heading)
        if (detail.isNotEmpty()) Meta(detail)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(18.dp).rotate(if (isOpen) 90f else 0f), Spark.colors.muted)
    }

/** Tells where the finger went down. */
internal fun Modifier.finger(tell: (DpOffset) -> Unit) = pointerInput(Unit) {
    awaitEachGesture {
        val place = awaitFirstDown(requireUnconsumed = false).position
        tell(DpOffset(place.x.toDp(), place.y.toDp()))
    }
}

/** A menu that opens beside the finger, below it or above it. */
@Composable
internal fun FingerMenu(open: Boolean, finger: DpOffset, close: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    // The menu stands at the edges of its parent, so that is a point.
    Box(Modifier.offset(finger.x, finger.y).size(0.dp)) { DropdownMenu(open, close, containerColor = Spark.colors.bar, content = content) }

/** How a row stands in its list. */
class Listed(/** Its day stands above it already. */ val isUnderDay: Boolean = false, val order: ShelfOrder = ShelfOrder.NEWEST, val words: SearchWords? = null, val hit: ShelfHit? = null,
             /** The first words of the summary stand under the title. */ val hasNote: Boolean = false, /** The page names the category already. */ val isCategorized: Boolean = false, /** Why it is among the few at the top. */ val reason: String? = null, val note: String? = null)

@Composable
private fun marked(text: String, words: SearchWords?, before: String = ""): AnnotatedString {
    val color = Spark.colors.hit
    return remember(text, words, before, color) {
        buildAnnotatedString {
            append(before + text)
            words?.ranges(text)?.forEach { addStyle(SpanStyle(background = color), before.length + it.first, before.length + it.last + 1) }
        }
    }
}

private val leadUrl = Regex("""(?i)https?://[^\s，。；、<>）]+""")
private val generatedLead = Regex("""^[-*•]?\s*(?:生成时间|更新时间|收录时间|发布时间)\s*[:：]\s*\d{4}(?:[-/.]| ?年)""")
private val leadLabel = Regex("""^[-*•]?\s*(?:来源|作者|原文链接|原文|标题|链接|网址)\s*[:：]\s*""")
private val extraSpaces = Regex("""\s{2,}""")

// Clean only the list preview. Keep saved text, explicit notes and search hits verbatim.
internal fun shelfExcerpt(lead: String): String = lead.lineSequence()
    .map { leadLabel.replaceFirst(it.trim(), "") }
    .filterNot { generatedLead.containsMatchIn(it) }
    .map { extraSpaces.replace(leadUrl.replace(it, ""), " ").trim() }
    .filter { it.isNotEmpty() }.joinToString(" ")

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ItemRow(connection: Connection, listed: ShelfItem, look: Listed = Listed(), work: RowWork? = null, place: Place, show: () -> Unit) {
    // The choices of this phone may be newer than the list.
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val item = remember(listed, stamp) { connection.merged(listed) }
    val session = session
    var menu by remember { mutableStateOf(false) }
    val picked = work?.picked
    val isPicked = picked?.contains(item.key) == true
    val canAct = picked == null && connection.canChoose(item)
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    val isOpen = place.isRoomy && place.open == item.key
    Box(Modifier.widthIn(max = Blue.listWidth).fillMaxWidth().finger { finger = it }) {
        Swiped(place, item.key, if (!canAct) emptyList() else listOf(
            Swipe(if (item.starred == true) "取消星标" else "星标") { connection.set(ReadingFlag.STARRED, item.starred != true, item.key) },
            Swipe(if (item.later == true) "移出" else "稍后再读") { connection.later(item, item.later != true, place) },
        ), if (!canAct || !connection.canArchive(item)) emptyList() else listOf(Swipe("删除", isGrave = true) { session.discard(connection, item, place) })) {
            Column(Modifier.background(if (isOpen) Spark.colors.side else Color.Transparent)
                       .combinedClickable(role = if (picked == null) Role.Button else Role.Checkbox, onLongClickLabel = if (canAct) "更多操作" else null, onLongClick = if (canAct) ({ menu = true }) else null,
                                          onClick = { if (picked == null) show() else work.toggle(item.key) })
                       .semantics { if (picked != null) selected = isPicked }.padding(horizontal = LocalRowSurface.current.inset)) {
                Row(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(12.dp)) {
                    if (picked != null) Icon(painterResource(if (isPicked) R.drawable.picked else R.drawable.unpicked), null, Modifier.size(24.dp), if (isPicked) Spark.colors.accent else Spark.colors.muted)
                    Column(Modifier.weight(1f)) {
                        val hit = look.hit
                        Text(marked(item.title, look.words), Modifier.semantics { item.read?.let { stateDescription = if (it) "已读" else "未读" } }, style = Spark.row,
                             fontWeight = if (item.read == true) FontWeight.Normal else FontWeight.Medium,
                             color = if (item.read == true) Spark.colors.muted else Spark.colors.ink, maxLines = 4, overflow = TextOverflow.Ellipsis)
                        val note = look.note ?: if (look.hasNote && hit == null) remember(item.lead) { shelfExcerpt(item.lead) } else ""
                        if (hit != null) Text(marked(hit.excerpt, look.words, hit.place.label), Modifier.padding(top = 3.dp), style = Spark.note, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        else if (note.isNotEmpty()) Text(note, Modifier.padding(top = 3.dp), Spark.colors.muted, style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Row(Modifier.padding(top = if (Spark.colors.isCloudPalette) 4.dp else 6.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
                            val category = item.category ?: item.kind.title
                            val origin = listOfNotNull(category.takeIf { !look.isCategorized }, "别人分享".takeIf { item.away == ShelfItem.Away.SHARED }, item.source, item.author).filter { it.isNotEmpty() }.distinct()
                            Text(origin.joinToString("，"), Modifier.weight(1f), Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            if (item.starred == true) Icon(painterResource(R.drawable.star_on), "已加星标", Modifier.size(14.dp), Color.Unspecified)
                            if (item.later == true) Icon(painterResource(R.drawable.later_on), "稍后再读", Modifier.size(14.dp), Spark.colors.muted)
                            if ((item.notes ?: 0) > 0) Icon(painterResource(R.drawable.notes), "有笔记", Modifier.size(14.dp), Spark.colors.muted)
                            if (item.away == ShelfItem.Away.OWN) Icon(painterResource(R.drawable.cloud), "还没有下载", Modifier.size(14.dp), Spark.colors.muted)
                            if (picked == null && item.category == "论文" && connection.isLocal) item.pdfName?.let { name ->
                                PlainLink("PDF") { place.over = Place.Over.File(connection.page(item), name) }
                            }
                            Meta(moment(item, look))
                        }
                    }
                }
                RowDivider()
            }
        }
        FingerMenu(menu, finger, { menu = false }) {
            look.reason?.let { DropdownMenuItem({ Text("推荐理由：$it", color = Spark.colors.muted, style = Spark.note) }, {}, enabled = false) }
            ItemActions(connection, item, place, work, isRow = true) { menu = false }
        }
    }
}

/** An article that leaves 「稍后再读」 is easily lost, so there is a way back. */
fun Connection.later(item: ShelfItem, on: Boolean, place: Place) {
    set(ReadingFlag.LATER, on, item.key)
    if (!on) place.undo = Undo("已移出稍后再读") { set(ReadingFlag.LATER, true, item.key) }
}

/** Articles that go to the trash as soon as the person agrees. */
class Leaving(val items: List<ShelfItem>, val run: () -> Unit)

/** Moves an article to the trash. What also goes on the service is said first. Goes on when the row or the article has left the screen. */
private fun MobileSession.discard(connection: Connection, item: ShelfItem, place: Place, done: () -> Unit = {}) {
    val run = { discard(connection, listOf(item), place) { if (it) done() } }
    if (item.away == null) run() else place.leaving = Leaving(listOf(item), run)
}

private fun MobileSession.discard(connection: Connection, items: List<ShelfItem>, place: Place, done: (Boolean) -> Unit) {
    val gone = connection.discarding(items)
    work {
        val problem = connection.archive(items)
        done(problem == null)
        val name = if (gone.count == 1) "已移到废纸篓" else "已把${gone.count}篇移到废纸篓"
        place.undo = if (problem != null) Undo(problem, null) else Undo(if (items.all { it.away == null } && librarySync.value?.state?.value?.isOn == true) "$name，同步过的在服务上也会移到" else name) {
            work { connection.putBack(gone)?.let { place.undo = Undo(it, null) } }
        }
    }
}

/** Asks before articles go, and says what follows on the service. */
@Composable
fun LeavingQuestion(connection: Connection, place: Place) {
    val leaving = place.leaving ?: return
    val items = leaving.items
    val there = items.filter { it.away != null }
    val name = connection.guests?.name ?: "服务"
    val hasBoth = remember(leaving) { connection.discarding(items).hasBoth }
    val shared = there.count { it.shared == true }
    Question({ place.leaving = null }, { PlainButton("移到废纸篓", Spark.colors.warm) { place.leaving = null; leaving.run() } }, { PlainButton("取消") { place.leaving = null } },
             { Text(if (items.size == 1) "移到废纸篓？" else "把${items.size}篇移到废纸篓？") }) {
        Text(buildString {
            if (items.size == 1) append("「${items[0].title}」\n")
            if (there.isNotEmpty()) append(when {
                hasBoth -> "手机上和 $name 上的两份都会移走。"
                there.size < items.size -> "其中${there.size}篇在 $name 上，移走后所有设备上都不再显示。"
                else -> "移走后所有设备上都不再显示。"
            })
            if (there.size < items.size || hasBoth) append("手机上的可以在书架底部的废纸篓里恢复。")
            if (there.isNotEmpty()) append(if (shared > 0) "共享也会停止，恢复后要在 Mac 或网页版重新共享。" else "$name 上的以后可以在 Mac 或网页版的废纸篓里恢复。")
        })
    }
}

private fun moment(item: ShelfItem, look: Listed): String {
    val published = item.published
    // A time that a source wrote may be of another zone, or none at all.
    if (look.order == ShelfOrder.PUBLISHED && published != null) return if (isToday(published)) "今天" else shortDay(published)
    return if (look.isUnderDay && look.order != ShelfOrder.PUBLISHED && isThisWeek(item.updated)) timeText(item.updated) else shortDay(item.updated)
}

/** What the words belong to, when that is not the text. */
private val ShelfHit.Place.label get() = when (this) {
    ShelfHit.Place.BODY -> ""
    ShelfHit.Place.NOTE -> "笔记："
    ShelfHit.Place.QUOTE -> "划线："
    ShelfHit.Place.REFLECTION -> "读后感："
    ShelfHit.Place.TRANSCRIPT -> "文字记录："
    ShelfHit.Place.TAG -> "标签："
}

/** All articles of a source or a group as one row, which opens them. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun FoldedRow(connection: Connection, item: ShelfItem, rule: FoldRule?, place: Place, open: () -> Unit) {
    val source = item.source.orEmpty()
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val tally = remember(facets.value, source, rule) { facets.value?.run { if (rule != null) groups.firstOrNull { it.name == rule.id } else sources.firstOrNull { it.name == source } } }
    var menu by remember { mutableStateOf(false) }
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    Box(Modifier.widthIn(max = Blue.listWidth).fillMaxWidth().background(if (place.isRoomy && place.open == item.key) Spark.colors.side else Color.Transparent).finger { finger = it }) {
        Column(Modifier.combinedClickable(role = Role.Button, onClickLabel = "打开其中的全部文章", onLongClickLabel = "更多操作", onLongClick = { menu = true }, onClick = open).padding(horizontal = LocalRowSurface.current.inset)) {
            Column(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp)) {
                Text(rule?.name ?: source, style = Spark.row, fontWeight = if ((tally?.unread ?: 1) > 0) FontWeight.Medium else FontWeight.Normal)
                Text(item.title, Modifier.padding(top = 3.dp), color = Spark.colors.muted, style = Spark.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
                tally?.let { Meta("${it.count}篇" + if ((it.unread ?: 0) > 0) "，${it.unread}篇未读" else "", Modifier.padding(top = 6.dp)) }
            }
            RowDivider()
        }
        FingerMenu(menu, finger, { menu = false }) { DropdownMenuItem({ Text("不再折成一行") }, { menu = false; connection.folded?.let { if (rule != null) it.remove(rule.id) else it.set(source, false) } }) }
    }
}

/** What can be done with an article without opening it. */
@Composable
fun ItemActions(connection: Connection, item: ShelfItem, place: Place, work: RowWork? = null, isRow: Boolean = false, archived: () -> Unit = {}, close: () -> Unit) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    @Composable
    fun flag(flag: ReadingFlag, on: Boolean, name: String, off: String) =
        DropdownMenuItem({ Text(if (on) off else name) }, { close(); connection.set(flag, !on, item.key) })
    flag(ReadingFlag.STARRED, item.starred == true, "加星标", "取消星标")
    DropdownMenuItem({ Text(if (item.later == true) "移出稍后再读" else "稍后再读") }, { close(); connection.later(item, item.later != true, place) })
    flag(ReadingFlag.READ, item.read == true, "标为已读", "标为未读")
    if (isRow) {
        val scope = rememberCoroutineScope()
        // Only while the list is there, or a sheet of the system would open over something else.
        DropdownMenuItem({ Text("分享…") }, { scope.launch { context.share(connection.share(item)); close() } })
        if (work != null) DropdownMenuItem({ Text("选择多篇") }, { close(); work.picked = setOf(item.key) })
        val folded = connection.folded
        val source = item.source.orEmpty()
        if (folded != null && source.isNotEmpty()) {
            val names by folded.names.collectAsStateWithLifecycle()
            if (source !in names) DropdownMenuItem({ Text("把「${source.take(16)}」折成一行") }, { close(); folded.set(source, true) })
        }
    }
    if (connection.canArchive(item)) DropdownMenuItem({ Text("移到废纸篓", color = Spark.colors.warm) }, {
        close()
        session.discard(connection, item, place, archived)
    })
}

private fun Context.share(found: Connection.Shared) = when (found) {
    is Connection.Shared.Page -> share("", found.address)
    is Connection.Shared.Text -> share(found.title, found.title + "\n\n" + found.text)
    is Connection.Shared.Problem -> tell(this, found.words)
}

/** What can be done with the rows that were chosen. */
@Composable
internal fun PickedBar(connection: Connection, items: List<ShelfItem>, work: RowWork, place: Place) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    val chosen = items.filter { it.key in work.picked.orEmpty() }
    // What only the service has can be marked here, and no more.
    val near = chosen.filter { it.away == null }
    var menu by remember { mutableStateOf(false) }
    val own = chosen.filter(connection::canArchive)
    val isAll = chosen.size == items.size
    FlowRow(Modifier.fillMaxWidth().background(Spark.colors.bar).navigationBarsPadding().padding(horizontal = 21.dp, vertical = 4.dp), Arrangement.spacedBy(18.dp), itemVerticalAlignment = Alignment.CenterVertically) {
        Text(if (work.moving) "正在移到废纸篓…" else "已选${chosen.size}篇", Modifier.weight(1f).widthIn(min = 96.dp))
        PlainButton(if (isAll) "全不选" else "全选") { if (!work.moving) work.picked = if (isAll) emptySet() else items.mapTo(HashSet()) { it.key } }
        Box {
            val rests = chosen.isEmpty() || work.moving
            PlainButton("处理", if (rests) Spark.colors.muted else Spark.colors.accent) { if (!rests) menu = true }
            DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                for ((name, flag, on) in listOf(Triple("加星标", ReadingFlag.STARRED, true), Triple("稍后再读", ReadingFlag.LATER, true), Triple("标为已读", ReadingFlag.READ, true), Triple("标为未读", ReadingFlag.READ, false)))
                    DropdownMenuItem({ Text(name) }, { menu = false; chosen.forEach { connection.set(flag, on, it.key) }; work.picked = null })
                if (session.episodes != null && near.isNotEmpty()) {
                    DropdownMenuItem({ Text("整理…") }, { menu = false; val ids = near.map { it.id }; place.wish.ask(session, place, { work.picked = null }) { ids } })
                    if (near.size > 1) DropdownMenuItem({ Text("综合小结…") }, {
                        menu = false
                        place.over = Place.Over.Write(ReviewWish(Review.Kind.PICKED, near.map { it.id }) { work.picked = null; tell(context, "已开始写，进度和结果在「复盘」里") })
                    })
                }
                if (own.isNotEmpty()) DropdownMenuItem({ Text(if (own.size == chosen.size) "移到废纸篓" else "把自己的${own.size}篇移到废纸篓", color = Spark.colors.warm) }, {
                    menu = false
                    place.leaving = Leaving(own) {
                        work.moving = true
                        session.discard(connection, own, place) {
                            work.moving = false
                            // The person may have begun to choose others meanwhile.
                            work.picked = work.picked?.minus(own.map { it.key }.toSet())?.takeIf { it.isNotEmpty() }
                        }
                    }
                })
            }
        }
        PlainButton("取消") { work.picked = null }
    }
}
