package dev.sparkcloud.spark2

import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.LazyRow
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.FocusStatus
import dev.sparkcloud.spark2.core.FocusTopic
import dev.sparkcloud.spark2.core.Org
import dev.sparkcloud.spark2.core.OrgChange
import dev.sparkcloud.spark2.core.Research
import dev.sparkcloud.spark2.core.ResearchFile
import dev.sparkcloud.spark2.core.ResearchListed
import dev.sparkcloud.spark2.core.ResearchWaiting
import dev.sparkcloud.spark2.core.addOrg
import dev.sparkcloud.spark2.core.focusCanSearch
import dev.sparkcloud.spark2.core.focusStatus
import dev.sparkcloud.spark2.core.focusTopics
import dev.sparkcloud.spark2.core.followedOrgs
import dev.sparkcloud.spark2.core.openFocus
import dev.sparkcloud.spark2.core.researchListed
import dev.sparkcloud.spark2.core.researchWaiting
import dev.sparkcloud.spark2.core.retryFocus
import dev.sparkcloud.spark2.core.setFocus
import dev.sparkcloud.spark2.core.setSpending
import dev.sparkcloud.spark2.core.updateFocus
import dev.sparkcloud.spark2.core.updateOrgViews
import java.time.LocalDate
import kotlinx.coroutines.launch

/** Reads what was kept, and writes what is due when the page comes and when Spark does. */
@Composable
private fun KeepFocus() {
    val session = session
    fun update() { session.work { session.updateFocus(); session.updateOrgViews() } }
    LaunchedEffect(Unit) { session.openFocus(); update() }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { update() }
}

/** The model that writes the brief of the day writes this too. */
@Composable
private fun focusModel() = session.episodes?.assistant?.state?.collectAsStateWithLifecycle()?.value?.briefChoice

// The page of all projects

/**
 * 「研究项目」: 「最近关注」 and 「机构观点」 on top, then what is to be looked at again, then all projects.
 * `手机版新界面.md`, 「研究项目页」, and `ResearchPages.swift`.
 */
@Composable
internal fun ColumnScope.ProjectsPage(place: Place, back: () -> Unit) {
    val research = research
    val scope = rememberCoroutineScope()
    var isSearching by remember { mutableStateOf(false) }
    var typed by remember { mutableStateOf("") }
    var menu by remember { mutableStateOf(false) }
    var showsAll by remember { mutableStateOf(false) }
    SubTop("研究项目", back) {
        Row {
            if (research != null) PictureButton(R.drawable.search, "搜索研究项目") { isSearching = !isSearching; typed = "" }
            Box {
                PictureButton(R.drawable.add, "添加") { menu = true }
                DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                    if (research != null) DropdownMenuItem({ Text("新建研究项目") }, { menu = false; place.over = Place.Over.NewProject() })
                    // The only way there while no institution is followed.
                    DropdownMenuItem({ Text("跟踪的机构") }, { menu = false; place.over = Place.Over.Orgs })
                }
            }
        }
    }
    KeepFocus()
    val state = research?.state?.collectAsStateWithLifecycle()?.value
    LaunchedEffect(research) { research?.load() }
    val files = mutableMapOf<String, ResearchFile.State>()
    if (research != null) for (project in state?.projects.orEmpty()) key(project.id) {
        val file = remember(research, project.id) { research.file(project.id) }
        val read by file.state.collectAsStateWithLifecycle()
        LaunchedEffect(file, project.updated, LocalDate.now()) { file.load() }
        files[project.id] = read
    }
    val today = files.values.firstOrNull { it.today.isNotEmpty() }?.today ?: LocalDate.now().toString()
    val words = typed.trim()
    if (isSearching) Wide { Field(typed, { typed = it }, "搜索研究项目", hint = "搜索研究项目") }
    ResearchLines({ research?.load(); files.keys.forEach { research?.file(it)?.load() } }) {
        if (words.isEmpty()) item("focus") { RecentFocusRow(place) }
        if (research == null || state == null) {
            item("none") { Wide { Head("全部项目", null); Note("连接支持研究项目的服务后可以使用。") } }
            return@ResearchLines
        }
        (state.problem ?: files.values.firstNotNullOfOrNull { it.problem })?.let { problem ->
            item("problem") { Inset { Note(problem, "重试") { scope.launch { research.load(); files.keys.forEach { research.file(it).load() } } } } }
        }
        val projects = state.projects
        if (projects == null) { if (state.problem == null) item("loading") { Inset { Working("正在读取…") } }; return@ResearchLines }
        val waiting = researchWaiting(state, files, today, System.currentTimeMillis() / 1000)
        val listed = researchListed(state, files, today).filter { words.isEmpty() || it.project.name.contains(words, true) || it.project.topic.contains(words, true) }
        val isReading = projects.any { files[it.id]?.let { file -> !file.loaded && file.problem == null } != false }
        item("lists") {
            BoxWithConstraints(Modifier.widthIn(max = 942.dp).fillMaxWidth()) {
                // Two columns on a wide window. A search shows projects only, over the whole width.
                val isWide = maxWidth >= 880.dp && words.isEmpty()
                val first: @Composable ColumnScope.() -> Unit = {
                    Head("待复核", if (isReading) null else "${waiting.size}条") {
                        if (waiting.size > 3) PlainButton(if (showsAll) "收起" else "全部") { showsAll = !showsAll }
                    }
                    for (one in if (showsAll) waiting else waiting.take(3)) WaitingCard(one) { place.look(Side.Judgement(one.project.id, one.thesis)) }
                    if (waiting.isEmpty() && !isReading) Note("写下假设后，到期会列在这里")
                }
                val second: @Composable ColumnScope.() -> Unit = {
                    Head("全部项目", "${listed.size}个")
                    for (one in listed) ProjectCard(one, if (research.hasTwoPlaces && Research.isOnPhone(one.project.id)) "这部手机" else null) { place.look(Side.Project(one.project.id)) }
                    if (listed.isEmpty()) Note(if (words.isEmpty()) "暂无项目。" else "没找到「$words」")
                }
                val gap = Arrangement.spacedBy(10.dp)
                if (isWide) Row(Modifier.padding(horizontal = 21.dp), Arrangement.spacedBy(20.dp)) {
                    Column(Modifier.weight(1f), gap, content = first)
                    Column(Modifier.weight(1f), gap, content = second)
                } else Box(Modifier.fillMaxWidth(), Alignment.TopCenter) {
                    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp), gap) {
                        if (words.isEmpty()) first()
                        second()
                    }
                }
            }
        }
    }
}

@Composable
private fun Head(title: String, count: String?, trailing: @Composable () -> Unit = {}) =
    Row(Modifier.fillMaxWidth().heightIn(min = 44.dp).padding(top = 8.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Text(title, Modifier.semantics { heading() }, style = Spark.row, fontWeight = FontWeight.Bold)
        if (count != null) Meta(count)
        Box(Modifier.weight(1f), Alignment.CenterEnd) { trailing() }
    }

/** A judgement in 「待复核」: its words, how its evidence goes, where it belongs and its day. */
@Composable
private fun WaitingCard(one: ResearchWaiting, open: () -> Unit) =
    Column(Modifier.fillMaxWidth().noteBox().clickable(role = Role.Button, onClick = open).padding(14.dp)) {
        Text(one.statement, style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Row(Modifier.fillMaxWidth().padding(top = 9.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            one.trend?.let {
                Text(it.title, color = when (it) { ResearchWaiting.Trend.STRONGER -> Spark.colors.accent; ResearchWaiting.Trend.WEAKER -> Spark.colors.warm; else -> Spark.colors.muted },
                     style = Spark.meta, fontWeight = FontWeight.SemiBold, maxLines = 1)
            }
            Text(one.project.name, Modifier.weight(1f), Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
            DayMark(one.day, one.isDue, one.isToday)
        }
    }

/** A project in 「全部项目」: its name, what it asks and what it has. */
@Composable
private fun ProjectCard(listed: ResearchListed, place: String?, open: () -> Unit) =
    Column(Modifier.fillMaxWidth().noteBox().clickable(role = Role.Button, onClick = open).padding(14.dp)) {
        Text(listed.project.name, style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Text(listed.question.ifEmpty { "还没有判断" }, Modifier.padding(top = 6.dp), Spark.colors.muted, style = Spark.status, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Row(Modifier.fillMaxWidth().padding(top = 9.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
            if (listed.fresh > 0) Text("新增${listed.fresh}条证据", Modifier.clip(CircleShape).background(Spark.colors.side).padding(horizontal = 7.dp, vertical = 2.dp), Spark.colors.accent,
                                        style = Spark.meta, fontWeight = FontWeight.SemiBold, maxLines = 1)
            Text(listOfNotNull(if (listed.judgements != null) "${listed.judgements}个判断，${listed.evidence}条证据" else null, place).joinToString("，"), Modifier.weight(1f),
                 Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (listed.day.isNotEmpty()) DayMark(listed.day, listed.isDue, listed.isToday)
        }
    }

/** The day of the next review, with a red dot once it has come. */
@Composable
private fun DayMark(day: String, isDue: Boolean, isToday: Boolean) = Row(horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
    if (isDue) Box(Modifier.size(7.dp).background(Color(0xFFD64532), CircleShape).semantics { contentDescription = "到期" })
    Text(if (isToday) "今天" else dayText(day), color = if (isDue) Spark.colors.ink else Spark.colors.muted, style = Spark.meta, fontWeight = if (isDue) FontWeight.SemiBold else FontWeight.Normal, maxLines = 1)
}

// The blue cards

private class BlueCard(val name: String, val label: String, val aside: String, val lines: List<String>)

/** Up to three blue cards of 「最近关注」 and one of 「机构观点」, or why there are none. */
@Composable
private fun RecentFocusRow(place: Place) {
    val session = session
    val focus = session.recentFocus
    val saved by focus.state.collectAsStateWithLifecycle()
    val step by focus.step.collectAsStateWithLifecycle()
    val followed by session.orgViews.state.collectAsStateWithLifecycle()
    val looking by session.orgViews.step.collectAsStateWithLifecycle()
    val spending by session.spending.state.collectAsStateWithLifecycle()
    session.connection.collectAsStateWithLifecycle().value
    val model = focusModel()
    val cards = session.focusTopics(saved).map { BlueCard(it.name, "最近关注", "读过${it.read}篇", it.lines.map(FocusTopic.Line::text)) }.toMutableList()
    val orgs = session.followedOrgs(followed)
    if (orgs.isNotEmpty()) {
        // The institutions take turns.
        val lines = (0 until 3).flatMap { index -> orgs.mapNotNull { org -> org.changes.getOrNull(index)?.let { "${org.name}：${it.summary.trimEnd('。')}。" } } }.take(3)
        val count = orgs.sumOf { it.changes.size }
        // A check that did not work must not look like a quiet week.
        cards += BlueCard(Side.Focus.ORGS, "定期跟踪", if (count > 0) "${count}处变化" else "", lines.ifEmpty {
            listOf(orgs.firstNotNullOfOrNull { it.problem } ?: looking ?: if (orgs.any { it.checked != null }) "还没有发现说法变化，每周检查一次。" else "还没有检查，每周检查一次。")
        })
    }
    val open = { card: BlueCard -> place.look(Side.Focus(card.name)) }
    Column(Modifier.widthIn(max = 942.dp).fillMaxWidth().padding(vertical = 8.dp), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
        if (cards.isNotEmpty()) BoxWithConstraints(Modifier.fillMaxWidth()) {
            val width = maxWidth
            // Below the two columns of the page, the cards keep to its one column.
            val column = if (width >= 880.dp) Modifier else Modifier.align(Alignment.TopCenter).widthIn(max = 708.dp).fillMaxWidth()
            // Side by side on a wide window, and a row to push along where they are more than fit.
            if (width >= 880.dp && cards.size > 3) LazyRow(contentPadding = PaddingValues(horizontal = 21.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                items(cards) { card -> Blue(card, Modifier.width(maxOf(240.dp, (width - 57.dp) / 3.2f))) { open(card) } }
            } else if (width >= 880.dp) Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).padding(horizontal = 21.dp), Arrangement.spacedBy(12.dp)) {
                for (card in cards) Blue(card, Modifier.weight(1f).fillMaxHeight()) { open(card) }
            } else {
                val pages = rememberPagerState { cards.size }
                Column(column, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    HorizontalPager(pages, contentPadding = PaddingValues(horizontal = 21.dp), pageSpacing = 12.dp, verticalAlignment = Alignment.Top) { at ->
                        cards.getOrNull(at)?.let { Blue(it, Modifier.fillMaxWidth()) { open(it) } }
                    }
                    if (cards.size > 1) Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        repeat(cards.size) { Box(Modifier.size(6.dp).background(if (it == pages.currentPage) Spark.colors.accent else Spark.colors.muted.copy(alpha = 0.35f), CircleShape)) }
                    }
                }
            }
        }
        Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            val settings = @Composable { PlainButton("「最近关注」设置", Spark.colors.muted) { place.over = Place.Over.FocusSettings } }
            when (val status = focusStatus(saved, step, model, spending.isOn)) {
                FocusStatus.Off -> Note("打开「最近关注」后，从你近两周读过和剪藏的文章里认出最多三个主题。", "打开…") { place.over = Place.Over.FocusSettings }
                FocusStatus.NeedsModel -> Note("「最近关注」要用模型。请到「我的」里的「助手与模型」选好。", "「最近关注」设置") { place.over = Place.Over.FocusSettings }
                FocusStatus.NeedsSpending -> Note("要先打开「联网与花费」并确认每日上限。", "「联网与花费」") { place.over = Place.Over.Spending }
                is FocusStatus.Working -> Working(status.step)
                is FocusStatus.Failed -> { Note(status.problem, "重试") { session.retryFocus() }; settings() }
                FocusStatus.TooFew -> Note("近两周读过和剪藏的文章里，还认不出常看的主题。", "「最近关注」设置") { place.over = Place.Over.FocusSettings }
                FocusStatus.Ready -> settings()
            }
            // What today cost, where something may cost.
            if (spending.isOn && (saved.isOn || orgs.isNotEmpty())) Text(spending.words(System.currentTimeMillis() / 1000),
                Modifier.fillMaxWidth().heightIn(min = 44.dp).clickable(role = Role.Button) { place.over = Place.Over.Spending }.padding(vertical = 12.dp),
                Spark.colors.muted, style = Spark.meta, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Blue(card: BlueCard, modifier: Modifier, open: () -> Unit) {
    val dark = Spark.colors.isDark
    val faint = Color.White.copy(alpha = 0.74f)
    Column(modifier.clip(RoundedCornerShape(26.dp)).background(Spark.colors.accent)
               // The accent of the dark is light, so it is taken down towards the page.
               .drawBehind { if (dark) drawRect(Color(0xFF101216).copy(alpha = 0.45f)) else topLight() }
               .clickable(role = Role.Button, onClick = open).heightIn(min = 212.dp).padding(horizontal = 20.dp, vertical = 18.dp)) {
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            Text(card.label, color = faint, style = Spark.meta)
            Text(card.aside, color = faint, style = Spark.meta)
        }
        Text(card.name, Modifier.padding(top = 14.dp), Color.White, fontSize = 22.sp, lineHeight = 30.sp, fontWeight = FontWeight.Bold)
        for (line in card.lines) Text(line, Modifier.padding(top = 8.dp), Color.White, style = Spark.note)
    }
}

// The pages behind the cards

/** Opens an article of the person's own, where it is still there. */
@Composable
private fun follower(place: Place): (link: String?, article: FocusTopic.Article?) -> Unit {
    val session = session
    val scope = rememberCoroutineScope()
    val uri = LocalUriHandler.current
    val context = androidx.compose.ui.platform.LocalContext.current
    return { link, article ->
        if (link != null) runCatching { uri.openUri(link) }.onFailure { tell(context, "打不开这个网页。") }
        article?.key?.let { key ->
            scope.launch {
                val local = session.openLibrary() ?: return@launch
                if (local.row(key) == null) return@launch tell(context, "这篇文章已经不在了。")
                // It belongs to the lists of this phone, whatever is on the screen. Those lists have a place of their own.
                if (session.current.value !== local) {
                    session.wanted = key
                    session.showLibrary()
                } else place.open = key
            }
        }
    }
}

/** One part of a page on a card of its own. */
@Composable
private fun Part(title: String, aside: String, content: @Composable ColumnScope.() -> Unit) = Inset {
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp)).background(Spark.colors.soft).padding(horizontal = 16.dp, vertical = 4.dp)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 46.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f).semantics { heading() }, fontWeight = FontWeight.Bold, style = Spark.row)
            Meta(aside)
        }
        content()
    }
}

@Composable
private fun PartRow(title: String, about: String, open: () -> Unit) = Column(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = open).padding(vertical = 12.dp), Arrangement.spacedBy(4.dp)) {
    Text(title, style = Spark.body)
    if (about.isNotEmpty()) Meta(about)
}

/** One topic: the changes with their sources, a first judgement and new projects on GitHub. */
@Composable
internal fun ColumnScope.TopicPage(connection: dev.sparkcloud.spark2.core.Connection, place: Place, name: String, back: () -> Unit) {
    val session = session
    SubTop(name, back)
    KeepFocus()
    val saved by session.recentFocus.state.collectAsStateWithLifecycle()
    val follow = follower(place)
    ResearchLines({ session.updateFocus() }) {
        val topic = session.focusTopics(saved).firstOrNull { it.name == name } ?: return@ResearchLines run { item("gone") { Inset { Note("主题不可用。") } } }
        item("about") { Wide { Meta("近两周读过${topic.read}篇，剪藏${topic.clipped}篇" + if (topic.words.isEmpty()) "" else "，常出现：" + topic.words.joinToString("、"), Modifier.padding(vertical = 8.dp)) } }
        item("changes") {
            Part("近期变化", saved.made?.let { "${shortDay(it)}更新" }.orEmpty()) {
                topic.lines.forEachIndexed { at, line ->
                    if (at > 0) HorizontalDivider(color = Spark.colors.rule)
                    PartRow(line.text, if (line.date.isEmpty()) line.source else "${line.source}，${line.date}") { follow(line.link, line.article) }
                }
            }
        }
        if (topic.judgement.isNotEmpty()) item("judgement") { Part("初步判断", "由智能体写") { Text(topic.judgement, Modifier.padding(bottom = 12.dp), style = Spark.body) } }
        item("projects") {
            Part("GitHub上的新项目", "") {
                if (topic.projects.isEmpty()) Text(if (saved.fromWeb) "没有查到近期出圈的项目。" else "没有联网查。", Modifier.padding(bottom = 12.dp), Spark.colors.muted)
                topic.projects.forEachIndexed { at, project ->
                    if (at > 0) HorizontalDivider(color = Spark.colors.rule)
                    PartRow(project.name, project.about) { follow(project.link, null) }
                }
            }
        }
        item("drop") { Wide { PlainButton("不关注这个", Spark.colors.muted) { session.recentFocus.drop(name); back() } } }
    }
}

/** By institution, each change with what was said before above what is said now. */
@Composable
internal fun ColumnScope.OrgPage(connection: dev.sparkcloud.spark2.core.Connection, place: Place, back: () -> Unit) {
    val session = session
    SubTop(Side.Focus.ORGS, back) { PictureButton(R.drawable.add, "跟踪的机构") { place.over = Place.Over.Orgs } }
    KeepFocus()
    val followed by session.orgViews.state.collectAsStateWithLifecycle()
    val step by session.orgViews.step.collectAsStateWithLifecycle()
    session.connection.collectAsStateWithLifecycle().value
    val follow = follower(place)
    ResearchLines({ session.updateOrgViews() }) {
        val orgs = session.followedOrgs(followed)
        step?.let { item("step") { Inset { Working(it) } } }
        if (orgs.isEmpty()) item("none") { Inset { Note("还没有跟踪的机构", "添加机构") { place.over = Place.Over.Orgs } } }
        for (org in orgs) item("org ${org.id}") {
            Column(Modifier.widthIn(max = 942.dp).fillMaxWidth()) {
                // As wide as the changes below, so that the count ends where they do.
                Box(Modifier.padding(horizontal = 21.dp, vertical = 8.dp)) {
                    Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                        Text(org.name, Modifier.weight(1f).semantics { heading() }, style = Spark.row, fontWeight = FontWeight.Bold)
                        if (org.changes.isNotEmpty()) Meta("${org.changes.size}处变化")
                    }
                }
                val problem = org.problem
                if (problem != null) Inset { Note(problem, "重试") { session.orgViews.retry(org.id); session.work { session.updateOrgViews() } } }
                else if (org.changes.isEmpty()) Inset { Text(if (org.checked == null) "还没有检查" else "还没有发现说法变化", color = Spark.colors.muted) }
                BoxWithConstraints(Modifier.fillMaxWidth()) {
                    // Two columns on a wide window.
                    val columns = if (maxWidth >= 620.dp) 2 else 1
                    Column(Modifier.padding(horizontal = 21.dp), Arrangement.spacedBy(12.dp)) {
                        for (row in org.changes.chunked(columns)) Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                            for (change in row) Change(change, Modifier.weight(1f), follow)
                            if (row.size < columns) Box(Modifier.weight(1f))
                        }
                    }
                }
            }
        }
        item("how") { Wide { Meta("每周检查一次，只列前后说法不同的地方，并写明是谁说的。这些机构可能投资了相关公司，看法会偏向自己。", Modifier.padding(vertical = 14.dp)) } }
    }
}

@Composable
private fun Change(change: OrgChange, modifier: Modifier, follow: (String?, FocusTopic.Article?) -> Unit) =
    Column(modifier.clip(RoundedCornerShape(18.dp)).background(Spark.colors.soft).padding(16.dp), Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
            Text(change.who, Modifier.weight(1f), style = Spark.body, fontWeight = FontWeight.SemiBold)
            Meta(change.kind)
        }
        val isSplit = change.kind == OrgChange.SPLIT
        for ((label, one) in listOf((if (isSplit) "一说" else "以前") to change.before, (if (isSplit) "另说" else "现在") to change.after))
            Row(Modifier.fillMaxWidth().clickable(role = Role.Button) { follow(one.link, one.article) }.padding(vertical = 4.dp), Arrangement.spacedBy(8.dp)) {
                Meta(label)
                Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
                    Text(one.text, style = Spark.note)
                    Meta(if (one.date.isEmpty()) one.source else "${one.source}，${one.date}")
                }
            }
    }

// The sheets

/** 「联网与花费」: the one switch and the daily limit of what Spark asks without a tap. */
@Composable
internal fun SpendingScreen(close: () -> Unit) {
    val session = session
    val spending by session.spending.state.collectAsStateWithLifecycle()
    fun plain(amount: Double) = if (amount == Math.rint(amount)) amount.toLong().toString() else amount.toString()
    var typed by remember { mutableStateOf<String?>(null) }
    var isWrong by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { session.openFocus(); if (typed == null) typed = plain(session.spending.state.value.limit) }
    fun keep() {
        val words = typed.orEmpty()
        if (words.isEmpty()) { isWrong = false; return }
        isWrong = words.replace(',', '.').toDoubleOrNull()?.let(session.spending::set) != true
        if (isWrong) typed = plain(session.spending.state.value.limit)
    }
    DisposableEffect(Unit) { onDispose { keep() } }
    BackHandler(onBack = close)
    Sheet("联网与花费", "返回", close) {
        Toggle("允许联网和后台花费", "", spending.isOn) { on ->
            // A limit that is still being typed counts before anything is begun.
            if (on) keep()
            if (!on || !isWrong) session.setSpending(on)
        }
        Text("每日上限（美元）")
        // Kept at once, not only when the page is left: the old limit would hold for what runs meanwhile.
        val focus = LocalFocusManager.current
        var isTyping by remember { mutableStateOf(false) }
        Field(typed.orEmpty(), { typed = it; isWrong = false }, "每日上限（美元）",
              Modifier.onFocusChanged { if (isTyping && !it.isFocused) keep(); isTyping = it.isFocused },
              keyboard = KeyboardOptions(keyboardType = KeyboardType.Decimal, imeAction = ImeAction.Done),
              actions = KeyboardActions(onDone = { keep(); focus.clearFocus() }))
        // Spark may be put away, and ended, without the field being left.
        LifecycleEventEffect(Lifecycle.Event.ON_PAUSE) { keep() }
        Meta(if (isWrong) "上限填0.1到100之间的数。" else "「最近关注」和「机构观点」共用。它们会用你的模型密钥、联网搜索，到上限当天就停，第二天恢复。你点按钮让它做的事不算在里面。")
        if (spending.isOn) {
            Text(spending.words(System.currentTimeMillis() / 1000))
            Meta("标“估算”的是按模型标价和用量算的，以模型服务的账单为准。" +
                 if (spending.isAssumed && spending.isToday(System.currentTimeMillis() / 1000)) "有的模型查不到单价，按每百万token输入10美元、输出50美元算，多半高于实际。" else "查不到单价的模型按每百万token输入10美元、输出50美元算。")
        }
    }
}

@Composable
internal fun FocusSettingsScreen(spend: () -> Unit, close: () -> Unit) {
    val session = session
    val saved by session.recentFocus.state.collectAsStateWithLifecycle()
    val spending by session.spending.state.collectAsStateWithLifecycle()
    val model = focusModel()
    LaunchedEffect(Unit) { session.openFocus() }
    BackHandler(onBack = close)
    Sheet("最近关注", "返回", close) {
        Toggle("最近关注", "", saved.isOn) { session.setFocus(it) }
        Meta("每天最多认一次。近两周读过和剪藏的文章的标题、开头和你的划线，会发给你在「助手与模型」里为今日简报选的模型。联网搜索只给主题名和关键词。费用记在你的密钥上。关掉后，认出的主题会清除。")
        PlainButton("联网与花费", run = spend)
        Meta((if (spending.isOn) spending.words(System.currentTimeMillis() / 1000) else "打开后才会运行。") +
             if (model == null || focusCanSearch(model)) "" else "现在的模型服务没有联网搜索，换成Anthropic或OpenRouter后才能查网上的近况。")
        if (saved.isOn && saved.dropped.isNotEmpty()) {
            Meta("不关注的主题")
            for (name in saved.dropped) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Text(name, Modifier.weight(1f))
                PlainButton("恢复") { session.recentFocus.restore(name) }
            }
        }
    }
}

/** 「跟踪的机构」. None is there until the person adds it. */
@Composable
internal fun OrgsScreen(close: () -> Unit) {
    val session = session
    val followed by session.orgViews.state.collectAsStateWithLifecycle()
    session.connection.collectAsStateWithLifecycle().value
    var typed by remember { mutableStateOf("") }
    var problem by remember { mutableStateOf<String?>(null) }
    var removed by remember { mutableStateOf<Org?>(null) }
    LaunchedEffect(Unit) { session.openFocus() }
    BackHandler(onBack = close)
    Sheet("跟踪的机构", "返回", close) {
        for (org in session.followedOrgs(followed)) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Text(org.name, Modifier.weight(1f))
            PlainButton("移除") { removed = followed.orgs.firstOrNull { it.id == org.id }; session.orgViews.remove(org.id) }
        }
        removed?.let { PlainButton("撤销移除「${it.name}」") { session.orgViews.restore(it); removed = null } }
        Field(typed, { typed = it; problem = null }, "机构名称或网址", hint = "机构名称或网址")
        PrimaryButton("添加", typed.isNotBlank()) {
            problem = session.addOrg(typed)
            if (problem == null) typed = ""
        }
        Meta(problem ?: "每周检查一次。资料库里提到这家机构的文章会发给你为今日简报选的模型比较前后说法，费用记在你的密钥上。还会联网搜索它的名称。要先打开「联网与花费」，花费算在每日上限里。")
    }
}
