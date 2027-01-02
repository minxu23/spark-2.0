package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.ui.platform.LocalContext
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.*

internal data class FeedListPosition(val kind: String, val words: String, val status: String,
    val turned: Set<String>, val rows: LazyListState, val group: String = "")
internal enum class ReceiptPage(val title: String) { TASKS("整理任务"), RESULT("入库结果"), DOCUMENTS("研究资料清单"), GROUPS("相同正文") }
internal class ReceiptPosition {
    var page by mutableStateOf(ReceiptPage.TASKS)
    var query by mutableStateOf("")
    val rows = ReceiptPage.entries.associateWith { LazyListState() }
}
internal data class FeedReturn(val origin: Place.Tab, val readerTab: Place.Tab, val previous: ShelfItem.Key?,
    val key: ShelfItem.Key, val depth: Int, val records: List<Subscriptions.Collected>, val list: FeedListPosition,
    val position: ReceiptPosition)

internal class FeedDesk(resume: FeedReturn?, val rows: LazyListState = resume?.list?.rows ?: LazyListState()) {
    val kind = mutableStateOf(resume?.list?.kind.orEmpty())
    val words = mutableStateOf(resume?.list?.words.orEmpty())
    val status = mutableStateOf(resume?.list?.status ?: "全部状态")
    val group = mutableStateOf(resume?.list?.group.orEmpty())
    val turned = mutableStateOf(resume?.list?.turned.orEmpty())
    fun snapshot() = FeedListPosition(kind.value, words.value, status.value, turned.value, rows, group.value)
    val changing = mutableStateOf<String?>(null)
    var cataloguePage by mutableStateOf<CataloguePosition?>(null)
    var queue by mutableStateOf(resume?.let { QueuePosition(it) })
}

internal class CataloguePosition(val id: String) {
    var catalogue by mutableStateOf<Subscriptions.Catalogue?>(null)
    var words by mutableStateOf("")
    var chosen by mutableStateOf(emptySet<String>())
    var collecting by mutableStateOf(false)
    var message by mutableStateOf<String?>(null)
    val rows = LazyListState()
}

internal class QueuePosition(resume: FeedReturn? = null) {
    val source = mutableStateOf<String?>(null)
    val chosen = mutableStateOf(emptySet<Subscriptions.Candidate>())
    val lists = mutableMapOf<String, LazyListState>()
    val preview = mutableStateOf(false)
    val receipt = mutableStateOf(resume?.records)
    val screen = resume?.position ?: ReceiptPosition()
    var restoredRecords by mutableStateOf<List<String>?>(null)
    var restoredChoices by mutableStateOf<Set<String>?>(null)
    val previewRows = LazyListState()
    val rail = androidx.compose.foundation.ScrollState(0)
    val tabs = androidx.compose.foundation.ScrollState(0)
}

@Composable
internal fun CollectionQueue(session: MobileSession, subscriptions: Subscriptions, feeds: List<Feed>, place: Place, position: FeedListPosition, queue: QueuePosition, close: () -> Unit) {
    val context = LocalContext.current
    val groups = feeds.map { it to subscriptions.candidates(it) }.filter { it.second.isNotEmpty() }
    var source by queue.source
    val current = groups.firstOrNull { it.first.id == source } ?: groups.firstOrNull()
    var chosen by queue.chosen
    if (subscriptions.state.value.loaded) queue.restoredChoices?.let { saved ->
        LaunchedEffect(queue, saved) {
            chosen = groups.flatMap { it.second }.filter { it.selectionKey in saved }.toSet()
            queue.restoredChoices = null
        }
    }
    val included = groups.mapNotNull { (feed, items) ->
        items.filter { it in chosen }.takeIf { it.isNotEmpty() }?.let { feed to it }
    }
    val valid = included.flatMap { it.second }.toSet()
    val lists = queue.lists
    val list = lists.getOrPut(current?.first?.id.orEmpty()) { LazyListState() }
    val tabs = queue.tabs
    var preview by queue.preview
    var plan by remember { mutableStateOf(false) }
    var skipping by remember(valid, plan) { mutableStateOf(false) }
    var saving by remember { mutableStateOf(false) }
    var receipt by queue.receipt
    fun resetSelection() {
        saving = false
        plan = false
        preview = false
        chosen = emptySet()
    }
    val screen = queue.screen
    val page = screen.page
    val query = screen.query
    val back = {
        if (!saving) when {
            receipt != null && page != ReceiptPage.TASKS -> screen.page = if (page == ReceiptPage.RESULT) ReceiptPage.TASKS else ReceiptPage.RESULT
            receipt != null -> close()
            skipping -> skipping = false
            plan -> plan = false
            preview -> preview = false
            else -> close()
        }
    }
    BackHandler(onBack = back)
    queue.restoredRecords?.let { ids ->
        LaunchedEffect(queue) {
            val library = session.openLibrary()
            receipt = ids.mapNotNull { id ->
                val key = ShelfItem.Key(ResourceKind.DOC, id)
                if (library == null || library.isGone(key)) null else library.row(key)?.let { item ->
                    Subscriptions.Collected(id, item.title, item.source.orEmpty(), item.category.orEmpty())
                }
            }
            queue.restoredRecords = null
        }
        SheetFrame("入库结果", "返回", close) { Working("正在核对本机资料…") }
        return
    }
    receipt?.let { records ->
        val batches = remember(records) { subscriptions.collectedGroups(records) }
        val duplicate = batches.filter { it.size > 1 }
        LaunchedEffect(records) { place.latestReceipt = records }
        val terms = query.trim()
        val matches = records.filter { it.title.contains(terms, true) || it.source.contains(terms, true) }
        val open: (Subscriptions.Collected) -> Unit = { record ->
            place.readCollected(record.id, records, position, screen)
        }
        BrainDetail(place, page.title, "返回", back, sidebar = {
            SideTitle("已在书架")
            records.groupBy { it.source }.forEach { (source, items) ->
                SideLine(source, "${items.size}篇") { screen.query = source; screen.page = ReceiptPage.DOCUMENTS }
            }
        }) {
            LazyColumn(Modifier.fillMaxSize().padding(horizontal = 26.dp),
                state = screen.rows.getValue(page),
                contentPadding = PaddingValues(bottom = 48.dp)) {
                item { BrainLine("已收录${records.size}项") }
                subscriptions.state.value.problem?.let { item { Note(it) } }
                if (records.isEmpty()) item { Meta("没有新增内容，请返回检查待选列表。") }
                else when (page) {
                    ReceiptPage.TASKS -> item { PlainButton("查看入库结果") { screen.page = ReceiptPage.RESULT } }
                    ReceiptPage.RESULT -> item {
                        BrainLine("书架 · 已收录")
                        Meta("${records.map { it.source }.distinct().size}个来源 · ${batches.size}组资料")
                        if (duplicate.isNotEmpty()) PlainButton("查看相同正文") { screen.page = ReceiptPage.GROUPS }
                        Meta("引用关系待核对。只有正文相同的完整报道会合并显示。")
                        PlainButton("仅看本次") { screen.page = ReceiptPage.DOCUMENTS }
                        PlainButton("在书架中查看") { close(); place.over = null; place.openReceiptShelf() }
                        PlainButton("去今天查看") { close(); place.over = null; place.tab = Place.Tab.TODAY; place.choose(Place.Tab.TODAY) }
                    }
                    ReceiptPage.DOCUMENTS -> item {
                        SearchCapsule(query, { screen.query = it }, "搜索本次收录")
                        Meta("本次收录 · ${matches.size}篇")
                    }
                    ReceiptPage.GROUPS -> items(duplicate) { group ->
                        BrainLine("相同正文 · ${group.size}篇")
                        Meta("只合并显示，保留每篇原文。")
                        group.forEach { record -> SideLine(record.title, record.source) { open(record) } }
                    }
                }
                if (page != ReceiptPage.GROUPS) items(if (page == ReceiptPage.DOCUMENTS) matches else records, key = { it.id }) { record ->
                    SideLine(record.title, "${record.category} · ${record.source}") { open(record) }
                    HorizontalDivider(color = Spark.colors.rule)
                }
            }
        }
        return
    }
    val interactive = !plan && !saving
    Box(Modifier.fillMaxSize().then(if (plan) Modifier.clearAndSetSemantics {} else Modifier)) {
        if (preview) IntakePreview(place, queue.previewRows, included, valid.size, interactive, back) { plan = true }
        else BrainDetail(place, "选择收录内容", "返回", back, {
            if (valid.isNotEmpty()) PlainLink("预览所选") { preview = true }
        }, rail = place.shape == Shape.OPEN && place.aside, enabled = interactive, toggle = { place.aside = !place.aside }) {
            val wide = place.shape == Shape.OPEN && place.aside
            val options: @Composable () -> Unit = {
                for ((feed, candidates) in groups) key(feed.id) {
                    val count = candidates.count { it in chosen }
                    val gap = if (feed.title.lastOrNull()?.let { Character.isIdeographic(it.code) } == true) "" else "  "
                    BrainTab("${feed.title}$gap$count/${candidates.size}", current?.first?.id == feed.id) { source = feed.id }
                }
            }
            if (!wide) Row(Modifier.horizontalScroll(tabs).padding(horizontal = 21.dp), Arrangement.spacedBy(18.dp)) { options() }
            Row(Modifier.fillMaxSize()) {
                Column(Modifier.weight(1f).padding(bottom = LocalDetailFoot.current).padding(horizontal = 21.dp)) {
                    LazyColumn(Modifier.weight(1f), state = list, contentPadding = PaddingValues(bottom = 16.dp)) {
                        subscriptions.state.value.problem?.let { item { Note(it) } }
                        if (current == null) item { Meta("暂无待选内容") }
                        if (current != null) {
                            item {
                                val all = current.second.all { it in chosen }
                                BrainLine("待选内容 · ${current.second.size}项", if (all) "取消全选" else "全选") {
                                    chosen = if (all) chosen - current.second.toSet() else chosen + current.second
                                }
                            }
                            items(current.second, key = { it.source + "/" + it.stamp }) { item ->
                                SelectionRow(item.title, current.first.title + " · " + current.first.kind, item in chosen) { selected -> chosen = if (selected) chosen + item else chosen - item }
                            }
                        }
                    }
                    SaveButton("核对（${valid.size}）", !saving && valid.isNotEmpty()) { plan = true }
                    Spacer(Modifier.height(12.dp))
                }
                if (wide) {
                    VerticalDivider(color = Spark.colors.rule)
                    Column(Modifier.width(detailRailWidth).verticalScroll(queue.rail).padding(horizontal = 16.dp).padding(bottom = railBottom())) {
                        SideTitle("待选来源")
                        options()
                    }
                }
            }
        }
    }
    if (plan) CapturePanel("收录计划", back) {
        for ((feed, selected) in included) {
            Meta("书架 / ${feed.kind} / ${feed.title}")
            for (item in selected) BrainLine(item.title)
        }
        when {
            saving -> Working("处理中…")
            valid.isEmpty() -> Meta("所选内容已变化，请返回重新选择。")
            skipping -> {
                Note("跳过后，这些内容将从待选列表移除，已收录的资料不受影响。")
                PlainButton("确认跳过") {
                    if (!saving) {
                        saving = true
                        session.work {
                            try { subscriptions.skip(valid) } finally { resetSelection() }
                        }
                    }
                }
                PlainButton("取消") { skipping = false }
            }
            else -> {
                Meta("只收录所选内容，未选的留在待选列表。")
                SaveButton("确认收录（${valid.size}）", true) {
                    if (BatchLimit.isLarge(valid.size, session.batchDevice)) {
                        place.wish.batch = BatchRequest(subscriptions.batchItems(valid.toList()), BatchTask.Action.collect) {
                            plan = false
                            tell(context, it)
                        }
                    } else if (!saving) {
                        saving = true
                        session.work {
                            try { receipt = subscriptions.collectSelected(valid) }
                            finally { resetSelection() }
                        }
                    }
                }
                PlainButton("跳过所选") { skipping = true }
            }
        }
    }
}

internal fun Place.openReceiptShelf() {
    tab = Place.Tab.SHELF
    choose(Place.Tab.SHELF)
    shelf = null
}

@Composable
internal fun RecentReceipt(place: Place) {
    val records = place.latestReceipt
    if (records.isEmpty()) return
    val groups = remember(records) { records.groupBy { it.textGroup ?: it.id }.values.filter { it.size > 1 } }
    BrainBlock {
        BrainLine("本次收录 · ${records.size}项", "在书架中查看", run = place::openReceiptShelf)
        if (groups.isNotEmpty()) {
            Meta("发现${groups.size}组相同正文，仅合并展示，证据关系待核对。")
            var expanded by remember(records) { mutableStateOf(false) }
            PlainLink(if (expanded) "收起检查记录" else "查看检查记录") { expanded = !expanded }
            if (expanded) groups.forEach { group ->
                group.forEach { record ->
                    SideLine(record.title, record.source) {
                        place.today = ShelfItem.Key(ResourceKind.DOC, record.id)
                    }
                }
            }
        }
        PlainLink("收起入库结果") { place.latestReceipt = emptyList() }
    }
}


@Composable
private fun IntakePreview(place: Place, rows: LazyListState, included: List<Pair<Feed, List<Subscriptions.Candidate>>>, count: Int,
                          enabled: Boolean, back: () -> Unit, confirm: () -> Unit) {
    BrainDetail(place, "待收录", "返回", back, enabled = enabled, rail = place.shape == Shape.OPEN && place.aside, toggle = { place.aside = !place.aside }) {
        Row(Modifier.fillMaxSize()) {
            LazyColumn(Modifier.weight(1f).padding(horizontal = 24.dp), state = rows, contentPadding = PaddingValues(top = 16.dp, bottom = 16.dp + LocalDetailFoot.current),
                verticalArrangement = Arrangement.spacedBy(14.dp)) {
                item {
                    Meta("收录预览 · ${included.size}个来源")
                    Spacer(Modifier.height(10.dp))
                    Text(if (count == 0) "待选内容已变化" else "已选${count}篇资料", style = brainHeadline(place))
                }
                included.forEach { (feed, entries) ->
                    items(entries, key = { it.source + "/" + it.stamp }) { entry ->
                        Meta(feed.title + " · " + feed.kind)
                        Text(entry.title, style = Spark.body)
                        entry.preview.takeIf { it.isNotBlank() }?.let { Meta(it) }
                        HorizontalDivider(Modifier.padding(top = 14.dp), color = Spark.colors.rule)
                    }
                }
                item { SaveButton("查看收录计划", count > 0, confirm) }
                item { PlainLink("返回选择", back) }
            }
            if (place.shape == Shape.OPEN && place.aside) {
                VerticalDivider(color = Spark.colors.rule)
                SideColumn(Modifier.width(detailRailWidth).padding(horizontal = 16.dp)) {
                    SideTitle("收录去向")
                    included.forEach { (feed, selected) ->
                        BrainLine(feed.title)
                        Meta("书架 / ${feed.kind} · ${selected.size}篇")
                    }
                }
            }
        }
    }
}
