package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import androidx.compose.ui.platform.LocalContext
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.selection.toggleable
import dev.sparkcloud.spark2.core.LibrarySync
import dev.sparkcloud.spark2.core.ShelfItem
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.CompositingStrategy
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Gathering
import dev.sparkcloud.spark2.core.Gatherings
import dev.sparkcloud.spark2.core.MeetingRole
import dev.sparkcloud.spark2.core.Talk
import dev.sparkcloud.spark2.core.gathered
import kotlin.math.cos
import kotlin.math.sin
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup

/** A long list shows so many at first. */
internal const val PAGE = 40

/**
 * The pages 「会议」 and 「播客」: one card and below it the meetings or the programmes, and behind them one meeting with its
 * tracks and talks or one programme with its episodes. As `GatheredViews.swift`.
 */
@Composable
internal fun GatheredPages(connection: Connection, place: Place, category: String, covered: Boolean, top: @Composable () -> Unit) {
    val choice = place.choice
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var failed by remember(connection, category) { mutableStateOf(false) }
    LaunchedEffect(connection, category, stamp, changes) {
        val read = connection.gathered(category)
        failed = read == null
        if (read != null) place.gathered[category] = read
    }
    val groups = place.gathered[category]
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val name = place.gathering
    val track = place.track
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        when {
            name == null -> {
                BackHandler(!covered && connection.hasFacets) { place.open(null) }
                top()
                Listing(connection, place, category) {
                    if (groups == null) item { Inset { if (failed) Note("这里的资料读不出来。") else Working("正在读取…") } }
                    else if (groups.isEmpty()) item { Inset { Note("这里还没有资料。") } }
                    else if (category == "会议") meetings(place, groups, look) else podcasts(connection, place, groups, look)
                }
            }
            else -> {
                val group = groups?.firstOrNull { it.name == name }
                val back = { if (track != null) place.track = null else { place.gathering = null; place.picks.clear() } }
                BackHandler(!covered) { back() }
                val tab = remember { place.tab }
                Picking(place, choice, category + name, covered) { place.tab == tab && place.gathering == name }
                SubTop("", back)
                if (group == null) Inset { if (groups == null) Working("正在读取…") else Note(if (category == "会议") "这场会议已经不在资料库里。" else "这个节目已经不在资料库里。") }
                else if (category == "会议") { if (track != null) TrackPage(connection, place, group, track) else MeetingPage(connection, place, group) }
                else ShowPage(connection, place, group)
                if (group != null) DownloadBar(choice, (group.talks + group.shorts + group.roundups).map { it.item }, if (category != "会议") "可以选一期或几期" else if (group.tracks.isEmpty()) "可以选一个或几个议题" else "可以选一个或几个分会")
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ColumnScope.Listing(connection: Connection, place: Place, page: String, content: LazyListScope.() -> Unit) {
    val scope = rememberCoroutineScope()
    var pulled by remember { mutableStateOf(false) }
    // What is new of a service comes with a pull, as in the other lists.
    PullToRefreshBox(pulled, {
        pulled = true
        scope.launch {
            try {
                connection.refreshGuests()
                val category = page.substringBefore(' ').let { if (it == "节目") "播客" else if (it == "分会") "会议" else it }
                connection.gathered(category)?.let { place.gathered[category] = it }
            } finally { pulled = false }
        }
    }, Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(Modifier.fillMaxSize(), place.gatheredRows(page), PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally, content = content)
    }
}

private fun open(connection: Connection, place: Place, talk: Talk) {
    // No list of articles may have come to it, so its page is made here.
    connection.page(connection.merged(talk.item))
    place.open = talk.key
}

private fun LazyListScope.meetings(place: Place, groups: List<Gathering>, look: ListLook) {
    val byUpdate = look.meetingsByUpdate
    val sorted = if (byUpdate) groups.sortedWith(compareBy<Gathering> { it.name.isEmpty() }.thenByDescending { it.updated }.thenBy { it.name }) else groups
    val first = sorted.first()
    item("card") { CardBox { MeetingCard(first) { place.gathering = first.name; place.shown = PAGE } } }
    item("figures") { Figures("${sorted.size}场，${sorted.sumOf { it.talks.size }}个议题", byUpdate, "按会议时间", "最近更新") { look.meetingsByUpdate = it } }
    items(sorted.drop(1), { "meeting ${it.name}" }) { group ->
        Line({ place.gathering = group.name; place.shown = PAGE }) {
            Text(group.title, style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Meta("${group.talks.size}个议题")
        }
    }
}

private fun LazyListScope.podcasts(connection: Connection, place: Place, groups: List<Gathering>, look: ListLook) {
    val byTime = look.podcastsByTime
    // The newest episode of all, and its programme.
    val newest = groups.mapNotNull { group -> group.latest?.let { group to it } }.maxByOrNull { it.second.moment }
    if (newest != null) item("card") { CardBox { ShowCard(newest.first, newest.second, { place.gathering = newest.first.name; place.shown = PAGE }) { open(connection, place, newest.second) } } }
    item("figures") { Figures("${groups.size}个节目，${groups.sumOf { it.talks.size + it.shorts.size }}期", byTime, "按节目", "按时间") { look.podcastsByTime = it } }
    if (byTime) {
        val names = groups.flatMap { group -> group.talks.map { it.key to group.title } }.toMap()
        val all = groups.flatMap { it.talks }.filter { it.key != newest?.second?.key }.sortedWith(compareByDescending<Talk> { it.moment }.thenBy { it.item.id })
        months(connection, place, all, "期") { talk -> listOf(names[talk.key].orEmpty(), Gatherings.day(talk.moment)) }
    } else items(groups.filter { it.name != newest?.first?.name }, { "show ${it.name}" }) { group ->
        val latest = group.latest ?: group.shorts.firstOrNull()
        Line({ place.gathering = group.name; place.shown = PAGE }) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(group.title, Modifier.weight(1f), style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Meta("${group.talks.size + group.shorts.size}期")
            }
            if (latest != null) {
                Text(latest.title, style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Meta(listOf(Gatherings.day(latest.moment), Gatherings.length(latest.seconds)).filter { it.isNotEmpty() }.joinToString("，"))
            }
        }
    }
}

/** How much there is, and how it is sorted, between the card and the list. */
@Composable
private fun Figures(words: String, choice: Boolean, off: String, on: String, choose: (Boolean) -> Unit) {
    var menu by remember { mutableStateOf(false) }
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).heightIn(min = 48.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
        Text(words, Modifier.weight(1f), Spark.colors.muted, style = Spark.status)
        Box {
            Row(Modifier.heightIn(min = 48.dp).clickable(onClickLabel = "换一种排序", role = Role.DropdownList) { menu = true }, Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                Text(if (choice) on else off, color = Spark.colors.accent, style = Spark.status, fontWeight = FontWeight.SemiBold)
                Icon(painterResource(R.drawable.chevron), null, Modifier.size(12.dp).rotate(90f), Spark.colors.accent)
            }
            DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                for ((name, value) in listOf(off to false, on to true)) DropdownMenuItem({ Text(name, fontWeight = if (value == choice) FontWeight.SemiBold else FontWeight.Normal) }, { menu = false; choose(value) })
            }
        }
    }
}

/** One line that leads on, with a rule below it. */
@Composable
private fun Line(open: () -> Unit, content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = 21.dp)) {
        Column(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(3.dp), content = content)
        HorizontalDivider(color = Spark.colors.rule)
    }

@Composable
private fun Heading(title: String) = Text(title, Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 20.dp, bottom = 2.dp).semantics { heading() },
                                          Spark.colors.muted, style = Spark.meta, fontWeight = FontWeight.SemiBold)

/** A list under its months, [PAGE] at a time. */
private fun LazyListScope.months(connection: Connection, place: Place, all: List<Talk>, unit: String, choice: DownloadChoice? = null, facts: (Talk) -> List<String>) {
    val shown = all.take(place.shown)
    var month = ""
    for (talk in shown) {
        val of = Gatherings.month(talk.moment)
        if (of != month) { month = of; item("month $of ${talk.key}") { Heading(of) } }
        item("talk ${talk.key}") { TalkRow(connection, place, talk, facts(talk), choice = choice) }
    }
    more(place, all.size, unit)
}

private fun LazyListScope.more(place: Place, size: Int, unit: String) {
    val left = size - place.shown
    if (left > 0) item("more") { Inset { PlainButton("再显示${minOf(PAGE, left)}$unit") { place.shown += PAGE } } }
}

/** One talk or episode: its number, its title, who presents it, and what is known of when and how long. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun TalkRow(connection: Connection, place: Place, talk: Talk, extra: List<String> = emptyList(), number: Int? = null, choice: DownloadChoice? = null) {
    // The choices of this phone may be newer than the list.
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val item = remember(talk.item, stamp) { connection.merged(talk.item) }
    val isRead = item.read == true
    var menu by remember { mutableStateOf(false) }
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    val picks = choice?.picked != null
    val isHere = !LibrarySync.canTake(talk.item)
    val isDone = onPhone(talk.item)
    val canAct = !picks && connection.canChoose(item)
    val facts = (extra + Gatherings.length(talk.seconds) + if (picks && isDone) "已下载" else "").filter { it.isNotEmpty() }.joinToString("，")
    Box(Modifier.widthIn(max = 708.dp).fillMaxWidth().background(if (place.isRoomy && place.open == item.key) Spark.colors.side else Color.Transparent).finger { finger = it }) {
        Column(Modifier.alpha(if (picks && isHere) 0.55f else 1f)
                   .then(if (picks) Modifier.toggleable(choice!!.has(listOf(talk.item)), !isHere, Role.Checkbox) { choice.toggle(listOf(talk.item)) }
                         else Modifier.combinedClickable(role = Role.Button, onLongClickLabel = if (canAct) "更多操作" else null, onLongClick = if (canAct) ({ menu = true }) else null) { open(connection, place, talk) })
                   .semantics { stateDescription = if (isRead) "已读" else "未读" }.padding(horizontal = 21.dp)) {
            Row(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(12.dp)) {
                if (picks) PickMark(choice!!.has(listOf(talk.item)))
                if (number != null) Text("$number", Modifier.widthIn(min = 22.dp).padding(top = 3.dp), Spark.colors.muted, style = Spark.status)
                Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                    Text(talk.title, style = Spark.row, fontWeight = if (isRead) FontWeight.Normal else FontWeight.SemiBold, color = if (isRead) Spark.colors.muted else Spark.colors.ink,
                         maxLines = 3, overflow = TextOverflow.Ellipsis)
                    if (talk.by.isNotEmpty()) Text(talk.by, color = Spark.colors.muted, style = Spark.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (facts.isNotEmpty()) Meta(facts)
                }
            }
            HorizontalDivider(color = Spark.colors.rule)
        }
        FingerMenu(menu, finger, { menu = false }) { ItemActions(connection, item, place, isRow = true) { menu = false } }
    }
}

/** One track of a meeting. While choosing, all of its talks are ticked at once. */
@Composable
private fun TrackRow(place: Place, name: String, items: List<ShelfItem>) {
    val choice = place.choice
    val picks = choice.picked != null
    val isHere = items.none(LibrarySync::canTake)
    val isDone = items.all(::onPhone)
    val sync = takingSync()
    val download = downloads(sync)
    val moving = remember(download, items) { sync?.progress(items) }
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().alpha(if (picks && isHere) 0.55f else 1f)
               .then(if (picks) Modifier.toggleable(choice.has(items), !isHere, Role.Checkbox) { choice.toggle(items) } else Modifier.clickable(role = Role.Button) { place.track = name; place.shown = PAGE })
               .padding(horizontal = 21.dp)) {
        Row(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            if (picks) PickMark(choice.has(items))
            Text(name, Modifier.weight(1f), style = Spark.row, fontWeight = FontWeight.SemiBold)
            Meta(moving?.let { "正在下载${it.first} / ${it.second}" } ?: if (picks && isDone) "已下载" else "${items.size}")
            if (!picks) Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
        }
        HorizontalDivider(color = Spark.colors.rule)
    }
}

@Composable
private fun PageRow(title: String, open: () -> Unit) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(horizontal = 21.dp)) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(vertical = 8.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
    }
    HorizontalDivider(color = Spark.colors.rule)
}

/** A few choices in a row, of which one is on. */
@Composable
private fun Choices(all: List<String>, chosen: Int, choose: (Int) -> Unit) =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 21.dp, vertical = 4.dp), Arrangement.spacedBy(8.dp)) {
        all.forEachIndexed { at, title -> Choice(title, at == chosen) { choose(at) } }
    }

/** Two ways to look at one thing, side by side across the page. */
@Composable
private fun Segments(all: List<String>, chosen: Int, choose: (Int) -> Unit) {
    val colors = Spark.colors
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 14.dp).background(colors.side, CircleShape).padding(horizontal = 3.dp).selectableGroup()) {
        all.forEachIndexed { at, title ->
            Box(Modifier.weight(1f).heightIn(min = 48.dp).clip(CircleShape).selectable(at == chosen, role = Role.Tab) { choose(at) }.padding(vertical = 3.dp), Alignment.Center) {
                val chip = if (at != chosen) Modifier else Modifier.floating(2.dp).background(colors.segment, CircleShape)
                Box(Modifier.fillMaxWidth().then(chip).heightIn(min = 42.dp), Alignment.Center) {
                    Text(title, style = Spark.note, fontWeight = if (at == chosen) FontWeight.SemiBold else FontWeight.Normal)
                }
            }
        }
    }
}

@Composable
private fun ColumnScope.MeetingPage(connection: Connection, place: Place, group: Gathering) {
    val words = place.picks["words " + group.name].orEmpty()
    val type = { typed: String -> place.picks["words " + group.name] = typed }
    val byDate = place.picks["days " + group.name] != null
    val found = remember(group, words) { group.found(words) }
    val tracks = remember(group) { group.tracks }
    Listing(connection, place, "会议 " + group.name) {
        item("card") { CardBox { HomeCard(group, group.meetingWords(), "阅读大会总结", group.overview?.let { overview -> { open(connection, place, overview) } }) } }
        items(group.general, { "page ${it.key}" }) { PageRow(it.title) { open(connection, place, it) } }
        item("search") {
            Box(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 14.dp)) {
                Field(words, type, "搜索这场会议", hint = "搜索这场会议", ground = Spark.colors.side, shape = CircleShape,
                      leading = { Icon(painterResource(R.drawable.search), null, Modifier.size(19.dp), Spark.colors.muted) },
                      trailing = if (words.isEmpty()) null else ({ IconButton({ type("") }) { Icon(painterResource(R.drawable.clear), "清空", Modifier.size(18.dp), Spark.colors.muted) } }))
            }
        }
        when {
            words.isNotBlank() -> {
                item("count") { Heading("${found.size}个结果") }
                items(found.take(100), { "found ${it.key}" }) { TalkRow(connection, place, it, listOf(it.track.orEmpty())) }
                if (found.size > 100) item("cut") { Inset { Meta("只列前100个，多写几个字可以缩小范围。") } }
            }
            tracks.isEmpty() -> {
                item("how many") { ChoosingLine(place.choice, "${group.talks.size}个议题", group.talks.count { place.choice.has(listOf(it.item)) }, group.talks.map { it.item }) }
                numbered(connection, place, group.talks, place.choice)
            }
            else -> {
                if (place.choice.picked == null) item("view") { Segments(listOf("分会", "按日期"), if (byDate) 1 else 0) { if (it == 1) place.picks["days " + group.name] = "" else place.picks.remove("days " + group.name); place.shown = PAGE } }
                if (byDate) days(connection, place, group) else {
                    item("how many") {
                        val choice = place.choice
                        ChoosingLine(choice, "${tracks.size}个分会", tracks.count { (_, talks) -> choice.has(talks.map { it.item }) } + group.talks.count { it.track == null && choice.has(listOf(it.item)) }, group.talks.map { it.item })
                    }
                    items(tracks, { "track ${it.first}" }) { (name, talks) -> TrackRow(place, name, talks.map { it.item }) }
                    // Talks of no track still stand somewhere.
                    val others = group.talks.filter { it.track == null }
                    if (others.isNotEmpty()) { item("others") { Heading("未分会") }; numbered(connection, place, others, place.choice) }
                }
            }
        }
    }
}

/** In the order of the list of the meeting. */
private fun LazyListScope.numbered(connection: Connection, place: Place, talks: List<Talk>, choice: DownloadChoice? = null) {
    itemsIndexed(talks.take(place.shown), { _, it -> "talk ${it.key}" }) { at, talk -> TalkRow(connection, place, talk, number = at + 1, choice = choice) }
    more(place, talks.size, "个")
}

private fun LazyListScope.days(connection: Connection, place: Place, group: Gathering) {
    val zone = java.time.ZoneId.systemDefault()
    // By day, and on one day in the order of the list.
    val all = group.talks.sortedBy { java.time.Instant.ofEpochSecond(it.moment).atZone(zone).toLocalDate() }
    val years = Gatherings.year(group.first) != Gatherings.year(group.last)
    var day = ""
    for (talk in all.take(place.shown)) {
        val of = (if (years) "${Gatherings.year(talk.moment)}年" else "") + Gatherings.day(talk.moment)
        if (of != day) { day = of; item("day $of ${talk.key}") { Heading(of) } }
        item("talk ${talk.key}") { TalkRow(connection, place, talk, listOf(talk.track.orEmpty())) }
    }
    more(place, all.size, "个")
}

@Composable
private fun ColumnScope.TrackPage(connection: Connection, place: Place, group: Gathering, track: String) {
    val talks = remember(group, track) { group.talks.filter { it.track == track } }
    Listing(connection, place, "分会 " + group.name + " " + track) {
        item("head") {
            Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(bottom = 8.dp), Arrangement.spacedBy(4.dp)) {
                Text(track, Modifier.semantics { heading() }, style = Spark.heading)
                Meta("${group.title}，${talks.size}个议题")
            }
        }
        items(group.pages.filter { it.track == track }, { "page ${it.key}" }) { PageRow(it.title) { open(connection, place, it) } }
        itemsIndexed(talks, { _, it -> "talk ${it.key}" }) { at, talk -> TalkRow(connection, place, talk, number = at + 1) }
    }
}

/** The kinds of what a programme holds. Only those that are there can be chosen. */
@Composable
private fun ColumnScope.ShowPage(connection: Connection, place: Place, group: Gathering) {
    val chosen = place.picks["kind " + group.name]
    val parts = listOf("播客" to group.talks, "简讯" to group.shorts, "综述" to group.roundups).filter { it.second.isNotEmpty() }
    // What was chosen may be gone, such as after the last short was deleted.
    val part = parts.firstOrNull { it.first == chosen }
    val talks = part?.second ?: parts.flatMap { it.second }.sortedWith(compareByDescending<Talk> { it.moment }.thenBy { it.item.id })
    Listing(connection, place, "节目 " + group.name) {
        item("card") { CardBox { HomeCard(group, listOf(group.showWords(System.currentTimeMillis() / 1000)).filter { it.isNotEmpty() }, "阅读节目总结", group.overview?.let { overview -> { open(connection, place, overview) } }) } }
        // A second summary, as of an earlier run, stays within reach.
        items(group.pages, { "page ${it.key}" }) { PageRow(it.title) { open(connection, place, it) } }
        if (parts.size > 1) item("parts") {
            val titles = listOf("全部") + parts.map { it.first }
            Choices(titles, titles.indexOf(part?.first ?: "全部")) { place.picks["kind " + group.name] = titles[it]; place.shown = PAGE }
        }
        item("how many") { ChoosingLine(place.choice, "${talks.size}期", talks.count { place.choice.has(listOf(it.item)) }, talks.map { it.item }) }
        months(connection, place, talks, "期", place.choice) { talk -> listOf(if (talk.role == MeetingRole.THEME) "主题综述" else "", Gatherings.day(talk.moment)) }
    }
}

// Cards

@Composable
private fun CardBox(content: @Composable () -> Unit) = Box(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 6.dp, bottom = 4.dp)) { content() }

private val soft = Color.White.copy(alpha = 0.8f)

/** The one card of a page: the colour of the accent, white words, and a faint pattern that belongs to what it is about. */
@Composable
private fun Card(gathering: Gathering, open: (() -> Unit)? = null, pattern: Int = 148, shift: Int = 12, content: @Composable ColumnScope.() -> Unit) {
    val isDark = Spark.colors.isDark
    val number = remember(gathering) { Gatherings.pattern(gathering.name, (gathering.talks + gathering.shorts).map { it.item.title }) }
    Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(26.dp)).background(Spark.colors.accent)
            // The accent of the dark is light, which white words would not stand on.
            .drawBehind { if (isDark) drawRect(Color(0xFF101216).copy(alpha = 0.45f)) }
            .then(if (open != null) Modifier.clickable(role = Role.Button, onClick = open) else Modifier.semantics(mergeDescendants = true) {})) {
        Box(Modifier.align(Alignment.TopEnd).offset(shift.dp, (-10).dp).size(pattern.dp).graphicsLayer(alpha = 0.16f, compositingStrategy = CompositingStrategy.Offscreen)
                .drawBehind { scale(size.width / 240f, size.height / 240f, Offset.Zero) { pattern(number) } })
        Column(Modifier.fillMaxWidth().heightIn(min = 212.dp).padding(horizontal = 20.dp, vertical = 18.dp), Arrangement.Bottom, content = content)
    }
}

@Composable
private fun MeetingCard(gathering: Gathering, open: () -> Unit) = Card(gathering, open) {
    Text(gathering.title, color = Color.White, fontSize = 28.sp, lineHeight = 36.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
    Row(Modifier.fillMaxWidth().padding(top = 12.dp), Arrangement.SpaceBetween) {
        Text("${gathering.talks.size}个议题", color = soft, style = Spark.meta)
        if (gathering.tracks.isNotEmpty()) Text("${gathering.tracks.size}个分会", color = soft, style = Spark.meta)
    }
}

/** The newest episode of all. The name of its programme leads to the programme, the rest to the episode. */
@Composable
private fun ShowCard(show: Gathering, talk: Talk, openShow: () -> Unit, read: () -> Unit) = Card(show) {
    Row(Modifier.fillMaxWidth().clickable(onClickLabel = "打开这个节目", role = Role.Button, onClick = openShow).heightIn(min = 48.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(show.title, Modifier.weight(1f), Color.White, style = Spark.meta, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text("${show.talks.size + show.shorts.size}期", color = soft, style = Spark.meta)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(12.dp), soft)
    }
    Spacer(Modifier.height(16.dp))
    Column(Modifier.fillMaxWidth().clickable(onClickLabel = "阅读", role = Role.Button, onClick = read), Arrangement.spacedBy(8.dp)) {
        Text(talk.title, color = Color.White, fontSize = 22.sp, lineHeight = 30.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(listOf(Gatherings.day(talk.moment), Gatherings.length(talk.seconds)).filter { it.isNotEmpty() }.joinToString("，"), color = soft, style = Spark.meta)
    }
}

/** The card of the page of one meeting or one programme: its name, one paragraph, and the way to its summary. */
@Composable
private fun HomeCard(gathering: Gathering, words: List<String>, summary: String, open: (() -> Unit)?) = Card(gathering, open, pattern = 88, shift = 8) {
    val isLong = gathering.title.length > 20
    Text(gathering.title, color = Color.White, fontSize = if (isLong) 21.sp else 25.sp, lineHeight = if (isLong) 27.sp else 32.sp, fontWeight = FontWeight.Bold, maxLines = 2, overflow = TextOverflow.Ellipsis)
    if (words.isNotEmpty()) {
        val style = Spark.body.copy(fontSize = 15.sp, lineHeight = 23.sp, color = Color.White)
        val measurer = rememberTextMeasurer()
        BoxWithConstraints(Modifier.fillMaxWidth().padding(top = with(LocalDensity.current) { 23.sp.toDp() })) {
            // The first of the paragraphs that stands in two lines, or else the shortest.
            val width = constraints.maxWidth
            val density = LocalDensity.current
            val fitting = remember(words, width, density) { words.firstOrNull { measurer.measure(it, style, constraints = Constraints(maxWidth = width)).lineCount <= 2 } ?: words.last() }
            // A month and its day stay on one line.
            Text(fitting.replace(Regex("\\d+月\\d+日")) { found -> found.value.toList().joinToString("\u2060") }, style = style, maxLines = 2, overflow = TextOverflow.Ellipsis)
        }
    }
    if (open != null) Row(Modifier.padding(top = 10.dp), Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
        Text(summary, color = Color.White, fontSize = 14.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(12.dp), Color.White)
    }
}

/** Twelve patterns of lines, dots and blocks, drawn in a square of 240. The prototype and the iPhone have the same ones. */
private fun DrawScope.pattern(number: Int) {
    fun white(opacity: Double) = Color.White.copy(alpha = opacity.coerceIn(0.0, 1.0).toFloat())
    fun dot(x: Double, y: Double, r: Double, opacity: Double) = drawCircle(white(opacity), r.toFloat(), Offset(x.toFloat(), y.toFloat()))
    fun block(x: Double, y: Double, width: Double, height: Double, radius: Double, opacity: Double) =
        drawRoundRect(white(opacity), Offset(x.toFloat(), y.toFloat()), Size(width.toFloat(), height.toFloat()), CornerRadius(radius.toFloat()))
    fun line(path: Path, width: Double, opacity: Double) = drawPath(path, white(opacity), style = Stroke(width.toFloat(), cap = StrokeCap.Round))
    fun path(vararg points: Pair<Number, Number>) = Path().apply {
        moveTo(points[0].first.toFloat(), points[0].second.toFloat())
        for ((x, y) in points.drop(1)) lineTo(x.toFloat(), y.toFloat())
    }
    fun arc(x: Float, y: Float, r: Float) = androidx.compose.ui.geometry.Rect(x - r, y - r, x + r, y + r)
    when (number) {
        0 -> { dot(86.0, 120.0, 78.0, 0.55); dot(154.0, 120.0, 78.0, 0.55) }
        1 -> for (i in 0 until 5) block(14.0 + i * 44, 170.0 - i * 36, 34.0, 60.0 + i * 36, 17.0, 0.45 + i * 0.13)
        2 -> { for (y in listOf(40, 120, 200)) line(path(14 to y, 210 to 120), 14.0, 0.6); dot(210.0, 120.0, 24.0, 1.0) }
        3 -> listOf(14.0, 40.0, 66.0, 92.0, 113.0).forEachIndexed { i, r -> drawCircle(white(0.92 - i * 0.15), r.toFloat(), Offset(120f, 120f), style = Stroke(11f)) }
        4 -> for ((shape, opacity) in listOf(Triple(20f, 200f, 120f) to 0.38, Triple(56f, 184f, 130f) to 0.5, Triple(90f, 150f, 140f) to 0.9)) {
            val (x, end, y) = shape
            val r = (end - x) / 2
            drawPath(Path().apply { moveTo(x, 200f); lineTo(x, y); arcTo(arc(x + r, y, r), 180f, 180f, false); lineTo(end, 200f); close() }, white(opacity))
        }
        5 -> {
            listOf(42.0 to 8, 76.0 to 14, 108.0 to 22).forEachIndexed { k, (r, n) ->
                for (i in 0 until n) { val angle = i * 2 * Math.PI / n; dot(120 + r * cos(angle), 120 + r * sin(angle), 9.0, 0.9 - k * 0.2) }
            }
            dot(120.0, 120.0, 14.0, 1.0)
        }
        6 -> for (i in 0 until 36) { val isLarge = i in listOf(8, 15, 29); dot(20.0 + (i % 6) * 40, 20.0 + (i / 6) * 40, if (isLarge) 17.0 else 7.0, if (isLarge) 1.0 else 0.6) }
        7 -> {
            drawPath(Path().apply { moveTo(16f, 120f); lineTo(16f, 16f); arcTo(arc(16f, 120f, 104f), 270f, 90f, false); close() }, white(0.9))
            drawPath(path(128 to 16, 224 to 16, 224 to 112).apply { close() }, white(0.5))
            block(16.0, 128.0, 104.0, 96.0, 0.0, 0.45)
            drawPath(Path().apply { moveTo(224f, 128f); arcTo(arc(128f, 128f, 96f), 0f, 90f, false); lineTo(128f, 128f); close() }, white(0.7))
        }
        8 -> listOf(0 to 40, 34 to 34, 12 to 70, 52 to 52).forEachIndexed { i, (indent, less) -> block(16.0 + indent, 24.0 + i * 52, 208.0 - less, 38.0, 19.0, 0.9 - i * 0.16) }
        9 -> {
            drawRoundRect(white(0.9), Offset(62f, 62f), Size(116f, 116f), CornerRadius(18f), style = Stroke(11f))
            block(92.0, 92.0, 56.0, 56.0, 8.0, 0.6)
            for (v in listOf(88, 120, 152)) for (ends in listOf(path(v to 56, v to 22), path(v to 184, v to 218), path(56 to v, 22 to v), path(184 to v, 218 to v))) line(ends, 10.0, 0.55)
        }
        10 -> {
            for (points in listOf(path(40 to 58, 112 to 96, 196 to 48), path(112 to 96, 86 to 176, 176 to 160, 112 to 96), path(176 to 160, 196 to 48), path(86 to 176, 30 to 208))) line(points, 7.0, 0.5)
            for ((x, y, r) in listOf(Triple(40, 58, 14), Triple(112, 96, 24), Triple(196, 48, 17), Triple(86, 176, 18), Triple(176, 160, 13), Triple(30, 208, 11))) dot(x.toDouble(), y.toDouble(), r.toDouble(), 0.9)
        }
        else -> for ((y, opacity) in listOf(54f to 0.85, 98f to 0.72, 142f to 0.59, 186f to 0.46)) {
            line(Path().apply {
                moveTo(12f, y)
                for (i in 0 until 4) { val x = 12f + i * 54; quadraticTo(x + 27, if (i % 2 == 0) y - 44 else y + 44, x + 54, y) }
            }, 11.0, opacity)
        }
    }
}
