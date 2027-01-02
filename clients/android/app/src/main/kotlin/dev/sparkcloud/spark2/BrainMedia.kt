package dev.sparkcloud.spark2

import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal fun Place.openSingles() {
    open(ShelfFilter(category = "播客"))
    picks.remove("media.播客.pinned")
    picks.remove("media.播客.topic")
    picks.remove("media.播客.query")
    picks["media.播客.filter"] = "单集收录"
    picks["media.播客.mode"] = "talk"
}

private data class Catalog(val groups: List<Gathering>, val entries: List<MediaIndex.Row>, val warning: String?)

private suspend fun Connection.bodyMatches(category: String, words: String): Pair<Set<ShelfItem.Key>, String?> {
    if (words.isBlank()) return emptySet<ShelfItem.Key>() to null
    kotlinx.coroutines.delay(200)
    val list = contextList(ShelfFilter(category = category))
    list.reload(words.trim())
    while (list.state.value.hasMore && list.state.value.problem == null) {
        val count = list.state.value.items.size
        list.loadMore()
        if (list.state.value.items.size == count) break
    }
    val state = list.state.value
    return state.items.mapTo(HashSet()) { it.key } to (state.problem ?: if (state.isCut || state.hasMore) "正文搜索结果不完整，请缩小范围" else null)
}

/** Start from collected content. Subscription membership never determines the initial catalog. */
private fun catalog(index: MediaIndex, query: String, names: Set<String>, filter: String, meeting: Boolean, search: Pair<Set<ShelfItem.Key>, String?>): Catalog {
    val words = query.trim()
    val entries = mutableListOf<MediaIndex.Row>()
    val groups = index.sources.mapNotNull { group ->
        val subscribed = group.name in names || group.aliases.any { it in names }
        if (filter == "已订阅" && !subscribed || filter == "未订阅" && subscribed) return@mapNotNull null
        if (meeting && filter.isNotEmpty() && filter != group.media.year) return@mapNotNull null
        val matches = group.name.contains(words, true) || group.media.title.contains(words, true)
        fun includes(talk: Talk) = when (filter) {
            "单集收录" -> talk.item.singleEpisode
            "零星学习" -> talk.item.studyPlaylist
            else -> true
        } && (matches || talk.title.contains(words, true) || talk.item.key in search.first)
        if (meeting) {
            val materials = group.all.filter(::includes).distinctBy { it.key }
            if (!matches && materials.isEmpty()) return@mapNotNull null
            materials.forEach { entries.add(MediaIndex.Row(group, it)) }
            return@mapNotNull group
        }
        val visible = if (matches && filter != "单集收录" && filter != "零星学习") group else {
            val talks = group.talks.filter(::includes)
            val shorts = group.shorts.filter(::includes)
            if (talks.isEmpty() && shorts.isEmpty()) return@mapNotNull null
            group.copy(talks = talks, shorts = shorts)
        }
        (visible.talks + visible.shorts).forEach { entries.add(MediaIndex.Row(visible, it)) }
        visible
    }
    return Catalog(groups, entries.distinctBy { it.talk.key }.sortedByDescending { it.talk.moment }, search.second)
}

internal fun MediaIndex.podcastTopics(feeds: List<Feed>): Map<String, String> {
    val labels = feeds.filter { it.kind == "播客" }.associate { it.title to it.group.trim() }
    return sources.associate { group ->
        val label = (sequenceOf(group.name) + group.aliases.asSequence()).mapNotNull { labels[it] }.firstOrNull { it.isNotBlank() }
        group.name to (label ?: "未分类")
    }
}

private fun Catalog.filtered(topics: Map<String, String>, topic: String?, pinned: Boolean, pins: Set<String>): Catalog {
    fun matches(name: String) = if (pinned) name in pins else topic == null || topics[name] == topic
    return Catalog(groups.filter { matches(it.name) }.sortedByDescending { it.name in pins },
        entries.filter { matches(it.group.name) }, warning)
}

private fun Catalog.scopeCounts(names: Set<String>, byTalk: Boolean): Map<String, String> {
    val sources = groups
    val grouped = sources.groupBy { group -> group.name in names || group.aliases.any { it in names } }
    fun count(groups: List<Gathering>) = if (byTalk) "${groups.sumOf { it.talks.size + it.shorts.size }}期" else "${groups.size}档"
    val singles = sources.sumOf { group -> group.talks.count { it.item.singleEpisode } + group.shorts.count { it.item.singleEpisode } }
    val playlist = entries.count { it.talk.item.studyPlaylist }
    return mapOf("" to count(sources), "已订阅" to count(grouped[true].orEmpty()),
        "未订阅" to count(grouped[false].orEmpty()), "单集收录" to "${singles}期", "零星学习" to "${playlist}期")
}

@Composable
internal fun ColumnScope.BrainMedia(connection: Connection, place: Place, category: String, index: MediaIndex, open: (Gathering) -> Unit) {
    val meeting = category == "会议"
    val prefix = "media.$category."
    val query = place.picks[prefix + "query"].orEmpty()
    val filter = place.picks[prefix + "filter"].orEmpty()
    val byTalk = place.picks[prefix + "mode"] == "talk"
    val subscriptions = session.subscriptions
    LaunchedEffect(subscriptions) { subscriptions?.open() }
    val state = subscriptions?.state?.collectAsStateWithLifecycle()?.value
    val names = remember(state?.feeds) { state?.feeds.orEmpty().filter { it.kind == category }.mapTo(HashSet()) { it.title } }
    val options = remember(index, state?.loaded) {
        if (meeting) index.sources.map { it.media.year }.filter(String::isNotBlank).distinct().sortedDescending()
        else if (state?.loaded == true) listOf("已订阅", "未订阅", "单集收录", "零星学习") else listOf("单集收录", "零星学习")
    }
    val topics = remember(index, state?.feeds, meeting) {
        if (meeting) emptyMap() else index.podcastTopics(state?.feeds.orEmpty())
    }
    val pins = rememberPins(connection.isLocal && !meeting).names
    val pinned = place.picks.containsKey(prefix + "pinned")
    val topic = place.picks[prefix + "topic"]?.takeIf { it in topics.values }
    val caption = if (pinned) "已固定" else topic
    var railRequest by remember(category) { mutableIntStateOf(0) }
    val matches by key(connection, index, query) {
        produceState<Pair<Set<ShelfItem.Key>, String?>?>(null) {
            value = connection.bodyMatches(category, query)
        }
    }
    val result by key(index, query, matches, filter, names) {
        produceState<Catalog?>(null) {
            val found = matches ?: return@produceState
            value = withContext(Dispatchers.Default) { catalog(index, query, names, filter, meeting, found) }
        }
    }
    if (!meeting && place.over is Place.Over.PodcastScope) {
        LaunchedEffect(index, matches, query, options, names, byTalk, caption) {
            val found = matches ?: return@LaunchedEffect
            val counts = withContext(Dispatchers.Default) {
                catalog(index, query, names, "", false, found).scopeCounts(names, byTalk)
            }
            if (place.over is Place.Over.PodcastScope) place.over = Place.Over.PodcastScope(options, counts, caption)
        }
    }
    val byName = place.picks[prefix + "order"] == "name"
    val shown = remember(result, topic, topics, pinned, pins, byName) {
        result?.filtered(topics, topic, pinned, pins)?.let { rows ->
            if (!byName) rows else rows.copy(
                groups = rows.groups.sortedWith(compareByDescending<Gathering> { it.name in pins }.thenBy { it.media.title.ifBlank { it.title } }),
                entries = rows.entries.sortedBy { it.talk.title })
        }
    }
    if (place.focusKey != null) {
        val queue = remember(index, place.shelfQueue) {
            val wanted = place.shelfQueue
            val found = index.sources.asSequence().flatMap { it.all.asSequence() }
                .map { it.item }.filter { it.key in wanted }.associateBy { it.key }
            wanted.mapNotNull(found::get)
        }
        FocusReading(place, connection, queue)
        return
    }

    val label = if (meeting) "按会议" else "按节目"
    val detail = if (meeting) "按资料" else "按单集"
    var choosing by remember(category) { mutableStateOf(false) }
    val wide = place.shape == Shape.OPEN && place.aside
    if (!meeting && place.picks.containsKey("media.requestTopics")) LaunchedEffect(Unit) {
        place.picks.remove("media.requestTopics")
        railRequest++
        choosing = !wide
    }
    Box(Modifier.fillMaxWidth().weight(1f)) {
        Column(Modifier.fillMaxSize().padding(end = if (wide) detailRailWidth else 0.dp)) {
            BrainBlock {
                val total = if (byTalk) shown?.entries?.size else shown?.groups?.size
                val count = when (total) {
                    null -> category
                    0 -> "没有匹配的内容"
                    else -> total.toString() + when {
                        meeting && byTalk -> "篇资料"
                        meeting -> "场会议"
                        byTalk -> "期单集"
                        else -> "档节目"
                    }
                }
                Row(verticalAlignment = Alignment.CenterVertically) {
                    BackButton { place.open(null) }
                    BrainLine(count, if (connection.isLocal) "选材" else null,
                        focus = shown?.entries?.takeIf { it.isNotEmpty() }?.let { entries ->
                            { place.startShelfFocus(entries.take(FOCUS_LIMIT).map { it.talk.item }) }
                        }) { place.over = Place.Over.Materials() }
                }
                SearchCapsule(query, { place.picks[prefix + "query"] = it }, if (meeting) "搜索会议或议题" else "搜索单集标题、正文或节目")
                ShelfDirectoryTabs(place, category)
                if (!meeting && connection.isLocal) PlainLink("收录单集") {
                    place.want = Place.Want.EPISODE
                    place.over = Place.Over.Add
                }
                Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(14.dp)) {
                    BrainTab(label, !byTalk) { place.picks.remove(prefix + "mode") }
                    BrainTab(detail, byTalk) { place.picks[prefix + "mode"] = "talk" }
                    BrainTab(if (byName) "按标题" else "最近更新", byName) {
                        if (byName) place.picks.remove(prefix + "order") else place.picks[prefix + "order"] = "name"
                    }
                    if (!meeting) {
                        BrainTab(filter.ifBlank { "全部收录" }, filter.isNotEmpty()) {
                            place.over = Place.Over.PodcastScope(options, emptyMap(), caption)
                        }
                        if (!wide) BrainTab(caption ?: "分类", caption != null) { choosing = true }
                    } else if (!wide) BrainTab(filter.ifBlank { "年份" }, filter.isNotEmpty()) { choosing = true }
                    if (connection.isLocal) BrainTab(if (meeting) "全部会议" else "全部单集", false) { place.picks["media.collection"] = category }
                    BrainTab("推荐", false) { place.picks["media.featured"] = category }
                }
                HorizontalDivider(color = Spark.colors.rule)
            }
            if (shown == null) Working("正在读取…")
            else MediaListing(connection, place, "$category 目录 $byTalk") {
                shown.warning?.let { warning -> item { Note(warning) } }
                if (byTalk) items(shown.entries, key = { it.talk.key.toString() }) {
                    TalkRow(connection, place, it.talk, recentSource = it.group.media.title)
                } else items(shown.groups, key = { it.name }) { group ->
                    BrainBlock {
                        Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { open(group) }
                            .padding(vertical = 12.dp), Arrangement.spacedBy(4.dp)) {
                            Row(verticalAlignment = Alignment.CenterVertically) {
                                val yearColor = Spark.colors.warm
                                val title = androidx.compose.ui.text.buildAnnotatedString {
                                    append(group.media.title.ifBlank { group.title })
                                    if (meeting && group.media.year.isNotBlank()) {
                                        addStyle(androidx.compose.ui.text.SpanStyle(color = yearColor), length - group.media.year.length, length)
                                    }
                                }
                                Text(title, Modifier.weight(1f), style = Spark.body, fontWeight = FontWeight.Medium)
                                if (group.name in pins) Meta("已固定 · ")
                                Meta(if (meeting) "${group.all.distinctBy { it.key }.size}篇" else "${group.talks.size + group.shorts.size}期")
                            }
                            val latest = group.latest ?: group.shorts.firstOrNull() ?: group.overview
                            val line = listOfNotNull(topics[group.name]?.takeUnless { it == "未分类" }, latest?.title).joinToString(" · ")
                            if (line.isNotBlank()) Text(line, style = Spark.meta, color = Spark.colors.muted,
                                maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                        }
                        HorizontalDivider(color = Spark.colors.rule)
                    }
                }
            }
        }
        BrowseRail(place, connection, if (meeting) "年份" else "分类", wide, choosing, { choosing = false }, railRequest) { close ->
            val scope = RailScope(place.tab, RailKind.FILTER, prefix)
            val scroll = place.railScroll.getOrPut(scope) { androidx.compose.foundation.ScrollState(0) }
            Column(Modifier.fillMaxSize().verticalScroll(scroll).padding(bottom = railBottom())) {
                if (meeting) {
                    SideLine("全部年份", "${index.sources.size}场", isNow = filter.isEmpty()) { place.chooseScope(prefix, ""); close() }
                    val years = remember(index) { index.sources.groupingBy { it.media.year }.eachCount() }
                    options.forEach { value -> SideLine(value, "${years[value] ?: 0}场", isNow = filter == value) { place.chooseScope(prefix, value); close() } }
                } else {
                    val counts = remember(result, topics, byTalk) {
                        val rows = if (byTalk) result?.entries.orEmpty().map { it.group } else result?.groups.orEmpty()
                        rows.groupingBy { topics.getValue(it.name) }.eachCount()
                    }
                    val unit = if (byTalk) "期" else "档"
                    SideLine("全部分类", counts.values.sum().toString() + unit, isNow = caption == null) { place.clearTopic(prefix); close() }
                    val fixed = if (byTalk) result?.entries.orEmpty().count { it.group.name in pins } else result?.groups.orEmpty().count { it.name in pins }
                    SideLine("已固定", fixed.toString() + unit, isNow = pinned) { place.clearTopic(prefix); place.picks[prefix + "pinned"] = "yes"; close() }
                    topics.values.distinct().sorted().forEach { name ->
                        SideLine(name, (counts[name] ?: 0).toString() + unit, isNow = name == topic) {
                            place.clearTopic(prefix)
                            place.picks[prefix + "topic"] = name
                            close()
                        }
                    }
                }
                HorizontalDivider(color = Spark.colors.rule)
                SideTitle(if (meeting) "会议目录" else "节目目录")
                shown?.groups?.take(8)?.forEach { group -> SideLine(group.title) { close(); open(group) } }
                PlainLink("全部目录") { close(); place.picks["media.directory"] = category }
            }
        }
    }
}

private fun Place.clearTopic(prefix: String) {
    picks.remove(prefix + "topic")
    picks.remove(prefix + "pinned")
}
private fun Place.chooseScope(prefix: String, value: String) {
    clearTopic(prefix)
    if (value.isEmpty()) picks.remove(prefix + "filter") else picks[prefix + "filter"] = value
    if (value == "单集收录" || value == "零星学习") picks[prefix + "mode"] = "talk"
}

@Composable
internal fun PodcastScopePanel(connection: Connection, place: Place, scope: Place.Over.PodcastScope) {
    val prefix = "media.播客."
    val filter = place.picks[prefix + "filter"].orEmpty()
    val dismiss = { place.over = null }
    androidx.activity.compose.BackHandler(onBack = dismiss)
    CapturePanel("收录范围", dismiss) {
        for (value in listOf("") + scope.options) {
            SideLine(value.ifEmpty { "全部收录" }, scope.counts[value], isNow = filter == value) {
                place.chooseScope(prefix, value)
                dismiss()
            }
        }
        HorizontalDivider(color = Spark.colors.rule)
        SideLine("按分类筛选", scope.caption ?: "全部分类") {
            place.picks["media.requestTopics"] = "yes"
            dismiss()
        }
        if (connection.isLocal) SideLine("收录播客单集") {
            place.want = Place.Want.EPISODE
            place.over = Place.Over.Add
        }
    }
}

internal class PodcastPins(private val prefs: android.content.SharedPreferences, private val key: String?) {
    var names by mutableStateOf(key?.let { prefs.getStringSet(it, emptySet()).orEmpty().toSet() }.orEmpty())
        private set

    @Composable
    fun Action(name: String) {
        if (key == null || name.isBlank()) return
        PlainLink(if (name in names) "取消固定" else "固定") {
            val current = prefs.getStringSet(key, emptySet()).orEmpty()
            names = if (name in current) current - name else current + name
            prefs.edit().putStringSet(key, names).apply()
        }
    }
}

@Composable
internal fun rememberPins(local: Boolean): PodcastPins {
    val prefs = LocalContext.current.getSharedPreferences("brain-podcasts", android.content.Context.MODE_PRIVATE)
    val key = session.library?.root?.absolutePath?.takeIf { local }
    return remember(prefs, key) { PodcastPins(prefs, key) }
}
