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
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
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
import java.time.LocalDate
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** How the person wants lists to be sorted. It stays on this phone. */
class ListLook(private val kept: SharedPreferences) {
    private var shelf by mutableStateOf(ShelfOrder.entries.firstOrNull { it.name == kept.getString("shelf", null) } ?: ShelfOrder.NEWEST)
    private var feeds by mutableStateOf(Subscriptions.Order.entries.firstOrNull { it.name == kept.getString("feeds", null) } ?: Subscriptions.Order.NEWEST)

    var shelfOrder: ShelfOrder
        get() = shelf
        set(new) { shelf = new; kept.edit().putString("shelf", new.name).apply() }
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

/** Sorting and choosing several, for one list. */
@Composable
fun ListMenu(connection: Connection, list: ShelfList, place: Place, work: RowWork, today: Boolean) {
    val state by list.state.collectAsStateWithLifecycle()
    val app = LocalContext.current.applicationContext as SparkApp
    val look = app.look
    var open by remember { mutableStateOf(false) }
    val sorts = !today && connection.isLocal
    if (!connection.isLocal) return
    Box {
        IconButton({ open = true }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.more), "列表操作", tint = Spark.colors.accent) }
        DropdownMenu(open, { open = false }, containerColor = Spark.colors.soft) {
            // The best results of a search come first, whatever the list is sorted by.
            if (sorts && state.query.isEmpty()) {
                OrderItems(ShelfOrder.entries, look.shelfOrder, { it.title }) { look.shelfOrder = it; open = false }
                HorizontalDivider(color = Spark.colors.rule)
            }
            DropdownMenuItem({ Text("选择多篇") }, { open = false; work.picked = emptySet() }, enabled = state.items.isNotEmpty())
            val source = state.filter.source
            val folded = connection.folded
            if (source.isNotEmpty() && app.session.subscriptions != null)
                DropdownMenuItem({ Text("整理没读过的…") }, { open = false; place.wish.ask(app.session, place) { app.session.subscriptions?.unread(setOf(source)).orEmpty() } })
            if (source.isNotEmpty() && folded != null) {
                val names by folded.names.collectAsStateWithLifecycle()
                DropdownMenuItem({ Text(if (source in names) "不再折成一行" else "在「今天」和「全部资料」里折成一行") }, { open = false; folded.set(source, source !in names) })
            }
        }
    }
}

@Composable
fun <T> OrderItems(all: List<T>, chosen: T, title: (T) -> String, choose: (T) -> Unit) = all.forEach { order ->
    DropdownMenuItem({ Text(title(order), color = if (order == chosen) Spark.colors.accent else Spark.colors.ink, fontWeight = if (order == chosen) FontWeight.SemiBold else FontWeight.Normal) },
                     { choose(order) }, Modifier.semantics { selected = order == chosen })
}

/** The rows of one list, by days where time decides their order. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun Rows(connection: Connection, list: ShelfList, place: Place, rows: LazyListState, modifier: Modifier, today: Boolean, work: RowWork, covered: Boolean, head: Any? = null,
         reload: suspend () -> Unit, empty: @Composable () -> Unit, show: (ShelfItem) -> Unit, above: LazyListScope.() -> Unit = {}) {
    val state by list.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val session = (LocalContext.current.applicationContext as SparkApp).session
    var pulled by remember { mutableStateOf(false) }
    val folded = connection.folded
    val names = folded?.names?.collectAsStateWithLifecycle()?.value.orEmpty()
    val picked = work.picked
    // The titles of the days change at midnight.
    var date by remember { mutableStateOf(LocalDate.now()) }
    LaunchedEffect(Unit) { while (true) { delay(60_000); date = LocalDate.now() } }
    val days = remember(state.items, state.order, state.query, date) { if (state.hasDays && (today || connection.hasFacets)) ShelfDays.of(state.items, moment = state::moment) else emptyList() }
    // Where everything stands together, a folded source is one row.
    val folds = state.query.isEmpty() && picked == null && (today || list.base == ShelfFilter()) && state.filter.source.isEmpty() && names.isNotEmpty()
    val closed = place.closed[list].orEmpty()
    val open = remember(state.items, days, closed) { if (days.isEmpty() || closed.isEmpty()) state.items else days.filter { it.id !in closed }.flatMap { it.items } }
    val lines = remember(open, folds, names) { if (folds && folded != null) folded.fold(open) else open }
    // The last page brought only rows that a folded source or a closed day hides, so nobody sees that it came.
    var hides by remember(list, state.query, state.filter, state.order, closed, names) { mutableStateOf(false) }
    val hasDays = today || connection.hasFacets
    val more: suspend () -> Unit = {
        fun visible(): Int {
            val now = list.state.value
            val shown = if (closed.isEmpty() || !now.hasDays || !hasDays) now.items else ShelfDays.of(now.items, moment = now::moment).filter { it.id !in closed }.flatMap { it.items }
            return if (folds && folded != null) folded.fold(shown).size else shown.size
        }
        val rest = list.state.value.items.size
        val before = visible()
        list.loadMore()
        hides = list.state.value.items.size > rest && visible() == before
    }
    if (folds) {
        val stamp by connection.store.stamp.collectAsStateWithLifecycle()
        LaunchedEffect(connection, stamp) {
            val feeds = session.subscriptions ?: return@LaunchedEffect
            // Every letter of a note counts as a change.
            if (feeds.state.value.tallies.isNotEmpty()) delay(500)
            feeds.count()
        }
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

    fun LazyListScope.lines(shown: List<ShelfItem>, isUnderDay: Boolean) = items(shown, { "${it.kind} ${it.id}" }) { item ->
        if (folds && folded?.holds(item) == true) FoldedRow(connection, item) { place.open(ShelfFilter(source = item.source.orEmpty())) }
        else ItemRow(connection, item, Listed(isUnderDay, state.order, words, state.hits[item.key]), work, place.open) {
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
            LazyColumn(Modifier.fillMaxSize(), rows, horizontalAlignment = Alignment.CenterHorizontally) {
                // Whoever stands at the top stays there when something new appears above the articles.
                item("top") { Box(Modifier.size(1.dp)) }
                if (picked == null) above()
                state.problem?.let { problem ->
                    item("problem") {
                        Inset { Note(problem, "重试") { scope.launch { if (state.loaded && state.hasMore && (today || place.search.trim() == state.query)) list.loadMore() else reload() } } }
                    }
                }
                if (state.loaded && state.items.isEmpty() && !state.loading) item("empty") { Inset { empty() } }
                if (state.isCut) item("cut") { Inset { Meta("只列前 ${state.items.size} 条，多写几个字可以缩小范围。") } }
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
                            FoldingTitle(day.title, if (isLast && state.hasMore) "" else "${day.items.size} 篇", !isClosed) { place.closed[list] = if (isClosed) closed - day.id else closed + day.id }
                        }
                        lines(shown, true)
                        if (isLast) following(isClosed)
                    }
                }
            }
            if (state.loading && !state.loaded && !pulled) Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
        if (picked != null) PickedBar(connection, open.map(connection::merged), work, place)
    }
}

/** A title that opens and closes what stands under it. */
@Composable
fun FoldingTitle(title: String, detail: String, isOpen: Boolean, modifier: Modifier = Modifier, turn: () -> Unit) =
    Row(modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(onClickLabel = if (isOpen) "收起" else "展开", role = Role.Button, onClick = turn)
            .semantics(mergeDescendants = true) { heading(); stateDescription = if (isOpen) "已展开" else "已收起" }.heightIn(min = 48.dp).padding(horizontal = 21.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), fontWeight = FontWeight.SemiBold)
        if (detail.isNotEmpty()) Meta(detail)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(18.dp).rotate(if (isOpen) 90f else 0f), Spark.colors.muted)
    }

/** Tells where the finger went down. */
private fun Modifier.finger(tell: (DpOffset) -> Unit) = pointerInput(Unit) {
    awaitEachGesture {
        val place = awaitFirstDown(requireUnconsumed = false).position
        tell(DpOffset(place.x.toDp(), place.y.toDp()))
    }
}

/** A menu that opens beside the finger, below it or above it. */
@Composable
private fun FingerMenu(open: Boolean, finger: DpOffset, close: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    // The menu stands at the edges of its parent, so that is a point.
    Box(Modifier.offset(finger.x, finger.y).size(0.dp)) { DropdownMenu(open, close, containerColor = Spark.colors.soft, content = content) }

/** How a row stands in its list. */
class Listed(/** Its day stands above it already. */ val isUnderDay: Boolean = false, val order: ShelfOrder = ShelfOrder.NEWEST, val words: SearchWords? = null, val hit: ShelfHit? = null)

@Composable
private fun marked(text: String, words: SearchWords?, before: String = ""): AnnotatedString {
    val color = Spark.colors.mark.copy(alpha = 0.6f)
    return remember(text, words, before, color) {
        buildAnnotatedString {
            append(before + text)
            words?.ranges(text)?.forEach { addStyle(SpanStyle(background = color), before.length + it.first, before.length + it.last + 1) }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun ItemRow(connection: Connection, listed: ShelfItem, look: Listed = Listed(), work: RowWork? = null, /** The article that stands beside the list. */ open: ShelfItem.Key? = null, show: () -> Unit) {
    // The choices of this phone may be newer than the list.
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val item = remember(listed, stamp) { connection.merged(listed) }
    var menu by remember { mutableStateOf(false) }
    val picked = work?.picked
    val isPicked = picked?.contains(item.key) == true
    val press = if (picked == null && (if (connection.isLocal) item.kind == ResourceKind.DOC else connection.canChoose)) ({ menu = true }) else null
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    Box(Modifier.widthIn(max = 708.dp).fillMaxWidth().background(if (open == item.key) Spark.colors.side else Color.Transparent).finger { finger = it }) {
        Column(Modifier.combinedClickable(role = if (picked == null) Role.Button else Role.Checkbox, onLongClickLabel = press?.let { "更多操作" }, onLongClick = press,
                                          onClick = { if (picked == null) show() else work.toggle(item.key) })
                   .semantics { if (picked != null) selected = isPicked }.padding(horizontal = 21.dp)) {
            Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 12.dp), Arrangement.spacedBy(12.dp)) {
                if (picked != null) Icon(painterResource(if (isPicked) R.drawable.picked else R.drawable.unpicked), null, Modifier.size(24.dp), if (isPicked) Spark.colors.accent else Spark.colors.muted)
                Column(Modifier.weight(1f), Arrangement.spacedBy(5.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(7.dp)) {
                        // Grey titles alone are easily missed.
                        if (item.read == false) Box(Modifier.padding(top = 9.dp).size(6.dp).clip(CircleShape).background(Spark.colors.accent).semantics { contentDescription = "未读" })
                        Text(marked(item.title, look.words), Modifier.semantics { if (item.read == true) stateDescription = "已读" }, fontWeight = FontWeight.Medium,
                             color = if (item.read == true) Spark.colors.muted else Spark.colors.ink, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    }
                    val hit = look.hit
                    val origin = if (item.category == null) listOf(item.kind.title) else listOfNotNull(item.source, item.author.takeIf { it != item.source })
                    val facts = (origin + listOfNotNull(item.summary.takeIf { hit == null })).filter { it.isNotEmpty() }.joinToString(" · ")
                    if (facts.isNotEmpty()) Text(facts, color = Spark.colors.muted, style = Spark.meta, maxLines = if (hit == null) 2 else 1, overflow = TextOverflow.Ellipsis)
                    if (hit != null) Text(marked(hit.excerpt, look.words, hit.place.label), style = Spark.meta, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
                Column(horizontalAlignment = Alignment.End, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Meta(moment(item, look), Modifier.padding(top = 3.dp))
                    Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                        if (item.starred == true) Icon(painterResource(R.drawable.star_on), "已加星标", Modifier.size(14.dp), Spark.colors.warm)
                        if (item.later == true) Icon(painterResource(R.drawable.later_on), "稍后再读", Modifier.size(14.dp), Spark.colors.accent)
                        if ((item.notes ?: 0) > 0) Icon(painterResource(R.drawable.notes), "有笔记", Modifier.size(14.dp), Spark.colors.muted)
                    }
                }
            }
            HorizontalDivider(color = Spark.colors.rule)
        }
        FingerMenu(menu, finger, { menu = false }) { ItemActions(connection, item, work) { menu = false } }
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
}

/** All articles of a source as one row, which opens them. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun FoldedRow(connection: Connection, item: ShelfItem, open: () -> Unit) {
    val subscriptions = (LocalContext.current.applicationContext as SparkApp).session.subscriptions
    val source = item.source.orEmpty()
    val tally = subscriptions?.state?.collectAsStateWithLifecycle()?.value?.tallies?.get(source)
    var menu by remember { mutableStateOf(false) }
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    Box(Modifier.widthIn(max = 708.dp).fillMaxWidth().background(if (open == item.key) Spark.colors.side else Color.Transparent).finger { finger = it }) {
        Column(Modifier.combinedClickable(role = Role.Button, onClickLabel = "打开这个来源的全部文章", onLongClickLabel = "更多操作", onLongClick = { menu = true }, onClick = open).padding(horizontal = 21.dp)) {
            Column(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 12.dp), Arrangement.spacedBy(5.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(source, Modifier.weight(1f), fontWeight = FontWeight.Medium)
                    tally?.let { Meta("${it.count} 篇", Modifier.padding(top = 3.dp)) }
                }
                Text((tally?.let { if (it.unread > 0) "${it.unread} 篇没读 · " else "都读过了 · " } ?: "") + item.title, color = Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            HorizontalDivider(color = Spark.colors.rule)
        }
        FingerMenu(menu, finger, { menu = false }) { DropdownMenuItem({ Text("不再折成一行") }, { menu = false; connection.folded?.set(source, false) }) }
    }
}

/** What can be done with an article without opening it. */
@Composable
fun ItemActions(connection: Connection, item: ShelfItem, work: RowWork? = null, archived: () -> Unit = {}, close: () -> Unit) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    @Composable
    fun flag(flag: ReadingFlag, on: Boolean, name: String, off: String) =
        DropdownMenuItem({ Text(if (on) off else name) }, { close(); connection.set(flag, !on, item.key) })
    flag(ReadingFlag.STARRED, item.starred == true, "加星标", "取消星标")
    flag(ReadingFlag.LATER, item.later == true, "稍后再读", "移出稍后再读")
    flag(ReadingFlag.READ, item.read == true, "标为已读", "标为未读")
    if (!connection.isLocal) return
    if (work != null) {
        val scope = rememberCoroutineScope()
        // Only while the list is there, or a sheet of the system would open over something else.
        DropdownMenuItem({ Text("分享…") }, { scope.launch { context.share(connection.share(item)); close() } })
        DropdownMenuItem({ Text("选择多篇") }, { close(); work.picked = setOf(item.key) })
        val folded = connection.folded
        val source = item.source.orEmpty()
        if (folded != null && source.isNotEmpty()) {
            val names by folded.names.collectAsStateWithLifecycle()
            if (source !in names) DropdownMenuItem({ Text("把「${source.take(16)}」折成一行") }, { close(); folded.set(source, true) })
        }
    }
    DropdownMenuItem({ Text("移到废纸篓", color = Spark.colors.warm) }, {
        close()
        // Goes on when the row or the article has left the screen.
        session.work {
            val problem = connection.setArchived(item.id, true)
            if (problem == null) archived()
            tell(context, problem ?: if (session.librarySync.value?.state?.value?.isOn == true) "已移到废纸篓，同步过的在服务上也会移到废纸篓" else "已移到废纸篓，可以在「书架」底部恢复")
        }
    })
}

private fun Context.share(found: Connection.Shared) = when (found) {
    is Connection.Shared.Page -> share("", found.address)
    is Connection.Shared.Text -> share(found.title, found.title + "\n\n" + found.text)
    is Connection.Shared.Problem -> tell(this, found.words)
}

/** What can be done with the rows that were chosen. */
@Composable
private fun PickedBar(connection: Connection, items: List<ShelfItem>, work: RowWork, place: Place) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    val chosen = items.filter { it.key in work.picked.orEmpty() }
    var menu by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf<List<ShelfItem>?>(null) }
    val isAll = chosen.size == items.size
    FlowRow(Modifier.fillMaxWidth().background(Spark.colors.soft).padding(horizontal = 21.dp, vertical = 4.dp), Arrangement.spacedBy(18.dp), itemVerticalAlignment = Alignment.CenterVertically) {
        Text(if (work.moving) "正在移到废纸篓…" else "已选 ${chosen.size} 篇", Modifier.weight(1f).widthIn(min = 96.dp))
        PlainButton(if (isAll) "全不选" else "全选") { if (!work.moving) work.picked = if (isAll) emptySet() else items.mapTo(HashSet()) { it.key } }
        Box {
            val rests = chosen.isEmpty() || work.moving
            PlainButton("处理", if (rests) Spark.colors.muted else Spark.colors.accent) { if (!rests) menu = true }
            DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.soft) {
                for ((name, flag, on) in listOf(Triple("加星标", ReadingFlag.STARRED, true), Triple("稍后再读", ReadingFlag.LATER, true), Triple("标为已读", ReadingFlag.READ, true), Triple("标为未读", ReadingFlag.READ, false)))
                    DropdownMenuItem({ Text(name) }, { menu = false; chosen.forEach { connection.set(flag, on, it.key) }; work.picked = null })
                if (session.episodes != null) {
                    DropdownMenuItem({ Text("整理…") }, { menu = false; val ids = chosen.map { it.id }; place.wish.ask(session, place, { work.picked = null }) { ids } })
                    if (chosen.size > 1) DropdownMenuItem({ Text("综合小结…") }, {
                        menu = false
                        place.over = Place.Over.Write(ReviewWish(Review.Kind.PICKED, chosen.map { it.id }) { work.picked = null; tell(context, "已开始写，进度和结果在「复盘」里") })
                    })
                }
                DropdownMenuItem({ Text("移到废纸篓", color = Spark.colors.warm) }, { menu = false; leaving = chosen })
            }
        }
        PlainButton("取消") { work.picked = null }
    }
    leaving?.let { going ->
        AlertDialog({ leaving = null }, {
            PlainButton("移到废纸篓", Spark.colors.warm) {
                leaving = null
                work.moving = true
                session.work {
                    val problem = connection.archive(going)
                    work.moving = false
                    // The person may have begun to choose others meanwhile.
                    work.picked = work.picked?.minus(going.map { it.key }.toSet())?.takeIf { it.isNotEmpty() }
                    tell(context, problem ?: "已移到废纸篓，可以在「书架」底部恢复")
                }
            }
        }, dismissButton = { PlainButton("取消") { leaving = null } }, containerColor = Spark.colors.paper,
            title = { Text("把 ${going.size} 篇移到废纸篓？") }, text = { Text("可以在书架底部的废纸篓里恢复。") })
    }
}
