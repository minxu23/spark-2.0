package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsHoveredAsState
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.*

private val podcastColors = listOf(0x224967, 0xCC4500, 0x27564D, 0x554D79, 0x96590C, 0x323437, 0x0B294B, 0x0078D4, 0x1F1F1F)
private val podcastNames = listOf("声东击西", "硅谷101", "知行小酒馆", "科技早知道", "忽左忽右", "无人知晓", "semianalysis", "hubermanlab", "thediaryofaceo")
private val fallbackColors = listOf(0x224967,0x27564D,0x554D79,0x96590C,0x323437,0xA75432,0x844560,0x1D6471,0x2F4A70,0x465E93,0x2C655E,0x9E504B)
private val meetingColors = listOf(0x167BA3,0xC34E35,0x158264,0x7965C8,0x586F95,0xC15213,0x3470C9,0x087F85,0xB74D7C,0x7C7530)

private fun artwork(name: String, meeting: Boolean): Pair<Int, Color> {
    val key = name.lowercase().filterNot(Char::isWhitespace)
    val hash = key.toByteArray().fold(0u) { value, byte -> value * 31u + byte.toUByte() }
    val known = when (key) {
        "semianalysisweekly" -> 6
        "hubermanlabpodcast" -> 7
        "thediaryofaceowithstevenbartlett" -> 8
        else -> podcastNames.indexOf(key)
    }
    val motif = name.toByteArray().fold(0) { n, b -> (n * 31 + b.toUByte().toInt()) % if (meeting) 9 else 60 }
    val pattern = if (!meeting) known.takeIf { it >= 0 } ?: (9 + motif) else when (name.substringBefore(' ')) {
        "OCP" -> 6
        "All-In" -> 1
        "Agentic" -> 7
        "AI" -> 3
        else -> motif
    }
    val rgb = if (!meeting) podcastColors.getOrNull(known) ?: fallbackColors[(hash % fallbackColors.size.toUInt()).toInt()]
    else when (key.filter(Char::isLetterOrDigit)) {
        "ocp", "ocpglobalsummit", "ocpapac", "ocpapacsummit", "ocpregionalsummit" -> 0x588021
        "allinliquidity", "allinliquiditysummit" -> 0x946E0F
        "agenticaisummit", "berkeleyagenticaisummit", "berkeleyrdiagenticaisummit" -> 0x1F72DE
        "aiascent", "sequoiaaiascent", "sequoiacapitalaiascent" -> 0x0D8561
        "ycstartupschool", "ycombinatorstartupschool" -> 0xBD5713
        "neurips" -> 0x915CC4
        "wwdc", "applewwdc" -> 0x646FB7
        else -> meetingColors[(hash % meetingColors.size.toUInt()).toInt()]
    }
    return pattern % 12 to Color(rgb or 0xff000000.toInt())
}

@Composable
private fun Motif(number: Int, ink: Color, modifier: Modifier) {
    Canvas(modifier) { scale(size.width / 240f, size.height / 240f, Offset.Zero) { pattern(number, ink) } }
}

@Composable
internal fun MediaCover(source: MediaSource, meeting: Boolean, modifier: Modifier, revealed: Boolean = false) {
    val (number, color) = remember(source, meeting) { artwork(source.series, meeting) }
    val c = Spark.colors
    val shape = RoundedCornerShape(8.dp)
    BoxWithConstraints(modifier.aspectRatio(1f).clip(shape).background(if (revealed) color else c.side).border(1.dp, c.rule, shape)) {
        val name = if (source.series.lowercase().startsWith("the diary of a ceo")) "The Diary\nOf A CEO"
            else source.series.removeSuffix(" Podcast")
        val ink = if (revealed) Color.White else c.ink
        val factor = maxWidth.value / 150f / LocalDensity.current.fontScale
        Motif(number, ink.copy(alpha = 0.6f), Modifier.align(Alignment.BottomEnd).offset(y = maxWidth * 0.12f)
            .size(maxWidth * 0.72f))
        Column(Modifier.padding(maxWidth * 0.08f)) {
            val size = (if (name.length > 12) 18 else if (name.length > 7) 20 else 24) * factor
            Text(name, color = ink, fontWeight = FontWeight.Medium, fontSize = size.sp, lineHeight = (size * 1.1f).sp,
                maxLines = 2, overflow = TextOverflow.Ellipsis)
            if (meeting) Text(if (source.year.isEmpty()) "年份未知" else "${source.year} 年", color = ink,
                fontSize = (15 * factor).sp, lineHeight = (18 * factor).sp)
        }
    }
}

// Align with the visible top of the 17sp heading centred in the sidebar's 48dp row.
private val mediaTop = 24.dp

@Composable
internal fun MediaHeader(group: Gathering, meeting: Boolean, open: (Talk) -> Unit) {
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = mediaTop, bottom = 12.dp),
        Arrangement.spacedBy(18.dp), Alignment.CenterVertically) {
        MediaCover(group.media, meeting, Modifier.testTag("media-detail-cover").size(if (LocalDensity.current.fontScale > 1.25f) 82.dp else 104.dp), true)
        Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
            Text(group.media.series, fontSize = 20.sp, fontWeight = FontWeight.Medium)
            val count = if (meeting) "${group.talks.size}个议题" else "${group.talks.size + group.shorts.size}期"
            Meta(listOf(group.media.year, count, if (meeting) group.whenAndWhere else group.showWords(System.currentTimeMillis()/1000))
                .filter(String::isNotBlank).joinToString(" · "))
            group.overview?.let { PlainButton(if (meeting) "阅读大会总结" else "阅读节目总结") { open(it) } }
        }
    }
    if (meeting && group.introduction.focus.isBlank() && group.about.isNotBlank()) Inset { Meta(group.about) }
}

@Composable
internal fun ArchiveCard(group: Gathering, meeting: Boolean, open: () -> Unit, read: (Talk) -> Unit) {
    val episode = if (meeting) null else group.latest
    Column(Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = 21.dp, vertical = 8.dp)
        .clip(RoundedCornerShape(16.dp)).background(Spark.colors.side)) {
        Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(16.dp),
            Arrangement.spacedBy(14.dp), Alignment.CenterVertically) {
            MediaCover(group.media, meeting, Modifier.size(if (meeting) 92.dp else 64.dp), revealed = true)
            Column(Modifier.weight(1f), Arrangement.spacedBy(5.dp)) {
                Text(group.media.title, style = Spark.heading)
                if (meeting) Meta(listOf(group.whenAndWhere, "${group.talks.size}个议题",
                    group.tracks.size.takeIf { it > 0 }?.let { "${it}个分会" }.orEmpty()).filter(String::isNotBlank).joinToString(" · "))
                else Meta("${group.talks.size + group.shorts.size}期")
            }
        }
        if (episode != null) Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { read(episode) }
            .padding(horizontal = 16.dp).padding(bottom = 16.dp).heightIn(min = 48.dp), Arrangement.spacedBy(6.dp)) {
            Text(episode.title, style = Spark.strongRow)
            Meta(listOf(Gatherings.day(episode.moment), Gatherings.length(episode.seconds)).filter(String::isNotBlank).joinToString(" · "))
        }
    }
}

@Composable
private fun LeadCard(lead: MediaIndex.Lead, meeting: Boolean, wide: Boolean, open: () -> Unit) {
    val colors = Spark.colors
    val large = LocalDensity.current.fontScale >= 1.3f
    val source = lead.row.group.media
    val gradient = Brush.horizontalGradient(listOf(colors.control.copy(alpha = if (colors.isDark) .5f else .27f),
        colors.accent.copy(alpha = if (colors.isDark) .32f else .11f)))
    val top = if (wide) mediaTop else 10.dp
    Box(Modifier.fillMaxWidth().padding(start = 20.dp, end = 20.dp, top = top, bottom = 10.dp)
        .testTag("media-banner").clip(RoundedCornerShape(16.dp))
        .background(gradient).clickable(role = Role.Button, onClick = open)) {
        if (!large) Motif(artwork(source.series, meeting).first, colors.accent.copy(alpha = .32f),
            Modifier.align(Alignment.CenterEnd).offset(x = if (wide) 32.dp else 50.dp).size(if (wide) 182.dp else 128.dp))
        Column(Modifier.fillMaxWidth().heightIn(min = 142.dp).padding(if (wide) 22.dp else 17.dp)
            .padding(end = if (large) 0.dp else if (wide) 100.dp else 48.dp), Arrangement.spacedBy(10.dp, Alignment.CenterVertically)) {
            Text((if (lead.resumed) "接着读" else "最新发布") + "  |  " + source.title, color = colors.ink, style = Spark.meta,
                maxLines = if (large) Int.MAX_VALUE else 1, overflow = TextOverflow.Ellipsis)
            Text(lead.row.talk.title, fontSize = if (wide) 21.sp else 18.sp, lineHeight = 26.sp, fontWeight = FontWeight.Medium,
                maxLines = if (large) Int.MAX_VALUE else if (wide) 2 else 3, overflow = TextOverflow.Ellipsis)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(if (lead.resumed) "继续阅读" else "开始阅读", color = colors.accent, style = Spark.meta, fontWeight = FontWeight.Medium)
                lead.percent?.let {
                    Box(Modifier.width(if (wide) 90.dp else 60.dp).height(4.dp).clip(RoundedCornerShape(2.dp)).background(colors.rule)) {
                        Spacer(Modifier.fillMaxWidth(it / 100f).fillMaxHeight().background(colors.control))
                    }
                    Text("$it%", style = Spark.meta, color = colors.accent)
                }
            }
        }
    }
}

@Composable
private fun Tiles(groups: List<Gathering>, columns: Int, meeting: Boolean, caption: Boolean, open: (Gathering) -> Unit) {
    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(if (caption) 15.dp else 10.dp)) {
        repeat(columns) { n ->
            val group = groups.getOrNull(n)
            if (group == null) Spacer(Modifier.weight(1f)) else {
                val source = remember(group.name) { MutableInteractionSource() }
                val pressed by source.collectIsPressedAsState()
                val hovered by source.collectIsHoveredAsState()
                val count = if (meeting) "${group.talks.size}个议题" else "${group.talks.size + group.shorts.size}期"
                Column(Modifier.weight(1f).semantics { contentDescription = "${group.media.title}，$count" }
                    .hoverable(source).clickable(source, null, role = Role.Button) { open(group) }) {
                    MediaCover(group.media, meeting, Modifier.fillMaxWidth(), pressed || hovered)
                    if (caption) {
                        Text(group.media.title, Modifier.padding(top = 6.dp), style = Spark.body, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        Meta(count)
                    }
                }
            }
        }
    }
}

internal fun mediaSidebarWidth(width: Dp, fontScale: Float): Dp? =
    if (width >= 700.dp && fontScale < 1.3f) minOf(width * .32f, 295.dp) else null

@Composable
internal fun MediaSidebar(connection: Connection, place: Place, category: String, index: MediaIndex,
                          current: Gathering? = null, lead: ShelfItem.Key? = null, compact: Boolean = false) {
    val meeting = category == "会议"
    val others = remember(index, current?.name) { index.sources.filter { it.name != current?.name } }
    val recommendations = remember(index, current?.name, lead) {
        index.recommendations(lead, current?.name)
    }
    var batch by remember(recommendations) { mutableIntStateOf(0) }
    var expanded by remember(index, current?.name) { mutableStateOf(false) }

    fun directory() {
        place.picks.remove("media.collection")
        place.picks["media.query"] = ""
        place.picks["media.directory"] = category
        place.track = null
        place.gathering = null
    }

    val openGroup: (Gathering) -> Unit = { group ->
        place.track = null
        place.gathering = group.name
        place.shown = PAGE
    }

    @Composable
    fun suggested() {
        if (recommendations.isEmpty()) return
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            Text(if (current == null) "相关推荐" else "推荐阅读", Modifier.weight(1f), style = Spark.strongRow)
            if (recommendations.size > 3) PlainButton("换一批") { batch = (batch + 3) % recommendations.size }
        }
        for (offset in 0 until minOf(3, recommendations.size)) {
            val row = recommendations[(batch + offset) % recommendations.size]
            Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { openMedia(connection, place, row.talk) }.padding(vertical = 9.dp)) {
                Text(row.talk.title, style = Spark.row)
                Meta(listOf(row.group.media.title, if (meeting) "" else Gatherings.length(row.talk.seconds))
                    .filter(String::isNotBlank).joinToString(" · "))
            }
        }
    }

    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        if (compact && current != null && !expanded) {
            if (others.isNotEmpty() || recommendations.isNotEmpty()) {
                PlainButton(if (meeting) "其他会议与推荐" else "其他节目与推荐") { expanded = true }
            }
            return@Column
        }
        if (compact && current != null) PlainButton("收起推荐与目录") { expanded = false }
        if (current != null) suggested()
        if (others.isNotEmpty()) {
            val title = when {
                current != null && meeting -> "其他会议"
                current != null -> "其他节目"
                meeting -> "我的会议"
                compact -> "我的节目"
                else -> "我的播客"
            }
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text(title, Modifier.weight(1f), style = Spark.strongRow)
                PlainButton("全部 ›", run = ::directory)
            }
            if (compact && current == null) {
                val columns = if (LocalDensity.current.fontScale >= 1.3f) 2 else 4
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    others.take(4).chunked(columns).forEach { Tiles(it, columns, meeting, caption = false, open = openGroup) }
                }
            } else others.take(if (compact) 4 else 6).forEach { group ->
                val count = if (meeting) "${group.talks.size}个议题" else "${group.talks.size + group.shorts.size}期"
                val source = group.media
                BoxWithConstraints(Modifier.fillMaxWidth().semantics { contentDescription = "${source.title}，$count" }
                    .clickable(role = Role.Button) { openGroup(group) }.heightIn(min = 48.dp).padding(vertical = 5.dp),
                    contentAlignment = Alignment.CenterStart) {
                    val details = listOf(source.year, count).filter(String::isNotBlank).joinToString(" · ")
                    if (maxWidth < 230.dp || LocalDensity.current.fontScale >= 1.3f || source.series.length > 12) {
                        Column {
                            Text(source.series, style = Spark.body)
                            Meta(details)
                        }
                    } else Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                        Text(source.series, Modifier.weight(1f), style = Spark.body)
                        Meta(details)
                    }
                }
            }
        }
        if (current == null && (!compact || expanded)) suggested()
        else if (current == null && recommendations.isNotEmpty()) PlainButton("相关推荐") { expanded = true }
    }
}

@Composable
internal fun ColumnScope.MediaShelf(connection: Connection, place: Place, category: String, data: MediaIndex?,
                                    covered: Boolean, failed: Boolean, top: @Composable () -> Unit) {
    val meeting = category == "会议"
    val title = if (meeting) "我的会议" else "我的节目"
    val directory = place.picks["media.directory"] == category
    val featured = place.picks["media.featured"] == category
    val back = { if (directory) place.picks.remove("media.directory") else if (featured) place.picks.remove("media.featured") else place.open(null); Unit }
    BackHandler(!covered, onBack = back)
    if (directory) SubTop(title, back) else if (featured) SubTop("推荐", back) else if (!Spark.colors.isCloudPalette || data == null || data.sources.isEmpty()) top()
    val open: (Gathering) -> Unit = { place.gathering = it.name; place.shown = PAGE }
    if (data == null || data.sources.isEmpty()) {
        MediaListing(connection, place, category) {
            item { Inset { when {
                failed -> Note("这里的资料读不出来。")
                data == null -> Working("正在读取…")
                else -> Column {
                    Note("暂无${category}资料")
                    if (category == "播客" && connection.isLocal) PlainLink("收录单集") {
                        place.want = Place.Want.EPISODE
                        place.over = Place.Over.Add
                    }
                }
            } } }
        }
        return
    }
    if (Spark.colors.isCloudPalette && !directory && !featured) return BrainMedia(connection, place, category, data, open)
    BoxWithConstraints(Modifier.weight(1f).fillMaxWidth()) {
        val side = mediaSidebarWidth(maxWidth, LocalDensity.current.fontScale)
        val wide = side != null
        if (directory) {
            val query = place.picks["media.query"].orEmpty()
            val found = remember(data, query) { data.sources.filter { it.media.title.contains(query.trim(), true) || it.name.contains(query.trim(), true) } }
            val columns = ((maxWidth.value - 25) / 113).toInt().coerceIn(2, 8)
            Column {
                Box(Modifier.padding(horizontal = 20.dp, vertical = 8.dp)) {
                    val hint = if (meeting) "会议名称或年份" else "节目名称"
                    SearchCapsule(query, { place.picks["media.query"] = it }, hint)
                }
                MediaListing(connection, place, "$category 目录") {
                    if (found.isEmpty()) item { Inset { Meta("没有匹配的内容") } }
                    items(found.chunked(columns)) { row ->
                        Box(Modifier.padding(horizontal = 20.dp, vertical = 11.dp)) { Tiles(row, columns, meeting, true, open) }
                    }
                }
            }
        } else {
            val lead = remember(data, covered) { connection.mediaLead(data) }

            Row {
                Column(Modifier.weight(1f)) {
                    MediaListing(connection, place, category) {
                        if (lead != null) item("lead") { LeadCard(lead, meeting, wide) { openMedia(connection, place, lead.row.talk) } }
                        if (!wide) item("covers") { MediaSidebar(connection, place, category, data, lead = lead?.row?.talk?.key, compact = true) }
                        item("recent") {
                            Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp, vertical = 6.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                                Text("最近更新", style = Spark.strongRow)
                                PlainButton(if (meeting) "全部会议" else "全部单集") {
                                    place.picks["media.collection"] = category
                                    place.shown = PAGE
                                }
                            }
                        }
                        if (data.rows.isEmpty()) item { Inset { Meta(if (meeting) "暂无议题" else "暂无正片") } }
                        items(data.rows, key = { "media ${it.talk.key}" }) { row -> TalkRow(connection, place, row.talk, recentSource = row.group.media.title) }
                    }
                }
                if (side != null) Column(Modifier.width(side).padding(top = 8.dp).verticalScroll(rememberScrollState())) {
                    MediaSidebar(connection, place, category, data, lead = lead?.row?.talk?.key)
                }
            }
        }
    }
}

@Composable
internal fun MediaTitle(group: Gathering, meeting: Boolean, open: (Talk) -> Unit, action: @Composable () -> Unit) {
    BrainBlock {
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            Text(group.media.series.ifBlank { group.name }, Modifier.weight(1f).testTag("media-detail-title"),
                style = Spark.heading.copy(fontSize = 23.sp, lineHeight = 33.sp))
            action()
        }
        group.overview?.let { PlainLink(if (meeting) "阅读大会总结" else "阅读节目总结") { open(it) } }
    }
}
