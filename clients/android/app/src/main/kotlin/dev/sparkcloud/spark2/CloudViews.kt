package dev.sparkcloud.spark2

import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Button
import android.text.format.Formatter
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.CloudBatch
import dev.sparkcloud.spark2.core.CloudShelf
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LibrarySync
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch

/** What the person ticks before it is downloaded. As `DownloadChoice` in `CloudView.swift`. */
class DownloadChoice {
    /** Null while nothing is being chosen. */
    var picked by mutableStateOf<Set<ShelfItem.Key>?>(null)
    /** Said for a moment after the end. */
    var word by mutableStateOf<String?>(null)

    private fun open(items: List<ShelfItem>) = items.filter(LibrarySync::canTake).map { it.key }

    /** Whether all of these are chosen that are not here yet. */
    fun has(items: List<ShelfItem>) = open(items).let { keys -> keys.isNotEmpty() && keys.all { picked?.contains(it) == true } }

    fun toggle(items: List<ShelfItem>) { picked = if (has(items)) picked.orEmpty() - open(items).toSet() else picked.orEmpty() + open(items) }
}

/** Whether its text is on the phone. Reports and what others share cannot be taken, and are not here for that. */
internal fun onPhone(item: ShelfItem) = item.away == null || item.away == ShelfItem.Away.VERSION

/** The synchronization of the connected service, when it can bring articles here. */
@Composable
internal fun takingSync(): LibrarySync? {
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val sync by session.librarySync.collectAsStateWithLifecycle()
    return sync
}

/** How far the download is. Read anew as it goes on. */
@Composable
internal fun downloads(sync: LibrarySync?): LibrarySync.Downloads {
    val none = remember { MutableStateFlow(LibrarySync.Downloads()) }
    val state by (sync?.downloads ?: none).collectAsStateWithLifecycle()
    return state
}

/**
 * Choosing ends with the page, and while it goes on the tab bar makes room. A fold or a turn builds the page anew while it
 * [isStillOpen], and what was ticked stays.
 */
@Composable
internal fun Picking(place: Place, choice: DownloadChoice, page: Any, covered: Boolean, isStillOpen: () -> Boolean) {
    DisposableEffect(choice, page) { onDispose { if (!isStillOpen()) choice.picked = null } }
    val picks = choice.picked != null
    DisposableEffect(place, picks) {
        place.picking = picks
        onDispose { place.picking = false }
    }
    BackHandler(!covered && picks) { choice.picked = null }
}

@Composable
internal fun PickMark(isOn: Boolean) = Icon(painterResource(if (isOn) R.drawable.picked else R.drawable.unpicked), null, Modifier.size(24.dp), if (isOn) Spark.colors.accent else Spark.colors.muted)

/** The line above rows, which leads to choosing some of them. */
@Composable
internal fun ChoosingLine(choice: DownloadChoice, words: String, /** How many rows are chosen. */ count: Int, /** Everything that can be chosen here. */ items: List<ShelfItem>) {
    val sync = takingSync()
    Row(Modifier.widthIn(max = Blue.listWidth).fillMaxWidth().padding(horizontal = if (Spark.colors.isCloudPalette) Blue.margin else 21.dp).heightIn(min = 48.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        if (choice.picked != null) {
            Text(if (count == 0) "选择要下载的内容" else "已选${count}项", Modifier.weight(1f), style = Spark.status)
            PlainButton(if (choice.has(items)) "取消全选" else "全选") { choice.toggle(items) }
            PlainButton("完成") { choice.picked = null }
        } else {
            Text(words, Modifier.weight(1f), Spark.colors.muted, style = Spark.status)
            if (sync?.isPossible == true && items.any(LibrarySync::canTake)) PlainButton("选择") { choice.picked = emptySet() }
        }
    }
}

/** The bar at the end of a page: how much is chosen, and afterwards how far the download is. */
@Composable
internal fun DownloadBar(choice: DownloadChoice, /** Everything that can be chosen here. */ items: List<ShelfItem>, hint: String) {
    val sync = takingSync() ?: return
    val state = downloads(sync)
    val download = state.download
    val word = choice.word
    LaunchedEffect(word) { if (word != null) { delay(4000); choice.word = null } }
    when {
        choice.picked != null -> {
            val chosen = items.filter { it.key in choice.picked.orEmpty() && LibrarySync.canTake(it) }
            val unit = if (chosen.all { it.category == "会议" }) "个议题" else if (chosen.all { it.category == "播客" }) "期" else "篇"
            val sizes = chosen.mapNotNull { it.size }
            // An older service does not say how large they are.
            val size = if (sizes.size == chosen.size) "约${Formatter.formatShortFileSize(LocalContext.current, sizes.sum())}，不含音频" else "不含音频"
            Bar(true, if (chosen.isEmpty()) "尚未选择" else "${chosen.size}$unit", if (chosen.isEmpty()) hint else size) {
                // Filled, as on the iPhone: it is what the page is for while something is ticked.
                Button({ sync.take(chosen); choice.picked = null }, Modifier.heightIn(min = 44.dp).alpha(if (chosen.isEmpty()) 0.4f else 1f), chosen.isNotEmpty(), CircleShape,
                       ButtonDefaults.buttonColors(Spark.colors.accent, Spark.colors.paper, Spark.colors.accent, Spark.colors.paper), contentPadding = PaddingValues(horizontal = 18.dp)) {
                    Text("下载到本机", style = Spark.body, fontWeight = FontWeight.Medium)
                }
            }
        }
        download != null && download.isOver -> {
            LaunchedEffect(download) { if (download.failed.isEmpty()) { delay(5000); sync.closeDownload() } }
            Bar(false, "已下载${download.done}篇到本机", if (download.failed.isEmpty()) "" else "${download.failed.size}篇没有取到，可以再选一次") { PlainButton("好") { sync.closeDownload() } }
        }
        download != null -> Bar(false, "正在下载${download.done} / ${download.all}篇", state.problem.orEmpty()) {
            if (state.problem != null) PlainButton("重试") { sync.retryDownload() }
            PlainButton("取消下载") {
                sync.cancelDownload()
                choice.word = "已取消，下载好的内容会保留"
            }
        }
        word != null -> Bar(false, word, "") {}
        state.problem != null -> Bar(false, state.problem.orEmpty(), "") { PlainButton("好") { sync.cancelDownload() } }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Bar(picking: Boolean, title: String, detail: String, buttons: @Composable () -> Unit) {
    // While choosing the tab bar is away, and otherwise the bar stands above it.
    val room = (LocalRoom.current - 24.dp).coerceAtLeast(0.dp)
    Column(Modifier.fillMaxWidth().background(Spark.colors.bar).then(if (picking) Modifier.navigationBarsPadding() else Modifier.padding(bottom = room))) {
        HorizontalDivider(color = Spark.colors.rule)
        // Large letters need two lines.
        FlowRow(Modifier.fillMaxWidth().padding(horizontal = 21.dp, vertical = 6.dp).heightIn(min = 48.dp), Arrangement.spacedBy(14.dp), itemVerticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).widthIn(min = 140.dp), Arrangement.spacedBy(1.dp)) {
                Text(title, fontWeight = FontWeight.Medium)
                if (detail.isNotEmpty()) Meta(detail)
            }
            buttons()
        }
    }
}

/** The number of the row 「云端」 on the shelf. Null without a service, which has no such row. */
@Composable
internal fun cloudWords(connection: Connection): String? {
    if (!connection.isLocal) return null
    val changes by connection.changes.collectAsStateWithLifecycle()
    val guests = remember(connection, changes) { connection.guests } ?: return null
    val state by guests.state.collectAsStateWithLifecycle()
    val tally = remember(guests, changes, state) { guests.tally }
    return when {
        state.problem != null -> "离线"
        // Until the list has come nobody knows it.
        state.last == null && tally.all == 0 -> ""
        tally.new > 0 -> "${tally.new}篇新"
        else -> "${tally.all}篇"
    }
}

private fun moment(seconds: Long) = if (isToday(seconds)) timeText(seconds) else if (isToday(seconds + 86_400)) "昨天" else plainDay(seconds)

/** What it is and how much. */
private fun facts(batch: CloudBatch): String {
    if (!batch.isSingle) return "${batch.sort.title}，" + if (batch.issues == 0) (if (batch.isNew) "总结有更新" else "只有总结")
        else "${if (batch.isNew) "新增" else ""}${batch.issues}${if (batch.sort == CloudBatch.Sort.MEETING) "个议题" else "期"}"
    val item = batch.items[0]
    return listOf(item.category?.ifEmpty { null } ?: "未分类", item.source.orEmpty()).filter { it.isNotEmpty() }.joinToString("，")
}

/** 「云端」: what the service has of the person. A meeting or a programme that came at once is one row, and any of it can be downloaded. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun CloudPage(connection: Connection, place: Place, covered: Boolean, siblings: List<Sibling>) {
    val part = ShelfFilter(list = ShelfFilter.Collected.CLOUD)
    // A meeting or a programme opens within this page, and the way back leads here.
    if (place.cloudCategory.isNotEmpty() &&
        (place.gathering != null || place.picks["media.directory"] == place.cloudCategory)
    ) return GatheredPages(connection, place, place.cloudCategory, covered) {}
    val changes by connection.changes.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val guests = remember(connection, changes) { connection.guests }
    val none = remember { MutableStateFlow(dev.sparkcloud.spark2.core.Guests.State()) }
    val there by (guests?.state ?: none).collectAsStateWithLifecycle()
    var shelf by remember(connection) { mutableStateOf(place.cloudShelf) }
    var failed by remember(connection) { mutableStateOf(false) }
    var pulled by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val choice = place.choice
    val sync = takingSync()
    val download = downloads(sync)
    LaunchedEffect(connection, stamp, changes, there.last) {
        // Every letter of a note counts as a change, and a download brings one after the other.
        if (shelf != null) delay(400)
        try {
            val new = connection.cloud() ?: return@LaunchedEffect
            shelf = new
            place.cloudShelf = new
            failed = false
        } catch (_: LocalLibrary.Problem) { failed = true }
    }
    Picking(place, choice, "cloud", covered) { place.tab == Place.Tab.SHELF && place.part?.list == ShelfFilter.Collected.CLOUD && place.gathering == null }
    BackHandler(!covered && choice.picked == null) { place.open(null) }
    val sort = place.cloudSort
    val (new, earlier) = shelf?.rows(sort) ?: (emptyList<CloudBatch>() to emptyList())
    val all = new + earlier
    val everything = shelf?.let { it.new + it.earlier }.orEmpty()
    fun open(batch: CloudBatch) {
        if (!batch.isSingle && batch.sort != CloudBatch.Sort.ARTICLE) {
            place.cloudCategory = if (batch.sort == CloudBatch.Sort.MEETING) "会议" else "播客"
            place.gathering = batch.name
            place.track = null
            place.shown = PAGE
        } else {
            connection.page(connection.merged(batch.items[0]))
            place.open = batch.items[0].key
        }
    }
    @Composable
    fun row(batch: CloudBatch) {
        val isHere = batch.items.none(LibrarySync::canTake)
        val isDone = batch.items.all(::onPhone)
        val picks = choice.picked != null
        val item = remember(batch, stamp) { connection.merged(batch.items[0]) }
        val isRead = batch.isSingle && item.read == true
        val moving = remember(download, batch) { sync?.progress(batch.items) }
        Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().alpha(if (picks && isHere) 0.55f else 1f)
                   .then(if (picks) Modifier.toggleable(choice.has(batch.items), !isHere, Role.Checkbox) { choice.toggle(batch.items) } else Modifier.clickable(role = Role.Button) { open(batch) })
                   .padding(horizontal = 21.dp)) {
            Row(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(12.dp)) {
                if (picks) PickMark(choice.has(batch.items))
                Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                    Text(if (batch.isSingle) item.title else batch.name, style = Spark.row, fontWeight = if (isRead) FontWeight.Normal else FontWeight.Medium,
                         color = if (isRead) Spark.colors.muted else Spark.colors.ink, maxLines = 3, overflow = TextOverflow.Ellipsis)
                    val about = if (batch.isSingle) item.summary.orEmpty() else batch.about
                    if (about.isNotEmpty()) Text(about, color = Spark.colors.muted, style = Spark.note, maxLines = if (batch.isSingle) 2 else 1, overflow = TextOverflow.Ellipsis)
                    Row(Modifier.fillMaxWidth().padding(top = 3.dp), Arrangement.spacedBy(10.dp)) {
                        Text(facts(batch), Modifier.weight(1f), Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        if (!isDone) Icon(painterResource(R.drawable.cloud), "还没有下载", Modifier.size(15.dp).align(Alignment.CenterVertically), Spark.colors.muted)
                        Meta(moving?.let { "正在下载${it.first} / ${it.second}" } ?: if (isDone) "已下载" else moment(batch.updated))
                    }
                }
            }
            HorizontalDivider(color = Spark.colors.rule)
        }
    }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        SubTop(part.title, { place.open(null) }, siblings) { PictureButton(R.drawable.search, "搜索云端") { place.search(part) } }
        PullToRefreshBox(pulled, {
            pulled = true
            scope.launch { try { connection.refreshGuests() } finally { pulled = false } }
        }, Modifier.weight(1f).fillMaxWidth()) {
            LazyColumn(Modifier.fillMaxSize(), place.gatheredRows("云端"), PaddingValues(bottom = if (download.download == null && choice.picked == null) LocalRoom.current else 21.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                item("head") {
                    val status = if (there.last == null && (guests?.tally?.all ?: 0) == 0) "" else guests?.since.let { since ->
                        if (since == null) "共${guests?.tally?.all ?: 0}篇" else {
                            val before = "上次登录" + (if (isToday(since)) "今天" else "") + moment(since)
                            before + ((guests?.tally?.new ?: 0).takeIf { it > 0 }?.let { "，之后更新${it}篇" } ?: "，之后没有更新")
                        }
                    }
                    ChoosingLine(choice, status, everything.count { choice.has(it.items) }, all.flatMap { it.items })
                }
                val problem = there.problem
                if (problem != null) item("problem") { Inset { Note(problem, "重试") { scope.launch { connection.refreshGuests() } } } }
                else if (failed && shelf == null) item("failed") { Inset { Note("这里的资料读不出来。") } }
                val known = shelf
                if (known == null) { if (!failed) item("working") { Inset { Working("正在读取…") } } }
                else {
                    if (all.isNotEmpty() || sort != null) item("chips") {
                        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 21.dp), Arrangement.spacedBy(8.dp)) {
                            for (one in listOf(null) + CloudBatch.Sort.entries) Choice(one?.let { "${it.title} ${known.count(it)}" } ?: "全部", sort == one) { place.cloudSort = one; place.shown = PAGE }
                        }
                    }
                    if (all.isEmpty() && there.last != null) item("empty") { Inset { Note(if (sort == null) "云端还没有文章。" else "这一类还没有内容。") } }
                    if (new.isNotEmpty()) item("new") { SectionTitle("上次登录以来") }
                    items(new, { it.id }) { row(it) }
                    if (earlier.isNotEmpty() && new.isNotEmpty()) item("before") { SectionTitle("更早") }
                    items(earlier.take(place.shown), { it.id }) { row(it) }
                    if (earlier.size > place.shown) item("more") { Inset { PlainButton("再往前看") { place.shown += PAGE } } }
                }
            }
        }
        DownloadBar(choice, everything.flatMap { it.items }, "可以选整场会议、整个节目或单篇")
    }
}
