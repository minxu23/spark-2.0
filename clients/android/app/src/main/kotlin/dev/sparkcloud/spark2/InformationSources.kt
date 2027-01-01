package dev.sparkcloud.spark2

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.HorizontalDivider
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*

sealed interface InformationScope {
    data object All : InformationScope
    data object Pinned : InformationScope
    data class Group(val name: String) : InformationScope
}

@Composable
internal fun SourceSearch(place: Place) {
    SearchCapsule(place.picks["info.query"].orEmpty(), { place.picks["info.query"] = it }, "搜索来源")
}

@Composable
internal fun ColumnScope.InformationSources(connection: Connection, place: Place, showSearch: Boolean) {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val change by connection.changes.collectAsStateWithLifecycle()
    val subs = session.subscriptions
    LaunchedEffect(subs) { subs?.open() }
    val feeds = subs?.state?.collectAsStateWithLifecycle()?.value?.feeds.orEmpty()
    val groups = remember(feeds) { feeds.filter { it.kind == "信息" && it.group.isNotBlank() }.associate { it.title to it.group } }
    var sources by remember(connection) { mutableStateOf<List<ShelfFacets.Count>?>(null) }
    var failed by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(connection, change, stamp, retry) {
        failed = false
        try { sources = connection.informationSources() } catch (_: LocalLibrary.Problem) { failed = true }
    }
    val prefs = LocalContext.current.getSharedPreferences("brain-sources", android.content.Context.MODE_PRIVATE)
    var pins by remember { mutableStateOf(prefs.getStringSet("pins", emptySet()).orEmpty().toSet()) }
    val query = place.picks["info.query"].orEmpty()
    val scope = place.informationScope
    val pinnedOnly = scope == InformationScope.Pinned
    val active = (scope as? InformationScope.Group)?.name?.takeIf { it in groups.values }.orEmpty()
    var choosing by remember { mutableStateOf(false) }
    val shown = remember(sources, active, groups, query, pins, pinnedOnly) {
        sources.orEmpty().filter { it.name.contains(query.trim(), true) && (if (pinnedOnly) it.name in pins else active.isEmpty() || groups[it.name] == active) }
            .sortedByDescending { it.name in pins }
    }
    val wide = place.shape == Shape.OPEN && place.aside
    val matching = remember(sources, query) { sources.orEmpty().filter { it.name.contains(query.trim(), true) } }
    val counts = remember(matching, groups) { matching.groupingBy { groups[it.name] }.eachCount() }
    val pinned = remember(matching, pins) { matching.filter { it.name in pins } }
    fun open(name: String) {
        place.picks["info.child"] = name
        place.part = ShelfFilter(category = "信息", source = name)
    }
    Box(Modifier.fillMaxWidth().weight(1f)) {
        Column(Modifier.fillMaxSize().padding(end = if (wide) detailRailWidth else 0.dp)) {
            BrainBlock {
                if (showSearch) SourceSearch(place)
                if (!wide) BrainLine("${shown.size} 个来源", if (pinnedOnly) "已固定" else active.ifEmpty { "来源分类" }) { choosing = true }
            }
            LazyColumn(Modifier.weight(1f), place.gatheredRows("信息 来源"), contentPadding = PaddingValues(bottom = LocalRoom.current)) {
                when {
                    failed -> item { Note("来源读取失败", "重试") { retry++ } }
                    sources == null -> item { Working("正在读取…") }
                    shown.isEmpty() -> item { BrainBlock { Meta("没有符合的来源，可切换到按文章浏览。") } }
                }
                items(shown, key = { it.name }) { source ->
                    BrainBlock {
                        Row(Modifier.fillMaxWidth()) {
                            Box(Modifier.weight(1f)) {
                                SideLine(source.name, "${source.count} 篇 · ${source.unread ?: 0} 篇未读") {
                                    open(source.name)
                                }
                            }
                            PlainLink(if (source.name in pins) "取消固定" else "固定") {
                                pins = if (source.name in pins) pins - source.name else pins + source.name
                                prefs.edit().putStringSet("pins", pins).apply()
                            }
                        }
                        HorizontalDivider(color = Spark.colors.rule)
                    }
                }
            }
        }
        BrowseRail(place, connection, "分类", wide, choosing, { choosing = false }) { close ->
            LazyColumn(Modifier.fillMaxSize(), place.gatheredRows("信息 分类"), contentPadding = PaddingValues(bottom = railBottom())) {
                item {
                    SideLine("全部来源", matching.size.toString(), active.isEmpty() && !pinnedOnly) { place.informationScope = InformationScope.All; close() }
                    SideLine("已固定", pinned.size.toString(), pinnedOnly) { place.informationScope = InformationScope.Pinned; close() }
                }
                items(groups.values.distinct().sorted()) { name ->
                    SideLine(name, (counts[name] ?: 0).toString(), name == active) { place.informationScope = InformationScope.Group(name); close() }
                }
                if (pinned.isNotEmpty()) item { SideTitle("固定订阅源") }
                items(pinned) { source -> SideLine(source.name, source.count.toString()) { close(); open(source.name) } }
            }
        }
    }
}
