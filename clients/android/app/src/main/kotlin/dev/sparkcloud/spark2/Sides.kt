package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.ui.draw.rotate
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import kotlinx.coroutines.launch
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.gathered
import dev.sparkcloud.spark2.core.articleNotes
import dev.sparkcloud.spark2.core.Talk
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ArticleNotes
import androidx.compose.ui.res.painterResource
import androidx.compose.material3.Icon
import androidx.compose.ui.unit.DpOffset
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.border
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ArticleTags
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.LookBack
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.QuoteMarkup
import dev.sparkcloud.spark2.core.Research
import dev.sparkcloud.spark2.core.Review
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfHit
import dev.sparkcloud.spark2.core.Topics
import dev.sparkcloud.spark2.core.dismiss
import dev.sparkcloud.spark2.core.jottings
import dev.sparkcloud.spark2.core.lookBack
import dev.sparkcloud.spark2.core.mergeTopics
import dev.sparkcloud.spark2.core.noted
import dev.sparkcloud.spark2.core.restoreTags
import dev.sparkcloud.spark2.core.setApart
import dev.sparkcloud.spark2.core.setKind
import dev.sparkcloud.spark2.core.setTags
import dev.sparkcloud.spark2.core.tags
import dev.sparkcloud.spark2.core.topics
import dev.sparkcloud.spark2.core.usedTags

/** A page behind 「复盘」. */
sealed interface Side {
    data object Overview : Side
    data object Cloud : Side
    data class Findings(val id: String) : Side
    data object Notes : Side
    data object RecentReads : Side
    data object Reports : Side
    data object Topics : Side
    /** The topics of one kind, or only those with a single article. */
    data class Kind(val kind: dev.sparkcloud.spark2.core.Topics.Kind, val isSingle: Boolean = false) : Side
    data object Alike : Side
    data class Topic(val name: String) : Side
    /** The latest highlights about the topic of the week. */
    data object Marks : Side
    /** What was marked and written about one article. */
    data class Noted(val article: ShelfItem.Key) : Side
    /** What a Cloud offers to all its members, on the shelf. */
    enum class Public(val title: String) : Side { LATEST("最新"), SOURCES("来源"), POSTS("广场"), OWN("我发布的") }

    data object Projects : Side
    /** One page of a research project. */
    data class Project(val id: String, val part: Part = Part.OVERVIEW) : Side { enum class Part(val title: String) { OVERVIEW("概览"), JUDGEMENTS("判断"), FIGURES("指标"), CALENDAR("日历"), REPORTS("报告") } }
    data class Judgement(val project: String, val id: String) : Side {
        internal val rows = LazyListState()
        internal val selectedProof = mutableStateOf<String?>(null)
        internal val historyVisible = mutableStateOf(false)
        internal val expandedRevision = mutableStateOf<Int?>(null)
    }
    /** A topic of 「最近关注」, or what the followed institutions changed where [name] is [ORGS]. It needs no service. */
    data class Focus(val name: String) : Side { companion object { const val ORGS = "机构观点" } }
    /** It shows what only the connected service has. */
    val isRemote get() = this is Findings || this is Public || this is Project && !Research.isOnPhone(id) || this is Judgement && !Research.isOnPhone(project)

    val saved: String
        get() = when (this) {
            Overview -> "overview"
            Cloud -> "cloud"
            is Findings -> ""
            Notes -> "notes"
            RecentReads -> "recent reads"
            Reports -> "reports"
            Topics -> "topics"
            Alike -> "alike"
            Marks -> "marks"
            // What came from a service is not there after a new start.
            is Noted -> if (article.isAway) "" else "noted ${article.kind.name} ${article.id}"
            is Kind -> (if (isSingle) "single " else "kind ") + kind.name
            is Topic -> "topic $name"
            // It needs the connection, which is not there at once after a new start.
            is Public -> ""
            Projects -> "projects"
            is Project -> if (isRemote) "" else "project ${part.name} $id"
            is Judgement -> if (isRemote) "" else "judgement $project $id"
            is Focus -> "focus $name"
        }

    companion object {
        fun of(saved: String): Side? {
            val name = saved.substringAfter(' ', "")
            return when (saved.substringBefore(' ')) {
                "overview" -> Overview
                "cloud" -> Cloud
                "notes" -> Notes
                "recent" -> if (name == "reads") RecentReads else null
                "reports" -> Reports
                "topics" -> Topics
                "alike" -> Alike
                "marks" -> Marks
                "noted" -> name.split(' ', limit = 2).takeIf { it.size == 2 }?.let { (kind, id) -> ResourceKind.entries.firstOrNull { it.name == kind }?.let { Noted(ShelfItem.Key(it, id)) } }
                "topic" -> Topic(name)
                "projects" -> Projects
                "focus" -> Focus(name)
                "project" -> name.split(' ').takeIf { it.size == 2 }?.let { (part, id) -> Project.Part.entries.firstOrNull { it.name == part }?.let { Project(id, it) } }
                "judgement" -> name.split(' ').takeIf { it.size == 2 }?.let { (project, id) -> Judgement(project, id) }
                "kind", "single" -> dev.sparkcloud.spark2.core.Topics.Kind.entries.firstOrNull { it.name == name }?.let { Kind(it, saved.startsWith("single")) }
                else -> null
            }
        }
    }
}

/** Questions to the library or about a topic, over the list that they were opened from. */
@Composable
fun talk(place: Place, covered: Boolean): (@Composable () -> Unit)? {
    val episodes = session.episodes ?: return null
    val talk = place.talk ?: return null
    if (talk.tidies) return { OrganizerScreen(episodes.organizer, episodes, place, covered) { place.endTalk() } }
    return { key(talk) { DiscussionScreen(remember(episodes) { episodes.discussion(null, talk.tag) }, episodes, place, covered) { place.endTalk() } } }
}

/** What the person read and marked lately, an earlier highlight, and the ways to everything else. */
@Composable
fun ReviewScreen(connection: Connection, place: Place, covered: Boolean) = Listing(connection, place, covered, talk(place, covered)) {
    val look = place.look
    val tracker = place.tracker
    if (look != null) SidePage(connection, place, look, covered)
    else if (tracker != null) TrackScreen(session, place, tracker, connection, covered)
    else ReviewOverview(connection, place, covered)
}

/** Read again whenever something was marked, read or tagged. */
@Composable
internal fun rememberLookBack(connection: Connection, tried: () -> Unit = {}): LookBack? {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var back by remember(connection) { mutableStateOf(connection.looked) }
    LaunchedEffect(connection, stamp, changes) { connection.lookBack()?.let { back = it }; tried() }
    return back
}

@Composable
internal fun Wide(content: @Composable ColumnScope.() -> Unit) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = Blue.margin), content = content)

/** Opens the article at these words. */
private fun MobileSession.show(connection: Connection, quote: LookBack.Quote, place: Place) {
    work { connection.page(quote.article)?.seek("", ShelfHit(quote.article.id, ShelfHit.Place.QUOTE, quote.words, quote.id)) }
    place.open = quote.article
}

/** One of the pages behind 「复盘」. */
@Composable
fun SidePage(connection: Connection, place: Place, look: Side, covered: Boolean) = key(look) {
    val back = { place.endLook() }
    BackHandler(!covered) { back() }
    val beside = listOf("读书笔记" to Side.Notes, "复盘报告" to Side.Reports).map { (title, one) -> Sibling(title, one == look) { if (one != look) place.turn(one) } }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        when (look) {
            Side.Overview -> {
                val counts = rememberLookBack(connection)
                val research = research
                RefreshResearch(research)
                val projects = research?.state?.collectAsStateWithLifecycle()?.value?.projects
                val reports = connection.list(ShelfFilter(category = "报告"))
                val written by reports.state.collectAsStateWithLifecycle()
                LaunchedEffect(reports) { if (!written.loaded || reports.isStale) reports.reload() }
                SubTop("阅读回顾与批注", back) { PictureButton(R.drawable.search, "搜索") { place.search() } }
                Lines {
                    item { Entry("读书笔记", detail = counts?.noted?.let { "${it}篇" }.orEmpty()) { place.look(Side.Notes) } }
                    item { Entry("复盘报告", detail = counts?.reports?.let { "${it}篇" }.orEmpty()) { place.look(Side.Reports) } }
                    item { Entry("最近阅读") { place.look(Side.RecentReads) } }
                    item { SectionTitle("最近的研究") }
                    if (projects?.isEmpty() == true) item { Wide { Meta("还没有研究项目") } }
                    if (research != null) items(projects.orEmpty().take(2)) { project ->
                        Wide { ProjectRow(research, project, null) { place.look(Side.Project(project.id)) } }
                    }
                    item { Entry("全部研究项目", detail = projects?.size?.toString().orEmpty()) { place.look(Side.Projects) } }
                    if (research != null) item { Wide { PlainLink("新建研究项目") { place.over = Place.Over.NewProject() } } }
                    item { SectionTitle("最近的报告") }
                    if (written.loaded && written.items.isEmpty()) item { Wide { Meta("还没有报告") } }
                    items(written.items.take(2)) { report ->
                        Entry(report.title, detail = shortDay(report.updated), about = report.summary.orEmpty()) { place.open = report.key }
                    }
                    item { Wide { PlainLink(if (written.items.isEmpty()) "生成报告" else "全部复盘报告") { place.look(Side.Reports) } } }
                }
            }
            Side.RecentReads -> RecentReads(connection, place) { SubTop("最近阅读", back) }
            Side.Cloud, is Side.Findings -> CloudResearchPage(connection, place, look, covered, back)
            Side.Notes -> Noted(connection, place) { SubTop("读书笔记", back, beside) { PictureButton(R.drawable.search, "搜索") { place.search(ShelfFilter(list = ShelfFilter.Collected.NOTES)) } } }
            Side.Reports -> Reports(connection, place, covered) { SubTop("复盘报告", back, beside) { PictureButton(R.drawable.search, "搜索") { place.search(ShelfFilter(category = "报告")) } } }
            Side.Topics -> AllTopics(connection, place) { SubTop("主题", back) { PictureButton(R.drawable.search, "搜索") { place.searchTopics() } } }
            is Side.Kind -> OneKind(connection, place, look) { SubTop(look.kind.title + if (look.isSingle) "，仅1篇" else "", back) }
            Side.Alike -> Alike(connection, place) { SubTop("相近主题", back) }
            is Side.Topic -> OneTopic(connection, place, look.name, covered, back)
            Side.Marks -> Marks(connection, place) { SubTop(it, back) }
            is Side.Noted -> ArticleNotesPage(connection, place, look.article, back)
            is Side.Public -> PublicPage(connection, place, look, back)
            Side.Projects -> ProjectsPage(place, back)
            is Side.Project -> ProjectPage(place, look, back)
            is Side.Judgement -> JudgementPage(place, look, back)
            is Side.Focus -> if (look.name == Side.Focus.ORGS) OrgPage(connection, place, back) else TopicPage(connection, place, look.name, back)
        }
    }
}

@Composable
private fun ColumnScope.RecentReads(connection: Connection, place: Place, top: @Composable () -> Unit) {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var items by remember(connection) { mutableStateOf<List<ShelfItem>?>(null) }
    LaunchedEffect(connection, stamp, changes) { items = connection.opened(most = 40) }
    top()
    val opened = items
    Lines {
        if (opened == null) item { Inset { Working("正在读取…") } }
        else if (opened.isEmpty()) item { Inset { Note("暂无最近阅读。") } }
        else items(opened, { it.key }) { item -> Entry(item.title) { place.open = item.key } }
    }
}

/** The articles with highlights, notes or thoughts, under a sentence that was written about. */
@Composable
private fun ColumnScope.Noted(connection: Connection, place: Place, top: @Composable () -> Unit) {
    // Only the phone knows which articles have words of the person; a service has all that are marked.
    val isRemarked = !place.showsAllNotes && connection.isLocal
    var menu by remember { mutableStateOf(false) }
    val filter = ShelfFilter(list = if (isRemarked) ShelfFilter.Collected.REMARKED else ShelfFilter.Collected.NOTES)
    val list = connection.list(filter)
    val state by list.state.collectAsStateWithLifecycle()
    val back = rememberLookBack(connection)
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var notes by remember(connection) { mutableStateOf<Map<ShelfItem.Key, ArticleNotes>>(emptyMap()) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(list) { if (!list.state.value.loaded || list.isStale) list.reload() }
    LaunchedEffect(connection, stamp, changes) {
        connection.articleNotes()?.let { notes = it }
        if (list.state.value.loaded && list.isStale) list.reload()
    }
    top()
    val said = back?.quotes.orEmpty().filter { it.note.isNotBlank() }
    val count = back?.let { if (isRemarked) it.remarked else it.noted }
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), place.rows(filter), PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
        if (said.isNotEmpty()) item("card") { AnnotatedCard(connection, place, said) }
        item("head") {
            Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 10.dp).heightIn(min = 48.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                Text(if (isRemarked) "有批注的文章" else "有划线的文章", Modifier.semantics { heading() }, fontSize = 19.sp, lineHeight = 26.sp, fontWeight = FontWeight.Medium)
                Text(count?.let { "${it}篇" }.orEmpty(), Modifier.weight(1f), Spark.colors.muted, style = Spark.meta)
                if (connection.isLocal) Box {
                    Row(Modifier.heightIn(min = 48.dp).clickable(onClickLabel = "换一种显示", role = Role.DropdownList) { menu = true }, Arrangement.spacedBy(4.dp), Alignment.CenterVertically) {
                        Text(if (isRemarked) "有批注" else "全部", color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium)
                        Icon(painterResource(R.drawable.chevron), null, Modifier.size(12.dp).rotate(90f), Spark.colors.accent)
                    }
                    DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                        for ((name, value) in listOf("全部" to false, "有批注" to true)) DropdownMenuItem({ Text(name, fontWeight = if (value == isRemarked) FontWeight.Medium else FontWeight.Normal) }, { menu = false; place.showsAllNotes = !value })
                    }
                }
            }
        }
        state.problem?.let { problem -> item("problem") { Inset { Note(problem, "重试") { scope.launch { list.reload() } } } } }
        items(state.items, { "noted ${it.key}" }) { item -> NoteCard(connection, place, item, notes[item.key]) }
        if (state.hasMore && state.problem == null) item("more ${state.items.size}") { LaunchedEffect(state.loading) { if (!state.loading) scope.launch { list.loadMore() } } }
        if (state.loaded && state.items.isEmpty() && !state.hasMore) item("empty") { Inset { Meta(if (isRemarked) "暂无批注。" else "暂无笔记。阅读时选中文字，可以划线和写批注。") } }
        if (back != null) lately(connection, place, back)
    }
}

/** What was read and marked lately, and the topic of these days. */
private fun LazyListScope.lately(connection: Connection, place: Place, back: LookBack) {
    item("days") { Wide { Text("近7天，阅读${back.read}篇，划线${back.marked}处", Modifier.padding(top = 18.dp), Spark.colors.muted, style = Spark.status) } }
    back.top?.let { top ->
        item("top topic") {
            SectionTitle(top.name)
            Wide {
                Text("划线最多的主题，共${top.quotes.size}处", color = Spark.colors.muted, style = Spark.note)
                val session = session
                Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                    PlainLink("查看划线") { place.look(Side.Marks) }
                    PlainLink("不准确") { session.work { connection.dismiss(top) } }
                }
            }
        }
    }
}

/** One of the sentences something was written about, to come across again. */
@Composable
private fun AnnotatedCard(connection: Connection, place: Place, all: List<LookBack.Quote>) {
    val at = all.indexOfFirst { it.article.id to it.id == place.quote }.coerceAtLeast(0)
    val quote = all[at]
    val session = session
    val words = Spark.colors.ink
    val faint = Spark.colors.muted
    Wide {
        Column(Modifier.fillMaxWidth().padding(vertical = 12.dp)) {
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text("我批注过的一句", color = faint, style = Spark.meta)
                if (all.size > 1) Text("换一条", Modifier.clickable(role = Role.Button) { place.quote = all[(at + 1) % all.size].let { it.article.id to it.id } }.padding(vertical = 6.dp), Spark.colors.accent, style = Spark.meta, fontWeight = FontWeight.Medium)
            }
            Column(Modifier.fillMaxWidth().padding(top = 8.dp).clickable(onClickLabel = "打开这一处", role = Role.Button) { session.show(connection, quote, place) }) {
                Text(QuoteMarkup.plain(quote.words), color = words, fontSize = 18.sp, lineHeight = 28.sp, fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal, maxLines = 3, overflow = TextOverflow.Ellipsis)
                Text(quote.note.replace('\n', ' '), Modifier.padding(top = 6.dp), faint, style = Spark.note, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(quote.title + " · " + shortDay(quote.created), Modifier.padding(top = 12.dp), faint, style = Spark.meta, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        HorizontalDivider(color = Spark.colors.rule)
    }
}

/** A card with a thin edge, for an article in the list and for what was written after it. */
@Composable
internal fun Modifier.noteBox(): Modifier {
    val shape = RoundedCornerShape(16.dp)
    return clip(shape).background(Color.White.copy(alpha = if (Spark.colors.isDark) 0.05f else 0.62f)).border(1.dp, Spark.colors.rule, shape)
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun NoteCard(connection: Connection, place: Place, item: ShelfItem, known: ArticleNotes?) {
    var menu by remember { mutableStateOf(false) }
    var finger by remember { mutableStateOf(DpOffset.Zero) }
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = Blue.margin).finger { finger = it }) {
        Column(Modifier.fillMaxWidth().combinedClickable(role = Role.Button, onLongClickLabel = "更多操作", onLongClick = { menu = true }) {
            // Without what the person wrote, only a service has it, and the article itself shows it.
            if (known == null) { connection.page(item); place.open = item.key } else place.look(Side.Noted(item.key))
        }.padding(vertical = 14.dp)) {
            Text(item.title, fontSize = 16.sp, lineHeight = 23.sp, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
            val line = known?.line.orEmpty()
            if (line.isNotEmpty()) Text(line.replace('\n', ' '), Modifier.padding(top = 6.dp), color = Spark.colors.muted, style = Spark.note, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Row(Modifier.fillMaxWidth().padding(top = 9.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                if (known?.reflection?.isNotEmpty() == true) Text("读后感", color = Spark.colors.muted, fontSize = 11.sp, fontWeight = FontWeight.Medium)
                val counts = if (known == null) connection.jottings(item).toString() else listOfNotNull("${known.quotes.size}处划线", "${known.remarks}条批注".takeIf { known.remarks > 0 }).joinToString("，")
                Text(counts, Modifier.weight(1f), Spark.colors.muted, fontSize = 12.sp)
                known?.latest?.let { Text(if (isToday(it)) "今天" else shortDay(it), color = Spark.colors.muted, fontSize = 12.sp) }
            }
        }
        HorizontalDivider(color = Spark.colors.rule)
        FingerMenu(menu, finger, { menu = false }) { ItemActions(connection, item, place, isRow = true) { menu = false } }
    }
}

/** What was marked and written about one article. */
@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun ColumnScope.ArticleNotesPage(connection: Connection, place: Place, article: ShelfItem.Key, back: () -> Unit) {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var notes by remember(connection, article) { mutableStateOf<ArticleNotes?>(null) }
    var item by remember(connection, article) { mutableStateOf<ShelfItem?>(null) }
    var isRead by remember(connection, article) { mutableStateOf(false) }
    // Kept in the place, so that the page is as it was after a look at the article.
    val page = "notes ${article.kind} ${article.id}"
    val onlyRemarked = place.picks[page] != null
    val session = session
    val context = LocalContext.current
    LaunchedEffect(connection, article, stamp, changes) {
        item = connection.row(article)?.let(connection::merged)
        notes = connection.articleNotes()?.get(article)
        isRead = true
    }
    val now = notes
    val row = item
    val all = now?.quotes.orEmpty()
    val quotes = all.filter { !onlyRemarked || it.note.isNotBlank() }
    val reflection = now?.reflection.orEmpty()
    val title = row?.title ?: now?.title.orEmpty()
    fun noted() = connection.noted(article)
    SubTop("读书笔记", back)
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), place.gatheredRows(page), PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
        if (isRead && row == null && now == null) item("gone") { Inset { Note("这一篇已经不在资料库里。") } }
        else item("head") {
            Wide {
                Text(title, Modifier.padding(top = 6.dp).semantics { heading() }, fontSize = 22.sp, lineHeight = 30.sp, fontWeight = FontWeight.Medium)
                val from = listOfNotNull(row?.source, row?.category).firstOrNull { it.isNotEmpty() }
                Meta(listOfNotNull(from, row?.updated?.let { if (isToday(it)) "今天" else shortDay(it) }, "${all.size}处划线".takeIf { now != null }, now?.remarks?.takeIf { it > 0 }?.let { "${it}条批注" }).joinToString("，"),
                     Modifier.padding(top = 6.dp))
                Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(24.dp)) {
                    // As 「导出笔记」 writes them.
                    PlainLink("复制或分享") {
                        val parts = listOf("# $title", reflection) + all.flatMap { listOf(if (it.words.isEmpty()) "" else "> " + it.words.replace("\n", "\n> "), it.note) }
                        context.share(title, parts.filter { it.isNotEmpty() }.joinToString("\n\n") + "\n")
                    }
                    PlainLink("打开原文") { row?.let { connection.page(it); place.open = article } }
                }
                if (reflection.isEmpty()) Row(Modifier.fillMaxWidth().padding(top = 8.dp).clip(RoundedCornerShape(16.dp)).dashed(Spark.colors.accent)
                                                  .clickable(role = Role.Button) { noted()?.let { place.over = Place.Over.Notes(it) } }.padding(horizontal = 15.dp, vertical = 14.dp)) {
                    Column {
                        Text("写读后感", style = Spark.body, fontWeight = FontWeight.Medium)
                        Meta("这篇读完，最想记住的是什么")
                    }
                } else Column(Modifier.fillMaxWidth().padding(top = 8.dp).noteBox().padding(horizontal = 15.dp, vertical = 8.dp)) {
                    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                        Meta("读后感")
                        PlainLink("改") { noted()?.let { place.over = Place.Over.Notes(it) } }
                    }
                    Text(reflection, Modifier.padding(bottom = 8.dp), fontSize = 16.sp, lineHeight = 26.sp)
                }
                if (all.isNotEmpty()) Row(Modifier.fillMaxWidth().padding(top = 16.dp).heightIn(min = 48.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                    Text("划线和批注", Modifier.weight(1f).semantics { heading() }, Spark.colors.muted, style = Spark.meta)
                    if (all.any { it.note.isNotBlank() }) {
                        Choice("全部", !onlyRemarked) { place.picks.remove(page) }
                        Choice("有批注", onlyRemarked) { place.picks[page] = "" }
                    }
                }
            }
        }
        items(quotes, { "quote ${it.id}" }) { quote ->
            val write = { noted()?.let { place.over = Place.Over.Mark(it, quote.id) }; Unit }
            Wide {
                QuoteRecord(quote.words, quote.note, Modifier.padding(vertical = 10.dp), open = { session.show(connection, quote, place) }, edit = write)
                HorizontalDivider(color = Spark.colors.rule)
            }
        }
    }
}

/** An edge of short lines, round a box that waits to be written in. */
private fun Modifier.dashed(color: Color) = drawBehind {
    drawRoundRect(color, style = Stroke(1.dp.toPx(), pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 3.dp.toPx()))), cornerRadius = CornerRadius(16.dp.toPx()))
}

private val WAYS = listOf(
    Review.Kind.READING to "一段时间的阅读与收获",
    Review.Kind.CLIPS to "剪藏文章的内容归纳",
    Review.Kind.TOPIC to "主题的演变过程",
    Review.Kind.CLAIMS to "对过往判断的检验"
)

/** The ways to a report, the reports that are being written, and those that are there. */
@Composable
private fun ColumnScope.Reports(connection: Connection, place: Place, covered: Boolean, top: @Composable () -> Unit) {
    val episodes = session.episodes
    val filter = ShelfFilter(category = "报告")
    val list = connection.list(filter)
    val state = episodes?.state?.collectAsStateWithLifecycle()?.value
    val facets by connection.facets.state.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val writing = state?.jobs.orEmpty().filter { it.review != null && it.step != Episodes.Job.Step.DONE }
    val work = remember(connection) { RowWork() }
    val changes by connection.changes.collectAsStateWithLifecycle()
    // What Spark 1.0 wrote about one theme of several episodes. It stays with its programme, and is listed here as well.
    val roundups = place.roundups
    val allRoundups = place.allRoundups
    LaunchedEffect(connection, changes) {
        connection.gathered("播客")?.let { groups -> place.roundups = groups.flatMap { group -> group.roundups.map { it to group.title } }.sortedByDescending { it.first.moment } }
    }
    LaunchedEffect(list) { if (!list.state.value.loaded || list.isStale) list.reload() }
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    // What was interrupted goes on, as on the page of all tasks.
    LaunchedEffect(episodes) { episodes?.resume() }
    top()
    Rows(connection, list, place, remember(connection) { place.rows(list.base) }, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(); connection.refreshGuests() },
         empty = { Meta("写好的复盘会列在这里。") }, show = { place.open = it.key }) {
        if (episodes != null) {
            items(WAYS) { (kind, about) ->
                Entry(kind.title, about = about) { place.over = Place.Over.Write(ReviewWish(kind)) }
            }
            val halt = state?.halt
            if (halt != null && writing.isNotEmpty()) item("halt") { Inset { Note(halt, "继续", episodes::goOn) } }
            if (writing.isNotEmpty()) item("writing") { SectionTitle(if (writing.any { it.isOpen }) "正在写" else "没有写成") }
            items(writing, { "job ${it.id}" }) { JobRow(it, episodes, place, state?.running == null) }
        }
        if (roundups.isNotEmpty()) {
            item("roundups") { SectionTitle("主题综述") { Meta("${roundups.size}篇") } }
            items(if (allRoundups) roundups else roundups.take(3), { "roundup ${it.first.key}" }) { (talk, show) ->
                Entry(talk.title, about = show + "，" + shortDay(talk.moment)) { connection.page(connection.merged(talk.item)); place.open = talk.key }
            }
            if (!allRoundups && roundups.size > 3) item("all roundups") { Wide { PlainLink("显示全部${roundups.size}篇") { place.allRoundups = true } } }
        }
        item("history") { SectionTitle("历史报告") { facets.value?.categories?.firstOrNull { it.name == "报告" }?.let { Meta("${it.count}篇") } } }
    }
}

/** Null until the topics were counted for the first time. */
@Composable
private fun rememberTopics(connection: Connection): Topics? {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var topics by remember(connection) { mutableStateOf<Topics?>(null) }
    LaunchedEffect(connection, stamp, changes) { connection.topics()?.let { topics = it } }
    return topics
}

@Composable
private fun Count(text: String) = Text(text, Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp, vertical = 10.dp), color = Spark.colors.muted, style = Spark.status)

@Composable
private fun ColumnScope.Lines(state: LazyListState = rememberLazyListState(), content: LazyListScope.() -> Unit) =
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), state, contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally, content = content)

@Composable
private fun TopicRow(topic: Topics.Topic, place: Place, detail: String = "${topic.count}篇") = Entry(topic.name, detail = detail) { place.look(Side.Topic(topic.name)) }

internal enum class TopicOrder(val title: String) {
    OVERVIEW("概览"), COUNT("篇数"), FRESH("近期新增"),
}

@Composable
private fun ColumnScope.AllTopics(connection: Connection, place: Place, top: @Composable () -> Unit) {
    val topics = rememberTopics(connection)
    val order = place.topicOrder
    val most = place.topicLimit
    top()
    if (topics == null) return
    Count("${topics.all.size}个")
    val sorted = remember(topics, order) {
        when (order) {
            TopicOrder.OVERVIEW, TopicOrder.COUNT -> topics.all
            TopicOrder.FRESH -> topics.all.sortedByDescending { it.fresh }
        }
    }
    Lines(place.topicRows) {
        if (topics.all.isEmpty()) item { Inset { Note("暂无主题。整理文章时会写入标签，也可以在文章的「更多操作」里自己加。") } }
        else item("topic order") {
            Inset {
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    TopicOrder.entries.forEach { choice -> Choice(choice.title, order == choice) { place.topicOrder = choice } }
                }
            }
        }
        if (order != TopicOrder.OVERVIEW || topics.isSmall) {
            items(sorted.take(most), { "topic ${it.name}" }) {
                TopicRow(it, place, if (order == TopicOrder.FRESH) "新增${it.fresh}篇，共${it.count}篇" else "${it.count}篇")
            }
            if (sorted.size > most) item("more topics") { Wide { PlainLink("继续显示，还有${sorted.size - most}个") { place.topicLimit += STEP } } }
        } else {
            if (topics.latest.isNotEmpty()) item("latest") { SectionTitle("近30天") }
            items(topics.latest, { "topic ${it.name}" }) { TopicRow(it, place, "新增${it.fresh}篇") }
            item("kinds") { SectionTitle("分类") }
            items(Topics.Kind.entries, { "kind ${it.name}" }) { kind -> Entry(kind.title, detail = "${topics.of(kind).size}个") { place.look(Side.Kind(kind)) } }
        }
        if (topics.alike.isNotEmpty()) {
            item("tidy") { SectionTitle("整理") }
            item("alike") { Entry("相近主题", detail = "${topics.alike.size}组") { place.look(Side.Alike) } }
        }
    }
}

@Composable
private fun ColumnScope.OneKind(connection: Connection, place: Place, look: Side.Kind, top: @Composable () -> Unit) {
    val topics = rememberTopics(connection)
    var most by rememberSaveable { mutableIntStateOf(STEP) }
    top()
    if (topics == null) return
    val all = remember(topics) { topics.of(look.kind) }
    val shown = remember(topics) { all.filter { (it.count == 1) == look.isSingle } }
    Count("${if (look.isSingle) shown.size else all.size}个")
    Lines {
        if (all.isEmpty()) item { Inset { Note("暂无主题。打开一个主题，可以在「更多操作」里改分类。") } }
        items(shown.take(most), { it.name }) { TopicRow(it, place) }
        if (shown.size > most) item("more") { Wide { PlainLink("继续显示，还有${shown.size - most}个") { most += STEP } } }
        val single = all.size - shown.size
        if (!look.isSingle && single > 0) item("single") { Entry("仅1篇的主题", detail = "${single}个") { place.look(look.copy(isSingle = true)) } }
    }
}

private const val STEP = 40

@Composable
private fun ColumnScope.Alike(connection: Connection, place: Place, top: @Composable () -> Unit) {
    val topics = rememberTopics(connection)
    val session = session
    top()
    if (topics == null) return
    Count("${topics.alike.size}组")
    Lines {
        if (topics.alike.isEmpty()) item { Inset { Note("暂无相近主题。") } }
        items(topics.alike, { it.one.name + "\n" + it.other.name }) { pair ->
            val (one, other) = pair
            Wide {
                Text(one.name, Modifier.padding(top = 13.dp), style = Spark.strongRow)
                Meta("${one.count}篇，另有「${other.name}」${other.count}篇", Modifier.padding(top = 3.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                    PlainLink("合并") {
                        val earlier = connection.mergeTopics(other.name, one.name)
                        place.undo = Undo("已把「${other.name}」合并到「${one.name}」") { connection.restoreTags(earlier) }
                    }
                    PlainLink("不是同一个") {
                        session.work { connection.setApart(pair) }
                        place.undo = Undo("以后不再列出这一组") { session.work { connection.setApart(pair, false) } }
                    }
                }
                HorizontalDivider(color = Spark.colors.rule)
            }
        }
    }
}

@Composable
private fun ColumnScope.OneTopic(connection: Connection, place: Place, name: String, covered: Boolean, back: () -> Unit) {
    val filter = ShelfFilter(tag = name)
    val list = connection.list(filter)
    val topics = rememberTopics(connection)
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val session = session
    val work = remember(list) { RowWork() }
    var menu by remember { mutableStateOf(false) }
    val topic = topics?.named(name)
    LaunchedEffect(list, stamp) { if (!list.state.value.loaded || list.isStale) list.reload() }
    SubTop(name, back) {
        PictureButton(R.drawable.more, "更多操作") { menu = true }
        DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
            if (session.episodes != null) {
                if ((topic?.count ?: 0) >= ArticleTags.LEAST) DropdownMenuItem({ Text("写主题综述…") }, { menu = false; place.over = Place.Over.Write(ReviewWish(Review.Kind.TAG, topic = name) { place.look(Side.Reports) }) })
                DropdownMenuItem({ Text("就这个主题提问") }, { menu = false; place.talk(name) })
                HorizontalDivider(color = Spark.colors.rule)
            }
            OrderItems(Topics.Kind.entries, topics?.kind(name) ?: Topics.Kind.TECHNOLOGY, { "分类：${it.title}" }) { menu = false; session.work { connection.setKind(name, it) } }
        }
    }
    Count(topics?.let { "${topic?.count ?: 0}篇" }.orEmpty())
    Rows(connection, list, place, place.rows(filter), Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload() }, empty = { Note("这个主题下暂无文章。") }, show = { place.open = it.key })
}

@Composable
private fun ColumnScope.Marks(connection: Connection, place: Place, top: @Composable (String) -> Unit) {
    val found = rememberLookBack(connection)
    val session = session
    top(found?.top?.name.orEmpty())
    val quotes = found?.top?.quotes ?: return
    Count("近7天，${quotes.size}处划线")
    Lines {
        // By article: its name, one line about it, and what was marked in it.
        val articles = quotes.groupBy { it.article }.values.toList()
        itemsIndexed(articles, { _, all -> all.first().article.toString() }) { index, all ->
            Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp)) {
                if (index > 0) HorizontalDivider(color = Spark.colors.rule)
                Text(all.first().title, Modifier.padding(top = 20.dp).semantics { heading() }, style = Spark.body, fontWeight = FontWeight.Medium)
                val remarks = all.count { it.note.isNotBlank() }
                Meta("${all.size}处划线" + if (remarks > 0) "，${remarks}条批注" else "", Modifier.padding(top = 4.dp, bottom = 8.dp))
                Column(Modifier.padding(bottom = 20.dp), Arrangement.spacedBy(12.dp)) {
                    all.forEach { quote -> QuoteRecord(quote.words, quote.note, open = { session.show(connection, quote, place) }) }
                }
            }
        }
    }
}

/** Looks for topics by their names. */
@Composable
fun TopicSearch(connection: Connection, place: Place, find: Place.Find, covered: Boolean) {
    val topics = rememberTopics(connection)
    BackHandler(!covered) { place.endSearch() }
    val words = find.words.trim()
    val found = remember(topics, words) { if (words.isEmpty()) topics?.latest else topics?.search(words) }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        SearchField(find) { place.endSearch() }
        Lines {
            if (words.isEmpty()) item("head") { if (!found.isNullOrEmpty()) SectionTitle("近30天") }
            else if (found?.isEmpty() == true) item("head") { Inset { Note("没有找到主题。") } }
            items(found.orEmpty().take(200), { it.name }) { topic -> Entry(topic.name, detail = if (words.isEmpty()) "新增${topic.fresh}篇" else "${topic.count}篇") { place.endSearch(); place.look(Side.Topic(topic.name)) } }
        }
    }
}

/** The tags of one article. Each change counts at once. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
fun TagsScreen(connection: Connection, page: ReaderPage, place: Place, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val tags = state.record.tags
    var words by rememberSaveable { mutableStateOf("") }
    val used = remember(connection) { connection.usedTags }
    val name = ArticleTags.cleaned(words)
    val isFull = tags.size >= ArticleTags.MOST
    fun add(tag: String) { if (tag !in tags && !isFull) page.setTags(tags + tag) }
    BackHandler(onBack = close)
    Sheet("标签", "完成", { if (name != null) add(name); close() }) {
        if (tags.isEmpty()) Text("还没有标签。", color = Spark.colors.muted)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { tags.forEach { tag -> Pill("$tag ×", SparkText.spaced("去掉标签", tag)) { page.setTags(tags - tag) } } }
        if (isFull) Meta("一篇最多${ArticleTags.MOST}个标签。")
        else {
            Field(words, { words = it }, "新标签", hint = "输入标签")
            if (name != null && name !in tags) PlainButton("加上「$name」") { add(name); words = "" }
            val others = used.filter { it !in tags && (name == null || it.contains(name, ignoreCase = true)) }.take(30)
            if (others.isNotEmpty()) {
                Text("已有的标签", fontWeight = FontWeight.Medium)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { others.forEach { tag -> Pill(tag, SparkText.spaced("加上标签", tag)) { add(tag); words = "" } } }
            }
        }
        if (page.host.isLocal) Meta("标签会随资料库同步到你的服务，只有你自己能看到。")
    }
}
