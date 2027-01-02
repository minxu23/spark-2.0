package dev.sparkcloud.spark2

import android.content.Context
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.BatchLimit
import dev.sparkcloud.spark2.core.BatchTask
import dev.sparkcloud.spark2.core.batchItems
import dev.sparkcloud.spark2.core.Feed
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.isShared
import dev.sparkcloud.spark2.core.Subscriptions
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

private val Subscriptions.State.status: String
    get() {
        progress?.let { return "正在检查订阅，${it.done}/${it.total}" }
        result?.let { words -> return (told?.let { agoText(it) + "检查，" } ?: "") + words }
        val last = lastChecked ?: return feeds.count { it.checked == null }.let { if (it == feeds.size) "订阅还没有检查过" else "有${it}个订阅还没有检查过" }
        return agoText(last) + "检查过订阅"
    }

/** The subscriptions of this phone by the groups that the person gave them, as in Spark 1.0. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun SubscriptionsScreen(session: MobileSession, subscriptions: Subscriptions, place: Place) {
    val context = LocalContext.current
    val look = (context.applicationContext as SparkApp).look
    val state by subscriptions.state.collectAsStateWithLifecycle()
    val route = place.over as? Place.Over.Feeds ?: return
    val desk = route.position ?: FeedDesk(place.resumeFeeds).also { route.position = it }
    LaunchedEffect(route) { place.resumeFeeds = null }
    val rows = desk.rows
    var kind by desk.kind
    var words by desk.words
    var turned by desk.turned
    var adding by rememberSaveable { mutableStateOf(place.want == Place.Want.FEED) }
    LaunchedEffect(Unit) { place.want = null }
    var changing by desk.changing
    LaunchedEffect(route) { place.picks.remove("subscription.detail")?.let { changing = it } }
    var listing by remember { mutableStateOf<Subscriptions.Listing?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var menu by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null) session.work {
            problem = null
            listing = context.contents(uri)?.let { subscriptions.listing(it) }
            if (listing == null) problem = "这个文件里没有订阅清单。请选择 OPML 文件，或 Spark 1.0的订阅清单。"
        }
    }
    val close = { subscriptions.forgetProblem(); place.over = null }
    val open = { feed: Feed -> close(); place.open(ShelfFilter(source = feed.title)) }
    val check = { ids: Set<String>? -> session.work { subscriptions.check(ids) } }
    val stamp by session.openLibrary()!!.store.stamp.collectAsStateWithLifecycle()
    LaunchedEffect(stamp, state.progress == null) { subscriptions.open(); subscriptions.count() }

    changing?.let { id ->
        val feed = state.feeds.firstOrNull { it.id == id }
        if (feed != null) return FeedScreen(session, subscriptions, state, feed, place, desk, open) { changing = null }
        if (state.loaded) changing = null
    }
    desk.cataloguePage?.let { page ->
        return CatalogueScreen(session, subscriptions, place, desk, page, state.feeds.firstOrNull { it.id == page.id }?.title ?: "全部内容")
    }
    listing?.let { list -> return ImportScreen(session, subscriptions, list) { listing = null } }

    val wanted = words.trim()
    var status by desk.status
    var category by desk.group
    val categories = remember(state.feeds, state.tallies, kind, wanted, look.feedOrder, status) {
        state.feeds.filter { feed ->
            when (status) {
                "暂停" -> feed.paused
                "未收录" -> state.tally(feed)?.count ?: 0 == 0
                "检查失败" -> !feed.paused && feed.failure != null
                else -> true
            }
        }.filter { (kind.isEmpty() || it.kind == kind) && (wanted.isEmpty() || it.title.contains(wanted, true) || it.group.contains(wanted, true)) }
            .groupBy { it.group.ifEmpty { it.kind } }.mapValues { state.sorted(it.value, look.feedOrder) }
            .toList().sortedWith(compareBy<Pair<String, List<Feed>>, Any>(java.text.Collator.getInstance(java.util.Locale.CHINA)) { it.first }.thenBy { it.first })
    }
    val groups = categories.filter { category.isEmpty() || it.first == category }
    val visible = groups.flatMap { it.second }
    val pending = visible.sumOf { subscriptions.candidates(it).size }
    desk.queue?.let { queue ->
        return CollectionQueue(session, subscriptions, visible, place,
            desk.snapshot(), queue) { desk.queue = null }
    }
    BackHandler(!adding, onBack = close)
    BrainDetail(place, "订阅管理", "返回", close, {
        Buttons {
            if (state.progress != null) PictureButton(R.drawable.clear, "停止检查", subscriptions::stop)
            else if (state.feeds.isNotEmpty()) PictureButton(R.drawable.refresh, "刷新" + kind.ifEmpty { "全部" }) {
                check(state.feeds.filter { !it.paused && (kind.isEmpty() || it.kind == kind) }.map { it.id }.toSet())
            }
            PictureButton(R.drawable.add, "添加订阅") { adding = true }
            Box {
                PictureButton(R.drawable.more, "更多操作") { menu = true }
                DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                    OrderItems(Subscriptions.Order.entries, look.feedOrder, { it.title }) { look.feedOrder = it; menu = false }
                    HorizontalDivider(color = Spark.colors.rule)
                    DropdownMenuItem({ Text("导入订阅清单") }, { menu = false; try { picker.launch("*/*") } catch (_: android.content.ActivityNotFoundException) { problem = "这台手机上没有可以选文件的应用。" } })
                }
            }
        }
    }, sidebar = {
        SideTitle("分类")
        SideLine("全部分类", "${categories.sumOf { it.second.size }}个来源", isNow = category.isEmpty()) { category = "" }
        categories.forEach { (name, feeds) ->
            SideLine(name, "${feeds.size}个来源", isNow = category == name) { category = name }
        }
    }) {
        LazyColumn(Modifier.fillMaxSize(), state = rows, contentPadding = PaddingValues(bottom = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            item("head") {
                Inset {
                    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
                        if (category.isNotEmpty()) BrainLine("当前分类 · $category", "清除分类", color = Spark.colors.muted) { category = "" }
                        if (state.feeds.isNotEmpty()) Meta(state.status)
                        if (pending > 0) PlainButton("待选$pending" + when (kind) { "播客" -> "期"; "" -> "项"; else -> "篇" }) { desk.queue = QueuePosition() }
                        (problem ?: state.problem)?.let { Note(it) }
                        if (state.damaged > 0) Note("有${state.damaged}个订阅读不出来，文件仍在这台手机上。")
                        val failed = visible.filter { !it.paused && it.failure != null }
                        if (failed.isNotEmpty() && state.progress == null) PlainButton("重试没有打开的${failed.size}个") { check(failed.map { it.id }.toSet()) }
                        if (!state.loaded) Working("正在读取…")
                        else if (state.feeds.isEmpty()) Note("还没有订阅。可以加网站、博客、播客、YouTube 频道或播放列表，新内容会直接进书架。", "添加订阅") { adding = true }
                        else Field(words, { words = it }, "搜索名称或分组", hint = "搜索名称或分组", keyboard = KeyboardOptions(autoCorrectEnabled = false, imeAction = ImeAction.Search))
                        if (kind.isNotEmpty() || state.feeds.map { it.kind }.distinct().size > 1) Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(6.dp)) {
                            Choice("全部", kind.isEmpty()) { kind = "" }
                            Feed.KINDS.forEach { name -> Choice(name, kind == name) { kind = name } }
                        }
                        if (state.feeds.isNotEmpty()) Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                            listOf("全部状态", "暂停", "未收录", "检查失败").forEach { name ->
                                BrainTab(name, status == name) { status = name }
                            }
                        }
                    }
                }
            }
            if (groups.isEmpty() && state.feeds.isNotEmpty()) item("none") { Inset { Note("没有符合的订阅。") } }
            groups.forEach { (name, feeds) ->
                // Short groups are open and long ones closed. A search opens all.
                val isOpen = wanted.isNotEmpty() || (feeds.size <= 8) != (name in turned)
                item("group $name") {
                    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(end = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                        val unread = state.unread(feeds)
                        FoldingTitle(name, if (unread > 0) "${unread}篇未读" else "${feeds.size}个", isOpen, Modifier.weight(1f)) { if (wanted.isEmpty()) turned = if (name in turned) turned - name else turned + name }
                        var more by remember { mutableStateOf(false) }
                        Box {
                            IconButton({ more = true }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.more), "「$name」这一组", tint = Spark.colors.accent) }
                            DropdownMenu(more, { more = false }, containerColor = Spark.colors.bar) {
                                DropdownMenuItem({ Text("只检查这一组") }, { more = false; check(feeds.map { it.id }.toSet()) }, enabled = state.progress == null)
                                DropdownMenuItem({ Text("整理没读过的…") }, { more = false; place.wish.ask(session, place) { subscriptions.unread(feeds.mapTo(HashSet()) { it.title }) } })
                            }
                        }
                    }
                }
                if (isOpen) items(feeds, { it.id }) { feed ->
                    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().combinedClickable(role = Role.Button, onClickLabel = "打开它的文章", onLongClickLabel = "设置", onLongClick = { changing = feed.id }) { open(feed) }
                            .heightIn(min = 56.dp).padding(start = 21.dp, end = 9.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                        val tally = state.tally(feed)
                        Column(Modifier.weight(1f).padding(vertical = 8.dp), Arrangement.spacedBy(3.dp)) {
                            Text(feed.title, fontWeight = FontWeight.Medium)
                            Text(detail(feed, tally), color = if (feed.failure == null) Spark.colors.muted else Spark.colors.warm, style = Spark.meta)
                        }
                        val unread = tally?.unread ?: 0
                        if (unread > 0) Text("$unread", Modifier.background(Spark.colors.side, CircleShape).padding(horizontal = 8.dp, vertical = 1.dp).semantics { contentDescription = "${unread}篇未读" },
                                             color = Spark.colors.accent, style = Spark.meta, fontWeight = FontWeight.Medium)
                        IconButton({ check(setOf(feed.id)) }, Modifier.size(48.dp), enabled = state.progress == null && !feed.paused) {
                            Icon(painterResource(R.drawable.refresh), "检查「${feed.title}」", tint = if (state.progress == null) Spark.colors.accent else Spark.colors.muted)
                        }
                        IconButton({ changing = feed.id }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.more), "「${feed.title}」的设置", tint = Spark.colors.muted) }
                    }
                }
            }
            if (state.feeds.isNotEmpty()) item("automatic") {
                Inset { Toggle("打开 Spark 时自动检查", "距上次检查满一小时才会再检查。只读文字，不下载音频和视频。", state.isAutomatic) { on -> session.work { subscriptions.setAutomatic(on) } } }
            }
        }
    }
    if (adding) AddFeedScreen(subscriptions, state, pick = { desk.cataloguePage = CataloguePosition(it) }) { adding = false }
}

private fun detail(feed: Feed, tally: LocalLibrary.Tally?): String = if (feed.paused) "已暂停" else if (feed.manual && feed.failure == null) "手动更新" else feed.failure
    ?: if (tally == null) feed.kind + if (feed.checked == null) "，还没有检查" else "，还没有内容" else "${tally.count}篇，${if (isToday(tally.latest)) "今天" else shortDay(tally.latest)}更新"

/** One subscription: its articles, its name and what it leaves out. */
@Composable
private fun FeedScreen(session: MobileSession, subscriptions: Subscriptions, state: Subscriptions.State, feed: Feed, place: Place, desk: FeedDesk, open: (Feed) -> Unit, close: () -> Unit) {
    var title by rememberSaveable(feed.id) { mutableStateOf(feed.title) }
    var kind by rememberSaveable(feed.id) { mutableStateOf(feed.kind) }
    var group by rememberSaveable(feed.id) { mutableStateOf(feed.group) }
    var shortsChoice by rememberSaveable(feed.id) { mutableStateOf<Boolean?>(null) }
    var paused by rememberSaveable(feed.id) { mutableStateOf(feed.paused) }
    var manual by rememberSaveable(feed.id) { mutableStateOf(feed.manual) }
    var removing by rememberSaveable(feed.id) { mutableStateOf(false) }
    desk.cataloguePage?.let { page -> return CatalogueScreen(session, subscriptions, place, desk, page, feed.title) }
    BackHandler { if (removing) removing = false else close() }
    Box(Modifier.fillMaxSize()) {
        Box(if (removing) Modifier.clearAndSetSemantics {} else Modifier) {
            val isSame = paused == feed.paused && manual == feed.manual && title == feed.title && kind == feed.kind && group == feed.group && (shortsChoice == null || shortsChoice == feed.shortsChoice)
            BrainDetail(place, "订阅设置", "返回", close, if (isSame || title.isBlank()) null else ({
                PlainButton("保存") {
                    val old = feed.title
                    session.work {
                        subscriptions.change(feed.id, title, kind, group, shortsChoice, paused, manual)
                        // Its articles stand under the new name now.
                        val new = subscriptions.state.value.feeds.firstOrNull { it.id == feed.id }?.title
                        if (new != null && place.part == ShelfFilter(source = old)) place.part = ShelfFilter(source = new)
                    }
                    close()
                }
            }), enabled = isSame && !removing, sidebar = {
                SideTitle("当前来源")
                BrainLine(feed.title)
                Meta(feed.group.ifEmpty { feed.kind })
                Meta(if (feed.paused) "已暂停" else if (feed.manual) "手动更新" else "订阅中")
            }) {
                Page {
                if (Spark.colors.isCloudPalette) Text(feed.title, style = brainHeadline(place))
                Meta((feed.attempted ?: feed.checked)?.let { agoText(it) + "检查过。" + feed.failure.orEmpty() } ?: "还没有检查。")
                Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                    PlainButton("看它的文章", if (isSame) Spark.colors.accent else Spark.colors.muted) { if (isSame) open(feed) }
                    if (!feed.paused) PlainButton("现在检查", if (state.progress == null) Spark.colors.accent else Spark.colors.muted) { if (state.progress == null) session.work { subscriptions.check(setOf(feed.id)) } }
                }
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(
                    enabled = session.current.value?.isLocal == true, role = Role.Button
                ) { desk.cataloguePage = CataloguePosition(feed.id) }, verticalAlignment = Alignment.CenterVertically) {
                    Text(when (feed.kind) {
                        "播客" -> "全部单集"
                        "会议" -> "全部议题"
                        else -> "全部文章"
                    }, Modifier.weight(1f))
                    Text("挑选收录", color = Spark.colors.accent)
                }
                PlainButton("整理没读过的…", if (isSame) Spark.colors.accent else Spark.colors.muted) { if (isSame) place.wish.ask(session, place) { subscriptions.unread(setOf(feed.title)) } }
                Field(title, { title = it }, "名称", hint = "名称")
                FeedPlace(state, kind, { kind = it }, group) { group = it }
                Meta("改类型只影响以后收到的内容。")
                if ("youtube.com" in feed.address) Toggle("跳过短视频", "", shortsChoice ?: if (kind == feed.kind) feed.skipsShorts else feed.shortsChoice ?: Feed.skipsShortsByDefault(kind)) { shortsChoice = it }
                Toggle("暂停订阅", "暂停期间不再检查，已收录内容保留。", paused) { paused = it }
                Toggle("只手动更新", "打开 Spark 和检查全部时都跳过它，点「现在检查」才检查。", manual) { manual = it }
                SelectionContainer { Meta(feed.address) }
                PlainButton("退订", Spark.colors.warm) { removing = true }
                }
            }
        }
        if (removing) CapturePanel("退订「${feed.title}」？", { removing = false }) {
            Text((if (session.mac?.isShared(feed) == true) "Mac 和其他同步订阅的设备也会退订。" else "") +
                "停止更新。已经收到的文章会留在资料库里。", style = Spark.body)
            PlainButton("确认退订", Spark.colors.warm) {
                removing = false
                session.work { subscriptions.remove(feed.id) }
                close()
            }
            PlainButton("取消") { removing = false }
        }
    }
}

@Composable
private fun CatalogueScreen(session: MobileSession, subscriptions: Subscriptions, place: Place, desk: FeedDesk, page: CataloguePosition, title: String) {
    val id = page.id
    val close = { desk.cataloguePage = null }
    BackHandler(onBack = close)
    var problem by remember(id) { mutableStateOf<String?>(null) }
    var retry by remember(id) { mutableIntStateOf(0) }
    LaunchedEffect(id, retry) {
        if (page.catalogue == null) {
            problem = null
            try { page.catalogue = subscriptions.catalogue(id) }
            catch (refused: Subscriptions.Refused) { problem = refused.words }
        }
    }
    val catalogue = page.catalogue
    val content: @Composable ColumnScope.() -> Unit = {
        if (catalogue == null) {
            Page {
                problem?.let { Note(it, "重试") { retry++ } } ?: Working("正在读取完整清单…")
            }
        } else {
            val query = page.words.trim()
            val shown = remember(catalogue, query) {
                if (query.isEmpty()) catalogue.entries else catalogue.entries.filter { it.title.contains(query, true) }
            }
            val open = remember(shown) { shown.filterNot { it.isCollected }.mapTo(mutableSetOf()) { it.id } }
            val all = open.isNotEmpty() && page.chosen.containsAll(open)
            LazyColumn(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 26.dp), state = page.rows,
                contentPadding = PaddingValues(vertical = 12.dp)) {
                item {
                    Meta("共${catalogue.entries.size}项，已收${catalogue.entries.count { it.isCollected }}项")
                    if (catalogue.isPartial) Note("清单不完整，只列出这次读到的部分。")
                    SearchCapsule(page.words, { page.words = it }, "按标题查找")
                    TextButton(onClick = { page.chosen = if (all) page.chosen - open else page.chosen + open },
                        enabled = open.isNotEmpty(), contentPadding = PaddingValues(vertical = 8.dp)) {
                        Text(if (all) "取消全选" else "全选未收的${open.size}项", style = Spark.body,
                            color = if (open.isEmpty()) Spark.colors.muted else Spark.colors.accent)
                    }
                    if (shown.isEmpty()) Meta("没有符合的内容。")
                }
                items(shown, key = { it.id }) { entry ->
                    val facts = listOfNotNull(entry.published?.let(::plainDay), if (entry.isCollected) "已收" else null)
                    SelectionRow(entry.title, facts.joinToString(" · "), entry.id in page.chosen) { on ->
                        page.chosen = if (on) page.chosen + entry.id else page.chosen - entry.id
                    }
                }
            }
            page.message?.let { Meta(it, Modifier.padding(horizontal = 26.dp, vertical = 8.dp)) }
            if (page.chosen.isNotEmpty()) {
                fun collect(process: Boolean) {
                    val connection = session.current.value ?: return
                    if (!connection.isLocal || page.collecting) return
                    val picks = catalogue.entries.filter { it.id in page.chosen }
                    if (BatchLimit.isLarge(picks.size, session.batchDevice)) {
                        place.wish.batch = BatchRequest(subscriptions.batchItems(picks, id),
                            if (process) BatchTask.Action.process else BatchTask.Action.collect) {
                            page.message = it
                            page.chosen = emptySet()
                        }
                        return
                    }
                    page.collecting = true
                    page.message = null
                    session.work {
                        val done = subscriptions.collect(picks, id)
                        page.catalogue = catalogue.markCollected(done.taken)
                        page.chosen -= done.taken
                        val parts = mutableListOf(when {
                            done.created > 0 -> "收进书架${done.created}项"
                            done.taken.isEmpty() -> "没有收进书架"
                            else -> "所选内容已经在书架里"
                        })
                        if (done.left > 0) parts += "${done.left}项在废纸篓里，没有收"
                        subscriptions.state.value.problem?.let { parts += it }
                        if (process && done.articles.isNotEmpty() && session.current.value === connection) {
                            page.message = "正在读取正文…"
                            subscriptions.readPages(done.articles)
                            if (session.current.value === connection && desk.cataloguePage === page) {
                                place.wish.ask(session, place) { done.articles }
                            }
                        }
                        page.message = parts.joinToString("；")
                        page.collecting = false
                    }
                }
                Row(Modifier.fillMaxWidth().padding(horizontal = 21.dp, vertical = 8.dp),
                    Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                    TextButton(onClick = { collect(false) }, enabled = !page.collecting, contentPadding = PaddingValues(vertical = 8.dp)) {
                        Text("收进书架 · ${page.chosen.size}", style = Spark.body,
                            color = if (page.collecting) Spark.colors.muted else Spark.colors.accent)
                    }
                    if (session.episodes != null) SaveButton("收录并整理", !page.collecting) { collect(true) }
                }
            }
        }
    }
    if (desk.changing.value == null) {
        SheetFrame(title, "完成", close, header = { Top(title, {}) { PlainButton("完成", run = close) } }, content = content)
    } else BrainDetail(place, title, "返回", close, content = content)
}

/** The part of the shelf and the group of a subscription. */
@Composable
private fun FeedPlace(state: Subscriptions.State, kind: String, choose: (String) -> Unit, group: String, name: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
        Meta("类型")
        Feed.KINDS.forEach { one -> Choice(one, kind == one) { choose(one) } }
    }
    Column {
        Field(group, name, "分组", hint = "分组（可选）")
        if (state.groups.isNotEmpty()) Box {
            PlainButton("选已有的分组") { open = true }
            DropdownMenu(open, { open = false }, containerColor = Spark.colors.bar) { state.groups.forEach { one -> DropdownMenuItem({ Text(one) }, { open = false; name(one) }) } }
        }
    }
}

@Composable
private fun Stepper(title: String, value: Int, range: IntRange, change: (Int) -> Unit) = Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
    Text(title, Modifier.weight(1f))
    PlainButton("少一篇", if (value > range.first) Spark.colors.accent else Spark.colors.muted) { if (value > range.first) change(value - 1) }
    PlainButton("多一篇", if (value < range.last) Spark.colors.accent else Spark.colors.muted) { if (value < range.last) change(value + 1) }
}

/** An address first, then what lies there, and only then the subscription. */
@Composable
internal fun PodcastActions(place: Place, source: String, reader: Boolean = false) {
    val subscriptions = session.subscriptions ?: return
    val state by subscriptions.state.collectAsStateWithLifecycle()
    LaunchedEffect(subscriptions) { subscriptions.open() }
    if (!state.loaded) return
    val matches = state.feeds.filter { it.kind == "播客" && it.title == source }
    BrainBlock {
        BrainLine(if (reader) source else if (matches.isEmpty()) "未订阅" else "已订阅",
            if (matches.isEmpty()) "订阅节目" else "管理订阅") {
            if (matches.isEmpty()) place.over = Place.Over.JoinPodcast(source)
            else {
                matches.singleOrNull()?.let { place.picks["subscription.detail"] = it.id }
                place.over = Place.Over.Feeds()
            }
        }
        if (reader) PlainLink("查看节目") {
            if (place.tab == Place.Tab.SHELF && place.part?.category == "播客") place.open = null
            else place.open(ShelfFilter(category = "播客"))
            place.gathering = source
        }
    }
}

@Composable
internal fun AddFeedScreen(subscriptions: Subscriptions, state: Subscriptions.State, source: String? = null, pick: ((String) -> Unit)? = null, close: () -> Unit) {
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val scope = rememberCoroutineScope()
    var address by rememberSaveable { mutableStateOf("") }
    var offer by remember { mutableStateOf<Subscriptions.Offer?>(null) }
    var title by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf("") }
    var group by rememberSaveable { mutableStateOf("") }
    var start by rememberSaveable { mutableIntStateOf(5) }
    var problem by remember { mutableStateOf<String?>(null) }
    var search by remember { mutableStateOf<Job?>(null) }
    var saving by remember { mutableStateOf(false) }
    val context = LocalContext.current
    /** The person may be on another form by the time this one is done. */
    val shown = remember { mutableStateOf(true) }
    DisposableEffect(Unit) { onDispose { shown.value = false } }
    BackHandler(onBack = close)
    fun look() {
        if (search != null || offer != null || address.isBlank()) return
        problem = null
        search = scope.launch {
            try {
                val found = subscriptions.look(address)
                if (source != null && (found.kind != "播客" || !source.trim().equals(found.title.trim(), ignoreCase = true))) {
                    problem = "查到的是「${found.title}」（${found.kind}），与当前节目不一致。请核对订阅地址。"
                } else {
                    offer = found
                    title = source ?: found.title
                    kind = found.kind
                }
            } catch (refused: Subscriptions.Refused) { problem = refused.words }
            search = null
        }
    }
    val found = offer
    CapturePanel(if (source != null) "订阅节目" else if (found == null) "添加订阅" else "确认新订阅", close) {
        if (source != null) {
            BrainLine(source)
            Meta("填写这个节目的 RSS 或频道地址。已有单集、播放列表、星标和笔记会保留。")
        }
        Field(address, {
            address = it
            search?.cancel()
            search = null
            offer = null
            problem = null
        }, "网址", hint = "网址", locked = saving, keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri, imeAction = ImeAction.Search), actions = KeyboardActions(onSearch = { look() }))
        problem?.let { Note(it) } ?: Meta("网站或博客首页、RSS 地址、Apple 播客节目页、YouTube 频道或播放列表。")
        if (search != null) Working("正在查找…") else if (found == null) PlainButton("查找", if (address.isBlank()) Spark.colors.muted else Spark.colors.accent, ::look)
        if (found == null) {
            PlainButton("取消", run = close)
            return@CapturePanel
        }
        if (source != null) Meta("查找到的来源 · ${found.title}")
        if (source == null) {
            Field(title, { title = it }, "名称", hint = "名称", locked = saving)
            FeedPlace(state, kind, { kind = it }, group) { group = it }
        } else Field(group, { group = it }, "分组", hint = "分组（可选）", locked = saving)
        Stepper("最近${start}项放进书架", start, 0..20) { start = it }
        Meta("更早的不收。" + if (state.isAutomatic) "以后打开 Spark 时自动检查，新内容直接进书架。" else "以后手动检查，新内容直接进书架。")
        if (found.recent.isNotEmpty()) Panel {
            Meta("最近的内容")
            found.recent.forEach { Text(it) }
        }
        fun add(onAdded: ((String) -> Unit)?) {
            if (saving) return
            saving = true
            val submittedTitle = title
            val submittedKind = kind
            val submittedGroup = group
            val submittedStart = start
            // Goes on when the page is closed.
            session.work {
                val isDone = subscriptions.add(found, submittedTitle, submittedKind, submittedGroup, submittedStart, updates = onAdded == null)
                saving = false
                if (isDone) {
                    if (shown.value) {
                        close()
                        if (onAdded != null) subscriptions.feed(found)?.let { onAdded(it.id) }
                    }
                } else {
                    problem = subscriptions.state.value.problem ?: "没有添加成功，请再试一次。"
                    if (!shown.value) tell(context, "「$title」$problem")
                }
            }
        }
        SaveButton(if (saving) "正在添加…" else "确认订阅", !saving) { add(null) }
        if (pick != null) {
            PlainButton("列出全部，只挑几项收", if (saving) Spark.colors.muted else Spark.colors.accent) { add(pick) }
            Meta("这样添加后不自动更新，可以在订阅详情里恢复。")
        }
    }
}

@Composable
private fun ImportScreen(session: MobileSession, subscriptions: Subscriptions, listing: Subscriptions.Listing, close: () -> Unit) {
    var start by remember { mutableIntStateOf(1) }
    BackHandler(onBack = close)
    Sheet("导入订阅清单", "取消", close, if (listing.count == 0) null else ({ PlainButton("导入") { session.work { subscriptions.add(listing, start) }; close() } })) {
        Fact("可以导入", "${listing.count}个")
        if (listing.known > 0) Fact("已经订阅", "${listing.known}个")
        if (listing.left > 0) Fact("没有订阅地址，不导入", "${listing.left}个")
        Stepper("每个来源先收${start}项", start, 0..5) { start = it }
        Meta("导入后会逐个检查，来源多时要几分钟，可以随时停止。")
    }
}

/** One byte more than a list may have tells that it is too large. */
private suspend fun Context.contents(uri: Uri): ByteArray? = withContext(Dispatchers.IO) {
    try {
        contentResolver.openInputStream(uri)?.use { input ->
            val data = java.io.ByteArrayOutputStream()
            val part = ByteArray(65_536)
            while (data.size() <= 8_000_000) {
                val count = input.read(part)
                if (count < 0) break
                data.write(part, 0, count)
            }
            data.toByteArray()
        }
    } catch (_: IOException) { null } catch (_: SecurityException) { null }
}
