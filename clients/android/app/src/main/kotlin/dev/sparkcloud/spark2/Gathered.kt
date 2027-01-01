package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.runtime.key
import androidx.compose.foundation.verticalScroll
import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.produceState
import dev.sparkcloud.spark2.core.MediaArchive
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.launch
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.foundation.selection.toggleable
import dev.sparkcloud.spark2.core.MediaIndex
import dev.sparkcloud.spark2.core.LibrarySync
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.unit.dp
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
 * The media shelves share a directory and recent articles. A detail keeps tracks, episodes and download selection.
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
    // Keep the shelf and its details on one index across group changes.
    val index by key(connection, category) {
        produceState<MediaIndex?>(null, groups) {
            value = groups?.let { withContext(Dispatchers.Default) { MediaIndex(it, category == "会议") } }
        }
    }
    val name = place.gathering
    val track = place.track
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        when {
            name == null && place.picks["media.collection"] == category && connection.isLocal -> {
                MediaCollection(connection, place, category, groups, covered, failed)
            }
            name == null -> {
                MediaShelf(connection, place, category, index, covered, failed, top)
            }
            else -> {
                val group = groups?.firstOrNull { it.name == name } ?: groups?.singleOrNull { name in it.aliases }
                val back: () -> Unit = { if (track != null) place.track = null else { place.gathering = null; place.picks.keys.removeAll { !it.startsWith("media.") } } }
                BackHandler(!covered) { back() }
                val tab = remember { place.tab }
                Picking(place, choice, category + name, covered) { place.tab == tab && place.gathering == name }
                if (Spark.colors.isCloudPalette && LocalTop.current.button == null) {
                    Row(Modifier.fillMaxWidth().padding(horizontal = Blue.margin), verticalAlignment = Alignment.CenterVertically) {
                        Row(Modifier.clickable(role = Role.Button, onClick = back).heightIn(min = 48.dp),
                            Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                            Icon(painterResource(R.drawable.back), "返回", Modifier.size(17.dp), Spark.colors.accent)
                            Text(category, style = Spark.status, color = Spark.colors.accent)
                        }
                    }
                } else SubTop(if (category == "会议" || Spark.colors.isCloudPalette) category else "", back)
                if (group == null) Inset { if (groups == null) Working("正在读取…") else Note(if (category == "会议") "这场会议已经不在资料库里。" else "这个节目已经不在资料库里。") }
                else if (category == "会议" && track != null) TrackPage(connection, place, group, track)
                else key(group.name) {
                    val directory = index
                    val editions = remember(groups, group) {
                        if (category == "会议") group.editionsIn(groups.orEmpty()) else emptyList()
                    }
                    val autoEditions = Spark.colors.isCloudPalette && place.shape == Shape.OPEN && place.aside &&
                        editions.size > 1 && place.picks["hideEditions"] != group.name
                    val openEditions = editions.size > 1 && (autoEditions || place.picks["editions"] == group.name) && choice.picked == null
                    BackHandler(openEditions && !autoEditions && !covered) { place.picks.remove("editions") }
                    BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
                        val fold = place.shape == Shape.OPEN && Spark.colors.isCloudPalette
                        val side = if (fold) detailRailWidth.takeIf { place.aside } else mediaSidebarWidth(maxWidth, LocalDensity.current.fontScale)
                        val compactAside: (@Composable () -> Unit)? = if (side != null || directory == null || fold) null else ({
                            MediaSidebar(connection, place, category, directory, current = group, compact = true)
                        })
                        Row(Modifier.fillMaxSize()) {
                            Column(Modifier.weight(1f)) {
                                if (category == "会议") MeetingPage(connection, place, group, compactAside, editions, side != null)
                                else ShowPage(connection, place, group, compactAside)
                            }
                            if (side != null) Row(Modifier.width(side)) {
                                androidx.compose.material3.VerticalDivider(color = Spark.colors.rule)
                                val scope = RailScope(place.tab, if (openEditions) RailKind.EDITIONS else RailKind.MEDIA, group.name)
                                Column(Modifier.weight(1f).padding(top = 8.dp)) {
                                    val label = if (openEditions) "历届" else if (category == "会议") "本场" else "同类"
                                    val shelf = fold && RailTabs(place, label, scope)
                                    val scroll = place.railScroll.getOrPut(scope.copy(shelf = shelf)) { androidx.compose.foundation.ScrollState(0) }
                                    if (shelf) Column(Modifier.verticalScroll(scroll).padding(horizontal = 16.dp).padding(bottom = railBottom())) {
                                        ShelfLinks(connection, place) { destination ->
                                            place.tab = Place.Tab.REVIEW
                                            place.open = null
                                            place.leaveLooks()
                                            place.look(destination)
                                        }
                                    } else if (openEditions) Column(Modifier.verticalScroll(scroll).padding(bottom = railBottom())) {
                                        EditionList(place, group, editions)
                                    } else {
                                        val list = place.mediaRailRows.getOrPut(scope) { LazyListState() }
                                        val related = if (directory != null && fold && category == "播客") relatedPrograms(directory, group) else emptyList()
                                        LazyColumn(Modifier.fillMaxSize(), state = list, contentPadding = PaddingValues(bottom = railBottom())) {
                                            if (fold && category == "会议") {
                                                items(group.talks) { talk ->
                                                    BrainBlock { SideLine("议题 · " + talk.title) { openMedia(connection, place, talk) } }
                                                }
                                            }
                                            items(related, key = { "related:" + it.name }) { other ->
                                                BrainBlock {
                                                    SideLine(other.media.title.ifBlank { other.title }, "${other.talks.size + other.shorts.size} 期") {
                                                        place.gathering = other.name
                                                        place.shown = PAGE
                                                    }
                                                }
                                            }
                                            if (directory != null) item {
                                                MediaSidebar(connection, place, category, directory, current = group)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                if (group != null) DownloadBar(choice, (group.talks + group.shorts + group.roundups).map { it.item }, if (category != "会议") "可以选一期或几期" else if (group.tracks.isEmpty()) "可以选一个或几个议题" else "可以选一个或几个分会")
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ColumnScope.MediaListing(connection: Connection, place: Place, page: String, content: LazyListScope.() -> Unit) {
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

internal fun openMedia(connection: Connection, place: Place, talk: Talk) {
    // No list of articles may have come to it, so its page is made here.
    connection.page(connection.merged(talk.item))
    place.open = talk.key
}

@Composable
private fun Heading(title: String) = Text(title, Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 20.dp, bottom = 2.dp).semantics { heading() },
                                          Spark.colors.muted, style = Spark.meta, fontWeight = FontWeight.Medium)

/** Local collections can sort complete groups. The cloud keeps its paged source list. */
@Composable
private fun ColumnScope.MediaCollection(
    connection: Connection, place: Place, category: String, groups: List<Gathering>?, covered: Boolean, failed: Boolean,
) {
    val meeting = category == "会议"
    val look = (LocalContext.current.applicationContext as SparkApp).look
    val alternate = if (meeting) look.meetingsByUpdate else look.podcastsByTime
    val back = { place.picks.remove("media.collection"); Unit }
    BackHandler(!covered, onBack = back)
    SubTop(if (meeting) "全部会议" else "全部单集", back) {
        PictureButton(R.drawable.search, "搜索") { place.search(ShelfFilter(category = category)) }
    }
    if (groups.isNullOrEmpty()) {
        Inset { when {
            failed -> Note("这里的资料读不出来。")
            groups == null -> Working("正在读取…")
            else -> Note("暂无${category}资料")
        } }
        return
    }
    val data by key(connection, category) {
        produceState<MediaArchive?>(null, groups) {
            value = withContext(Dispatchers.Default) { MediaArchive(groups, meeting) }
        }
    }
    val archive = data ?: return Inset { Working("正在读取…") }
    val sorted = if (meeting && alternate) archive.byUpdate else archive.bySource
    val total = if (meeting) "${groups.size}场，${archive.total}个议题" else "${groups.size}个节目，${archive.total}期"
    val featured = if (meeting) sorted.firstOrNull() else archive.latestShow
    val openGroup: (Gathering) -> Unit = { place.gathering = it.name; place.shown = PAGE }
    val modes = if (meeting) listOf("按会议时间", "最近更新") else listOf("按节目", "按时间")
    MediaListing(connection, place, "$category 合集") {
        if (featured != null) item("featured") {
            ArchiveCard(featured, meeting, { openGroup(featured) }) { openMedia(connection, place, it) }
        }
        item("figures") {
            Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp),
                Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text(total, Modifier.weight(1f), style = Spark.status, color = Spark.colors.muted)
                PlainLink("全部资料") { place.picks["media.archive"] = category }
            }
        }
        item("order") {
            Segments(modes, if (alternate) 1 else 0) {
                if (meeting) look.meetingsByUpdate = it == 1 else look.podcastsByTime = it == 1
                place.shown = PAGE
            }
        }
        if (!meeting && alternate) {
            if (archive.total == 0) item { Inset { Meta("暂无单集") } }
            months(connection, place, archive.timeline, "期") { talk ->
                listOf(archive.sources[talk.key].orEmpty(), if (talk.isShort) "简讯" else "", Gatherings.day(talk.moment))
            }
        } else items(if (meeting) sorted.drop(1) else sorted, { "source ${it.name}" }) { group ->
            val recent = group.latest ?: group.shorts.firstOrNull()
            val info = if (meeting) listOf(group.whenAndWhere, "${group.talks.size}个议题")
                else listOf("${group.talks.size + group.shorts.size}期", recent?.let { Gatherings.day(it.moment) }.orEmpty(),
                    recent?.let { Gatherings.length(it.seconds) }.orEmpty())
            Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button) { openGroup(group) }
                .padding(horizontal = 21.dp, vertical = 12.dp), Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
                MediaCover(group.media, meeting, Modifier.size(58.dp))
                Column(Modifier.weight(1f), Arrangement.spacedBy(4.dp)) {
                    Text(group.media.title, style = Spark.strongRow)
                    if (!meeting && recent != null) Text(recent.title, style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    Meta(info.filter(String::isNotBlank).joinToString(" · "))
                }
            }
        }
    }
}

/** A list under its months, [PAGE] at a time. */
private fun LazyListScope.months(connection: Connection, place: Place, all: List<Talk>, unit: String, choice: DownloadChoice? = null, monthly: Boolean = true, facts: (Talk) -> List<String>) {
    val shown = all.take(place.shown)
    var month = ""
    for (talk in shown) {
        val of = Gatherings.month(talk.moment)
        if (monthly && of != month) { month = of; item("month $of ${talk.key}") { Heading(of) } }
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
internal fun TalkRow(connection: Connection, place: Place, talk: Talk, extra: List<String> = emptyList(), number: Int? = null, choice: DownloadChoice? = null, recentSource: String? = null) {
    // The choices of this phone may be newer than the list.
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val item = remember(talk.item, stamp) { connection.merged(talk.item) }
    val isRead = item.read == true
    val day = if (recentSource == null) null else Gatherings.day(if (item.category == "会议") talk.updated else talk.moment)
    var menu by remember { mutableStateOf(false) }
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    val picks = choice?.picked != null
    val isHere = !LibrarySync.canTake(talk.item)
    val isDone = onPhone(talk.item)
    val canAct = !picks && connection.canChoose(item)
    val compact = Spark.colors.isCloudPalette && recentSource == null
    val details = if (compact) (listOfNotNull(talk.track, number?.toString(), talk.by) + extra).distinct() else extra
    val facts = (details + Gatherings.length(talk.seconds) + if (picks && isDone) "已下载" else "").filter { it.isNotEmpty() }.joinToString("，")
    Box((if (recentSource == null) Modifier.widthIn(max = Blue.widest) else Modifier).fillMaxWidth().background(if (place.isRoomy && place.open == item.key) Spark.colors.side else Color.Transparent).finger { finger = it }) {
        Column(Modifier.alpha(if (picks && isHere) 0.55f else 1f)
                   .then(if (picks) Modifier.toggleable(choice!!.has(listOf(talk.item)), !isHere, Role.Checkbox) { choice.toggle(listOf(talk.item)) }
                         else Modifier.combinedClickable(role = Role.Button, onLongClickLabel = if (canAct) "更多操作" else null, onLongClick = if (canAct) ({ menu = true }) else null) { openMedia(connection, place, talk) })
                   .semantics { stateDescription = if (isRead) "已读" else "未读" }.padding(horizontal = if (compact) Blue.margin else if (recentSource == null) 21.dp else 20.dp)) {
            Row(Modifier.fillMaxWidth().padding(top = 13.dp, bottom = 14.dp), Arrangement.spacedBy(12.dp)) {
                if (picks) PickMark(choice!!.has(listOf(talk.item)))
                if (!compact && number != null) Text("$number", Modifier.widthIn(min = 22.dp).padding(top = 3.dp), Spark.colors.muted, style = Spark.status)
                Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                    Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(talk.title, Modifier.weight(1f), style = Spark.row, fontWeight = if (isRead) FontWeight.Normal else FontWeight.Medium,
                            color = if (isRead) Spark.colors.muted else Spark.colors.ink,
                            maxLines = if (LocalDensity.current.fontScale >= 1.3f) Int.MAX_VALUE else if (recentSource == null) 3 else 2, overflow = TextOverflow.Ellipsis)
                        if (!day.isNullOrBlank()) Meta(day)
                    }
                    if (!compact && talk.by.isNotEmpty()) Text(talk.by, color = Spark.colors.muted, style = Spark.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (recentSource != null) {
                        Text(recentSource, color = if (item.category == "会议") Spark.colors.warm else Spark.colors.accent,
                            style = Spark.meta)
                        val excerpt = remember(item.summary, talk.title) {
                            shelfExcerpt(item.summary.orEmpty()).removePrefix(talk.title).trim()
                        }
                        if (excerpt.isNotEmpty()) Text(excerpt, color = Spark.colors.muted, style = Spark.note,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                        val line = listOfNotNull(talk.track, facts.takeIf { it.isNotBlank() },
                            "已星标".takeIf { item.starred == true }, "稍后再读".takeIf { item.later == true }).joinToString(" · ")
                        if (line.isNotBlank()) Meta(line)
                    } else if (compact) Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
                        if (facts.isNotEmpty()) Text(facts, Modifier.weight(1f), Spark.colors.muted, style = Spark.meta,
                            maxLines = if (LocalDensity.current.fontScale >= 1.3f) Int.MAX_VALUE else 1, overflow = TextOverflow.Ellipsis)
                        if (item.starred == true) Icon(painterResource(R.drawable.star_on), "已加星标", Modifier.size(14.dp), Color.Unspecified)
                    } else if (facts.isNotEmpty()) Meta(facts)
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
            Text(name, Modifier.weight(1f), style = Spark.strongRow)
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
    Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = Blue.margin).padding(top = 14.dp).background(colors.side, CircleShape).padding(horizontal = 3.dp).selectableGroup()) {
        all.forEachIndexed { at, title ->
            Box(Modifier.weight(1f).heightIn(min = 48.dp).clip(CircleShape).selectable(at == chosen, role = Role.Tab) { choose(at) }.padding(vertical = 3.dp), Alignment.Center) {
                val chip = if (at != chosen) Modifier else Modifier.floating(2.dp).background(colors.segment, CircleShape)
                Box(Modifier.fillMaxWidth().then(chip).heightIn(min = 42.dp), Alignment.Center) {
                    Text(title, style = Spark.note, fontWeight = if (at == chosen) FontWeight.Medium else FontWeight.Normal)
                }
            }
        }
    }
}

@Composable
private fun relatedPrograms(index: MediaIndex, current: Gathering): List<Gathering> {
    val feeds = session.subscriptions?.state?.collectAsStateWithLifecycle()?.value?.feeds.orEmpty()
    return remember(index, current, feeds) {
        val topics = index.podcastTopics(feeds)
        val topic = topics[current.name]
        index.sources.filter { it != current && topics[it.name] == topic }
    }
}

@Composable
private fun EditionList(place: Place, group: Gathering, editions: List<Gathering>) {
    BrainBlock {
        SideTitle("历届") { PlainLink("收起") { place.picks.remove("editions"); place.picks["hideEditions"] = group.name } }
        Meta(group.media.series)
        editions.forEach { other ->
            SideLine(other.media.year + " 年", other.talks.size.toString() + " 篇", isNow = other.name == group.name) {
                place.picks.remove("editions")
                place.gathering = other.name
            }
        }
    }
}

@Composable
private fun ColumnScope.MeetingPage(connection: Connection, place: Place, group: Gathering, aside: (@Composable () -> Unit)?,
                                    editions: List<Gathering>, wide: Boolean) {
    val words = place.picks["words " + group.name].orEmpty()
    val type = { typed: String -> place.picks["words " + group.name] = typed }
    val brainAgenda = Spark.colors.isCloudPalette
    val byDate = place.picks["days " + group.name] != null
    val found = remember(group, words) { group.found(words) }
    val tracks = remember(group) { group.tracks }
    MediaListing(connection, place, "会议 " + group.name) {
        item("card") {
            if (Spark.colors.isCloudPalette) {
                MediaTitle(group, true, { openMedia(connection, place, it) }) {
                    if (editions.size > 1 && place.choice.picked == null) PlainLink(group.media.year + " 年") {
                        if (place.shape == Shape.OPEN) {
                            place.picks.remove("hideEditions")
                            place.railShelf.remove(RailScope(place.tab, RailKind.EDITIONS, group.name))
                            place.aside = true
                        }
                        else if (place.picks["editions"] == group.name) place.picks.remove("editions")
                        else place.picks["editions"] = group.name
                    } else if (group.media.year.isNotBlank()) Meta(group.media.year + " 年")
                }
                if (!wide && place.shape != Shape.OPEN && editions.size > 1 && place.picks["editions"] == group.name && place.choice.picked == null)
                    EditionList(place, group, editions)
            } else if (editions.size < 2) MediaHeader(group, true) { openMedia(connection, place, it) }
            else {
                BrainBlock {
                    BrainLine(group.media.series, if (place.choice.picked == null) group.media.year + " 年" else null) {
                        if (place.picks["editions"] == group.name) place.picks.remove("editions")
                        else place.picks["editions"] = group.name
                    }
                    group.overview?.let { PlainLink("阅读大会总结") { openMedia(connection, place, it) } }
                    if (group.introduction.focus.isBlank() && group.about.isNotBlank()) Meta(group.about)
                }
                if (!wide && place.picks["editions"] == group.name && place.choice.picked == null)
                    EditionList(place, group, editions)
            }
        }
        if (aside != null) item("sidebar") { aside() }
        item("search") {
            Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = Blue.margin).padding(top = 14.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { SearchCapsule(words, type, "搜索这场会议") }
                if (connection.isLocal && place.choice.picked == null) PlainLink("选材") {
                    place.picks.remove("editions")
                    place.over = Place.Over.Materials(meeting = group.name)
                }
            }
        }
        val details = listOf(group.whenAndWhere, group.introduction.about, group.introduction.focus, group.about).filter(String::isNotBlank).distinct()
        if (details.isNotEmpty()) item("introduction") { IntroductionDetails("会议", details) }
        if (group.previousOverviews.isNotEmpty()) {
            item("previous") { Inset { PlainButton(if (place.picks["previous"] == null) "往期大会总结" else "收起往期总结") {
                if (place.picks.remove("previous") == null) place.picks["previous"] = group.name
            } } }
            if (place.picks["previous"] == group.name) items(group.previousOverviews, { "previous ${it.key}" }) { PageRow(it.title) { openMedia(connection, place, it) } }
        }
        items(group.general, { "page ${it.key}" }) { PageRow(it.title) { openMedia(connection, place, it) } }
        when {
            words.isNotBlank() -> {
                item("count") { Heading("${found.size}个结果") }
                items(found.take(100), { "found ${it.key}" }) { TalkRow(connection, place, it, listOf(it.track.orEmpty())) }
                if (found.size > 100) item("cut") { Inset { Meta("只列前100个，多写几个字可以缩小范围。") } }
            }
            brainAgenda && tracks.isNotEmpty() && place.choice.picked == null && place.picks["agenda " + group.name] == null -> {
                item("agenda") { BrainBlock {
                    BrainLine("本届议题 · ${group.talks.size} 篇", "分会与日期") { place.picks["agenda " + group.name] = "tracks" }
                } }
                numbered(connection, place, group.talks, place.choice)
            }
            tracks.isEmpty() -> {
                item("how many") { ChoosingLine(place.choice, "${group.talks.size}个议题", group.talks.count { place.choice.has(listOf(it.item)) }, group.talks.map { it.item }) }
                numbered(connection, place, group.talks, place.choice)
            }
            else -> {
                if (brainAgenda && place.choice.picked == null) item("all-talks") {
                    BrainBlock { PlainLink("全部议题") { place.picks.remove("agenda " + group.name) } }
                }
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
    MediaListing(connection, place, "分会 " + group.name + " " + track) {
        item("head") {
            Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(bottom = 8.dp), Arrangement.spacedBy(4.dp)) {
                Text(track, Modifier.semantics { heading() }, style = Spark.heading)
                Meta("${group.title}，${talks.size}个议题")
            }
        }
        items(group.pages.filter { it.track == track }, { "page ${it.key}" }) { PageRow(it.title) { openMedia(connection, place, it) } }
        itemsIndexed(talks, { _, it -> "talk ${it.key}" }) { at, talk -> TalkRow(connection, place, talk, number = at + 1) }
    }
}

/** The kinds of what a programme holds. Only those that are there can be chosen. */
@Composable
private fun ColumnScope.ShowPage(connection: Connection, place: Place, group: Gathering, aside: (@Composable () -> Unit)?) {
    val chosen = place.picks["kind " + group.name]
    val parts = listOf("播客" to group.talks, "简讯" to group.shorts, "综述" to group.roundups).filter { it.second.isNotEmpty() }
    // What was chosen may be gone, such as after the last short was deleted.
    val part = parts.firstOrNull { it.first == chosen }
    val wordsKey = "show.words " + group.name
    val words = place.picks[wordsKey].orEmpty()
    val selected = remember(group, chosen) {
        part?.second ?: parts.flatMap { it.second }.sortedWith(MediaArchive.newestFirst)
    }
    val talks = remember(selected, words) {
        val query = words.trim()
        if (query.isEmpty()) selected else selected.filter { it.title.contains(query, ignoreCase = true) }
    }
    val summaries = remember(talks) { talks.count { it.role == MeetingRole.THEME } }
    val count = listOfNotNull(
        "${talks.size - summaries}期".takeIf { summaries == 0 || summaries < talks.size },
        "${summaries}篇综述".takeIf { summaries > 0 },
    ).joinToString(" · ")
    val compact = Spark.colors.isCloudPalette
    MediaListing(connection, place, "节目 " + group.name) {
        item("card") {
            if (compact) MediaTitle(group, false, { openMedia(connection, place, it) }) {
                if (place.choice.picked == null) rememberPins(connection.isLocal).Action(group.name)
            } else MediaHeader(group, false) { openMedia(connection, place, it) }
        }
        if (connection.isLocal && group.name.isNotBlank()) item("subscription") { PodcastActions(place, group.name) }
        if (aside != null) item("sidebar") { aside() }
        item("search") {
            Row(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = Blue.margin, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.weight(1f)) { SearchCapsule(words, { place.picks[wordsKey] = it; place.shown = PAGE }, "搜索节目内容") }
                if (compact && connection.isLocal && place.choice.picked == null) PlainLink("选材") {
                    place.over = Place.Over.Materials(podcast = group.name)
                }
            }
        }
        val details = listOf(group.introduction.about, group.introduction.topics).filter(String::isNotBlank)
        if (details.isNotEmpty()) item("introduction") { IntroductionDetails("节目", details) }
        // A second summary, as of an earlier run, stays within reach.
        items(group.pages, { "page ${it.key}" }) { PageRow(it.title) { openMedia(connection, place, it) } }
        if (parts.size > 1) item("parts") {
            val titles = listOf("全部") + parts.map { it.first }
            Choices(titles, titles.indexOf(part?.first ?: "全部")) { place.picks["kind " + group.name] = titles[it]; place.shown = PAGE }
        }
        if (words.isNotBlank() && talks.isEmpty()) item("empty search") { Inset { Meta("没有匹配的内容") } }
        else item("how many") { ChoosingLine(place.choice, count, talks.count { place.choice.has(listOf(it.item)) }, talks.map { it.item }) }
        months(connection, place, talks, if (summaries > 0) "条" else "期", place.choice, monthly = !compact) { talk -> listOf(when { talk.isShort -> "简讯"; talk.role == MeetingRole.THEME -> "主题综述"; else -> "" }, Gatherings.day(talk.moment)) }
    }
}

// Cards

@Composable
private fun IntroductionDetails(kind: String, details: List<String>) {
    var expanded by remember(details) { mutableStateOf(false) }
    Inset {
        Column {
            PlainButton(if (expanded) "收起介绍" else "查看完整${kind}介绍") { expanded = !expanded }
            if (expanded) details.forEach { Meta(it) }
        }
    }
}

/** Twelve patterns of lines, dots and blocks, drawn in a square of 240. The prototype and the iPhone have the same ones. */
internal fun DrawScope.pattern(number: Int, ink: Color = Color.White) {
    fun white(opacity: Double) = ink.copy(alpha = ink.alpha * opacity.coerceIn(0.0, 1.0).toFloat())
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
