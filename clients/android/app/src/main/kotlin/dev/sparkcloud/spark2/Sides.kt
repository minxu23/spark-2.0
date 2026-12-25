package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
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
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import kotlinx.coroutines.launch

/** A page behind 「复盘」. */
sealed interface Side {
    data object Notes : Side
    data object Reports : Side
    data object Topics : Side
    /** The topics of one kind, or only those with a single article. */
    data class Kind(val kind: dev.sparkcloud.spark2.core.Topics.Kind, val isSingle: Boolean = false) : Side
    data object Alike : Side
    data class Topic(val name: String) : Side
    /** The latest highlights about the topic of the week. */
    data object Marks : Side
    /** What a Cloud offers to all its members, on the shelf. */
    enum class Public(val title: String) : Side { LATEST("最新"), SOURCES("来源"), POSTS("广场"), OWN("我发布的") }

    data object Projects : Side
    /** One page of a research project. */
    data class Project(val id: String, val part: Part = Part.OVERVIEW) : Side { enum class Part(val title: String) { OVERVIEW("概览"), JUDGEMENTS("判断"), FIGURES("指标"), CALENDAR("日历"), REPORTS("报告") } }
    data class Judgement(val project: String, val id: String) : Side
    /** It shows what only the connected service has. */
    val isRemote get() = this is Public || this == Projects || this is Project || this is Judgement

    val saved: String
        get() = when (this) {
            Notes -> "notes"
            Reports -> "reports"
            Topics -> "topics"
            Alike -> "alike"
            Marks -> "marks"
            is Kind -> (if (isSingle) "single " else "kind ") + kind.name
            is Topic -> "topic $name"
            // It needs the connection, which is not there at once after a new start.
            is Public, Projects, is Project, is Judgement -> ""
        }

    companion object {
        fun of(saved: String): Side? {
            val name = saved.substringAfter(' ', "")
            return when (saved.substringBefore(' ')) {
                "notes" -> Notes
                "reports" -> Reports
                "topics" -> Topics
                "alike" -> Alike
                "marks" -> Marks
                "topic" -> Topic(name)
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
    if (look != null) SidePage(connection, place, look, covered) else Overview(connection, place)
}

/** Read again whenever something was marked, read or tagged. */
@Composable
private fun rememberLookBack(connection: Connection, tried: () -> Unit = {}): LookBack? {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var back by remember(connection) { mutableStateOf(connection.looked) }
    LaunchedEffect(connection, stamp, changes) { connection.lookBack()?.let { back = it }; tried() }
    return back
}

@Composable
private fun Overview(connection: Connection, place: Place) {
    // Nothing stands there before everything does, so that nothing moves.
    var isReady by remember(connection) { mutableStateOf(connection.looked != null) }
    val back = rememberLookBack(connection) { isReady = true }
    val session = session
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        MainTop("复盘") { PictureButton(R.drawable.search, "搜索") { place.search() } }
        if (isReady) LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
            if (back != null) {
                item("days") { Wide { Text("近 7 天，阅读 ${back.read} 篇，划线 ${back.marked} 处", color = Spark.colors.muted, style = Spark.status) } }
                back.top?.let { top ->
                    item("top") {
                        SectionTitle(top.name)
                        Wide {
                            Text("划线最多的主题，共 ${top.quotes.size} 处", color = Spark.colors.muted, style = Spark.note)
                            Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
                                PlainLink("查看划线") { place.look(Side.Marks) }
                                PlainLink("不准确") { session.work { connection.dismiss(top) } }
                            }
                        }
                    }
                }
                back.quotes.takeIf { it.isNotEmpty() }?.let { all ->
                    item("quote") {
                        val at = all.indexOfFirst { it.article.id to it.id == place.quote }.coerceAtLeast(0)
                        val quote = all[at]
                        SectionTitle("往期划线")
                        Wide {
                            Text(quote.words, Modifier.clickable(onClickLabel = "打开这一处", role = Role.Button) { session.show(connection, quote, place) }.background(Spark.colors.mark), style = Spark.body, maxLines = 12, overflow = TextOverflow.Ellipsis)
                            Meta("${quote.title}，${shortDay(quote.created)}", Modifier.padding(top = 4.dp))
                            if (quote.note.isNotEmpty()) Text("批注：${quote.note}", Modifier.padding(top = 6.dp), style = Spark.note)
                            Row(Modifier.padding(top = 8.dp), Arrangement.spacedBy(10.dp)) {
                                Pill(if (quote.note.isEmpty()) "写批注" else "改批注") { connection.noted(quote.article)?.let { place.over = Place.Over.Mark(it, quote.id) } }
                                if (all.size > 1) Pill("换一条") { place.quote = all[(at + 1) % all.size].let { it.article.id to it.id } }
                            }
                        }
                    }
                }
            }
            if (session.episodes != null) item("ask") { Column(Modifier.padding(top = 10.dp, bottom = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) { SearchButton("提问", R.drawable.review_discuss) { place.talk() } } }
            item("notes") { Entry("读书笔记", R.drawable.notes, back?.let { "${it.noted} 篇" }.orEmpty()) { place.look(Side.Notes) } }
            item("reports") { Entry("复盘报告", R.drawable.report, back?.let { "${it.reports} 篇" }.orEmpty()) { place.look(Side.Reports) } }
            item("topics") { Entry("主题", R.drawable.review_topic, back?.let { "${it.topics} 个" }.orEmpty()) { place.look(Side.Topics) } }
        }
    }
}

@Composable
internal fun Wide(content: @Composable ColumnScope.() -> Unit) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp), content = content)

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
    val beside = listOf("读书笔记" to Side.Notes, "复盘报告" to Side.Reports, "主题" to Side.Topics).map { (title, one) -> Sibling(title, one == look) { if (one != look) place.turn(one) } }
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        when (look) {
            Side.Notes -> Noted(connection, place, covered) { SubTop("读书笔记", back, beside) { PictureButton(R.drawable.search, "搜索") { place.search(ShelfFilter(list = ShelfFilter.Collected.NOTES)) } } }
            Side.Reports -> Reports(connection, place, covered) { SubTop("复盘报告", back, beside) { PictureButton(R.drawable.search, "搜索") { place.search(ShelfFilter(category = "报告")) } } }
            Side.Topics -> AllTopics(connection, place) { SubTop("主题", back, beside) { PictureButton(R.drawable.search, "搜索") { place.searchTopics() } } }
            is Side.Kind -> OneKind(connection, place, look) { SubTop(look.kind.title + if (look.isSingle) "，仅 1 篇" else "", back) }
            Side.Alike -> Alike(connection, place) { SubTop("相近主题", back) }
            is Side.Topic -> OneTopic(connection, place, look.name, covered, back)
            Side.Marks -> Marks(connection, place) { SubTop(it, back) }
            is Side.Public -> PublicPage(connection, place, look, back)
            Side.Projects -> ProjectsPage(place, back)
            is Side.Project -> ProjectPage(place, look, back)
            is Side.Judgement -> JudgementPage(place, look, back)
        }
    }
}

@Composable
private fun ColumnScope.Noted(connection: Connection, place: Place, covered: Boolean, top: @Composable () -> Unit) {
    var isRemarked by rememberSaveable { mutableStateOf(false) }
    val filter = ShelfFilter(list = if (isRemarked) ShelfFilter.Collected.REMARKED else ShelfFilter.Collected.NOTES)
    val list = connection.list(filter)
    val back = rememberLookBack(connection)
    val work = remember(list) { RowWork() }
    LaunchedEffect(list) { if (!list.state.value.loaded || list.isStale) list.reload() }
    top()
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).heightIn(min = 48.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(back?.let { if (isRemarked) "${it.remarked} 篇" else "${it.noted} 篇，${it.marks} 处划线" }.orEmpty(), Modifier.weight(1f), color = Spark.colors.muted, style = Spark.status)
        Choice("全部", !isRemarked) { isRemarked = false }
        Choice("有批注", isRemarked) { isRemarked = true }
    }
    Rows(connection, list, place, place.rows(filter), Modifier.weight(1f), today = false, work = work, covered = covered, note = { connection.jottings(it).toString() }, reload = { list.reload(); connection.refreshGuests() },
         empty = { Note(if (isRemarked) "暂无批注。" else "暂无笔记。阅读时选中文字，可以划线和写批注。") }, show = { place.open = it.key })
}

private val WAYS = listOf(Triple(Review.Kind.READING, "一段时间的阅读与收获", R.drawable.review_reading), Triple(Review.Kind.CLIPS, "剪藏文章的内容归纳", R.drawable.review_clips),
                          Triple(Review.Kind.TOPIC, "主题的演变过程", R.drawable.review_topic), Triple(Review.Kind.CLAIMS, "对过往判断的检验", R.drawable.review_claims))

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
    LaunchedEffect(list) { if (!list.state.value.loaded || list.isStale) list.reload() }
    LaunchedEffect(connection, stamp) { if (connection.hasFacets) connection.facets.load() }
    // What was interrupted goes on, as on the page of all tasks.
    LaunchedEffect(episodes) { episodes?.resume() }
    top()
    Rows(connection, list, place, remember(connection) { place.rows(list.base) }, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(); connection.refreshGuests() },
         empty = { Note("写好的复盘会列在这里。") }, show = { place.open = it.key }) {
        if (episodes != null) {
            items(WAYS, { it.first }) { (kind, about, icon) -> Entry(kind.title, icon, about = about) { place.over = Place.Over.Write(ReviewWish(kind)) } }
            val halt = state?.halt
            if (halt != null && writing.isNotEmpty()) item("halt") { Inset { Note(halt, "继续", episodes::goOn) } }
            if (writing.isNotEmpty()) item("writing") { SectionTitle(if (writing.any { it.isOpen }) "正在写" else "没有写成") }
            items(writing, { "job ${it.id}" }) { JobRow(it, episodes, place, state?.running == null) }
        }
        item("history") { SectionTitle("历史报告") { facets.value?.categories?.firstOrNull { it.name == "报告" }?.let { Meta("${it.count} 篇") } } }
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
private fun ColumnScope.Lines(content: LazyListScope.() -> Unit) =
    LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally, content = content)

@Composable
private fun TopicRow(topic: Topics.Topic, place: Place, detail: String = "${topic.count} 篇") = Entry(topic.name, detail = detail) { place.look(Side.Topic(topic.name)) }

@Composable
private fun ColumnScope.AllTopics(connection: Connection, place: Place, top: @Composable () -> Unit) {
    val topics = rememberTopics(connection)
    top()
    if (topics == null) return
    Count("${topics.all.size} 个")
    Lines {
        if (topics.all.isEmpty()) item { Inset { Note("暂无主题。整理文章时会写入标签，也可以在文章的「更多操作」里自己加。") } }
        if (topics.isSmall) items(topics.all, { it.name }) { TopicRow(it, place) }
        else {
            if (topics.latest.isNotEmpty()) item("latest") { SectionTitle("近 30 天") }
            items(topics.latest, { it.name }) { TopicRow(it, place, "新增 ${it.fresh} 篇") }
            item("kinds") { SectionTitle("分类") }
            items(Topics.Kind.entries, { "kind ${it.name}" }) { kind -> Entry(kind.title, detail = "${topics.of(kind).size} 个") { place.look(Side.Kind(kind)) } }
        }
        if (topics.alike.isNotEmpty()) {
            item("tidy") { SectionTitle("整理") }
            item("alike") { Entry("相近主题", detail = "${topics.alike.size} 组") { place.look(Side.Alike) } }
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
    Count("${if (look.isSingle) shown.size else all.size} 个")
    Lines {
        if (all.isEmpty()) item { Inset { Note("暂无主题。打开一个主题，可以在「更多操作」里改分类。") } }
        items(shown.take(most), { it.name }) { TopicRow(it, place) }
        if (shown.size > most) item("more") { Wide { PlainLink("继续显示，还有 ${shown.size - most} 个") { most += STEP } } }
        val single = all.size - shown.size
        if (!look.isSingle && single > 0) item("single") { Entry("仅 1 篇的主题", detail = "$single 个") { place.look(look.copy(isSingle = true)) } }
    }
}

private const val STEP = 40

@Composable
private fun ColumnScope.Alike(connection: Connection, place: Place, top: @Composable () -> Unit) {
    val topics = rememberTopics(connection)
    val session = session
    top()
    if (topics == null) return
    Count("${topics.alike.size} 组")
    Lines {
        if (topics.alike.isEmpty()) item { Inset { Note("暂无相近主题。") } }
        items(topics.alike, { it.one.name + "\n" + it.other.name }) { pair ->
            val (one, other) = pair
            Wide {
                Text(one.name, Modifier.padding(top = 13.dp), style = Spark.row, fontWeight = FontWeight.Medium)
                Meta("${one.count} 篇，另有「${other.name}」${other.count} 篇", Modifier.padding(top = 3.dp))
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
    Count(topics?.let { "${topic?.count ?: 0} 篇" }.orEmpty())
    Rows(connection, list, place, place.rows(filter), Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload() }, empty = { Note("这个主题下暂无文章。") }, show = { place.open = it.key })
}

@Composable
private fun ColumnScope.Marks(connection: Connection, place: Place, top: @Composable (String) -> Unit) {
    val found = rememberLookBack(connection)
    val session = session
    top(found?.top?.name.orEmpty())
    val quotes = found?.top?.quotes ?: return
    Count("近 7 天，${quotes.size} 处划线")
    Lines {
        items(quotes, { "${it.article} ${it.id}" }) { quote ->
            Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(role = Role.Button) { session.show(connection, quote, place) }.padding(horizontal = 21.dp)) {
                Text(quote.words, Modifier.padding(top = 14.dp).background(Spark.colors.mark), style = Spark.body, maxLines = 12, overflow = TextOverflow.Ellipsis)
                if (quote.note.isNotEmpty()) Text("批注：${quote.note}", Modifier.padding(top = 6.dp), style = Spark.note)
                Meta(quote.title, Modifier.padding(top = 6.dp, bottom = 14.dp))
                HorizontalDivider(color = Spark.colors.rule)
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
            if (words.isEmpty()) item("head") { if (!found.isNullOrEmpty()) SectionTitle("近 30 天") }
            else if (found?.isEmpty() == true) item("head") { Inset { Note("没有找到主题。") } }
            items(found.orEmpty().take(200), { it.name }) { topic -> Entry(topic.name, detail = if (words.isEmpty()) "新增 ${topic.fresh} 篇" else "${topic.count} 篇") { place.endSearch(); place.look(Side.Topic(topic.name)) } }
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
        FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { tags.forEach { tag -> Pill("$tag ×", "去掉标签 $tag") { page.setTags(tags - tag) } } }
        if (isFull) Meta("一篇最多 ${ArticleTags.MOST} 个标签。")
        else {
            Field(words, { words = it }, "新标签", hint = "输入标签")
            if (name != null && name !in tags) PlainButton("加上「$name」") { add(name); words = "" }
            val others = used.filter { it !in tags && (name == null || it.contains(name, ignoreCase = true)) }.take(30)
            if (others.isNotEmpty()) {
                Text("已有的标签", fontWeight = FontWeight.SemiBold)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { others.forEach { tag -> Pill(tag, "加上标签 $tag") { add(tag); words = "" } } }
            }
        }
        if (page.host.isLocal) Meta("标签会随资料库同步到你的服务，只有你自己能看到。")
    }
}
