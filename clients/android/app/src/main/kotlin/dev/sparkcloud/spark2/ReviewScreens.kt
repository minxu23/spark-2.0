package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.Review
import dev.sparkcloud.spark2.core.ShelfFilter

private val Review.Kind.title get() = when (this) {
    Review.Kind.READING -> "阅读复盘"
    Review.Kind.CLIPS -> "剪藏复盘"
    Review.Kind.TOPIC -> "来龙去脉"
    Review.Kind.CLAIMS -> "观点检验"
    Review.Kind.PICKED -> "综合小结"
    Review.Kind.TAG -> "主题综述"
}

/** What the page for a new report holds. It outlives that page while the person chooses a model. */
class ReviewWish(val kind: Review.Kind, val articles: List<String> = emptyList(), val begun: () -> Unit = {}) {
    var days by mutableIntStateOf(if (kind == Review.Kind.CLIPS) 30 else 7)
    var months by mutableIntStateOf(6)
    var topic by mutableStateOf("")
    val review get() = Review(kind, days, topic.trim(), months, articles)
}

/** The ways to a report, the reports that are being written, and those that are there. */
@Composable
fun ReviewScreen(connection: Connection, place: Place, covered: Boolean) {
    val session = session
    val episodes = session.episodes
    val talk: (@Composable () -> Unit)? = if (place.talks && episodes != null) ({ DiscussionScreen(remember(episodes) { episodes.discussion(null) }, episodes, place, covered) { place.talks = false } }) else null
    Listing(connection, place, covered, talk) {
        val list = connection.list(ShelfFilter(category = "报告"))
        val state = episodes?.state?.collectAsStateWithLifecycle()?.value
        val writing = state?.jobs.orEmpty().filter { it.review != null && it.step != Episodes.Job.Step.DONE }
        val work = remember(connection) { RowWork() }
        LaunchedEffect(list) { if (!list.state.value.loaded || list.isStale) list.reload() }
        // What was interrupted goes on, as on the page of all tasks.
        LaunchedEffect(episodes) { episodes?.resume() }
        Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
            MainTop("复盘") { PictureButton(R.drawable.search, "搜索") { place.search() } }
            Rows(connection, list, place, remember(connection) { place.rows(list.base) }, Modifier.weight(1f), today = false, work = work, covered = covered, reload = { list.reload(); connection.refreshGuests() },
                 empty = { Note("写好的复盘会列在这里。") }, show = { place.review = it.key }) {
                if (episodes == null) return@Rows
                item("tiles") { Inset { Tiles({ place.over = Place.Over.Write(ReviewWish(it)) }) { place.talks = true } } }
                val halt = state?.halt
                if (halt != null && writing.isNotEmpty()) item("halt") { Inset { Note(halt, "继续", episodes::goOn) } }
                if (writing.isNotEmpty()) item("writing") { SectionTitle(if (writing.any { it.isOpen }) "正在写" else "没有写成") }
                items(writing, { "job ${it.id}" }) { JobRow(it, episodes, place, state?.running == null) }
                item("reports") { SectionTitle("复盘和报告") }
            }
        }
    }
}

@Composable
private fun JobRow(job: Episodes.Job, episodes: Episodes, place: Place, isIdle: Boolean) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 10.dp)) {
    Text(job.title, fontWeight = FontWeight.Medium)
    if (job.step == Episodes.Job.Step.RUNNING) Working(job.words) else Text(job.words, color = if (job.step == Episodes.Job.Step.FAILED) Spark.colors.warm else Spark.colors.muted, style = Spark.meta)
    Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
        // This one keeps its place, or the second of two quick taps on the other would throw the work away.
        PlainButton(if (job.isOpen) "停止" else "移除") { episodes.remove(job.id) }
        if (job.step == Episodes.Job.Step.FAILED) PlainButton("重试") { episodes.withModel(place) { episodes.retry(job.id) } }
        if (job.step == Episodes.Job.Step.WAITING && isIdle) PlainButton("继续") { episodes.retry(job.id) }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

/** As on the page of Spark 1.0. */
@Composable
private fun Tiles(choose: (Review.Kind) -> Unit, discuss: () -> Unit) = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(10.dp)) {
    @Composable
    fun RowScope.tile(kind: Review.Kind, about: String, icon: Int) = Tile(kind.title, about, icon, Modifier.weight(1f).fillMaxHeight()) { choose(kind) }
    val pairs = listOf<@Composable RowScope.() -> Unit>(
        { tile(Review.Kind.READING, "这段时间读了什么、收获", R.drawable.review_reading) }, { tile(Review.Kind.CLIPS, "存下来的文章讲了什么", R.drawable.review_clips) },
        { tile(Review.Kind.TOPIC, "一个主题怎么演变", R.drawable.review_topic) }, { tile(Review.Kind.CLAIMS, "当初的判断应验了没", R.drawable.review_claims) })
    // Large letters need the whole width.
    for (row in pairs.chunked(if (LocalDensity.current.fontScale > 1.4f) 1 else 2)) Row(Modifier.fillMaxWidth().height(IntrinsicSize.Max), Arrangement.spacedBy(10.dp)) { row.forEach { it() } }
    Tile("讨论", "向整个资料库提问，回答注明出处", R.drawable.review_discuss, Modifier.fillMaxWidth(), discuss)
}

@Composable
private fun Tile(title: String, about: String, icon: Int, modifier: Modifier, open: () -> Unit) =
    Column(modifier.clip(RoundedCornerShape(12.dp)).background(Spark.colors.soft).clickable(role = Role.Button, onClick = open).padding(14.dp), Arrangement.spacedBy(5.dp)) {
        Icon(painterResource(icon), null, Modifier.size(24.dp), Spark.colors.accent)
        Text(title, fontWeight = FontWeight.Medium)
        Meta(about)
    }

/** Asks for the span or the topic, and says how many articles go to which model before anything is sent. */
@Composable
fun WriteScreen(wish: ReviewWish, episodes: Episodes, place: Place, close: () -> Unit) {
    val session = session
    val model = episodes.assistant.state.collectAsStateWithLifecycle().value.choice?.model
    // Of the topic only whether there is one, because nobody searches before 「开始」.
    val key = Triple(wish.days, wish.months, wish.topic.isBlank())
    var counted by remember { mutableStateOf<Pair<Any, Review.Outlook>?>(null) }
    LaunchedEffect(key) { counted = key to episodes.outlook(wish.review) }
    val outlook = counted?.takeIf { it.first == key }?.second
    val isReady = outlook != null && outlook.problem == null && model != null
    val hasTopic = wish.kind == Review.Kind.TOPIC || wish.kind == Review.Kind.CLAIMS
    BackHandler(onBack = close)
    Sheet(wish.kind.title, "取消", close, {
        PlainButton("开始", if (isReady) Spark.colors.accent else Spark.colors.muted) {
            if (!isReady) return@PlainButton
            session.work { episodes.start(wish.review) }
            close()
            wish.begun()
        }
    }) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            when (wish.kind) {
                Review.Kind.READING, Review.Kind.CLIPS -> Pills((if (wish.kind == Review.Kind.READING) listOf(7, 30) else listOf(30, 90)).map { it to "近 $it 天" }, wish.days) { wish.days = it }
                Review.Kind.PICKED -> Text("选了 ${wish.articles.size} 篇")
                Review.Kind.TAG -> Text("主题：${wish.topic}")
                else -> (if (wish.kind == Review.Kind.CLAIMS) "主题，可以不填" else "主题，比如：具身智能").let { hint -> Field(wish.topic, { wish.topic = it }, "主题", hint = hint) }
            }
            if (wish.kind == Review.Kind.CLAIMS) {
                Text("检验多久以前的判断", Modifier.padding(top = 8.dp))
                Pills(listOf(3 to "3 个月以前", 6 to "半年以前", 12 to "一年以前"), wish.months) { wish.months = it }
            }
            Meta(when (wish.kind) {
                Review.Kind.READING -> "读了什么、主要收获、反复出现的话题。${Review.WHAT_IS_READ}"
                Review.Kind.CLIPS -> "存下来的文章归成几个话题、各自要点、关注点怎么变的。"
                Review.Kind.TOPIC -> "按主题检索资料库，按时间排开写。"
                Review.Kind.CLAIMS -> "从写过小结的内容里摘出当时的判断，对照后来的内容。不填主题，就检验那段时间以前的全部判断。每次最多用较早的 ${Review.MOST_OLD} 篇和之后的 ${Review.MOST_NEW} 篇，都从最近的取起。"
                Review.Kind.PICKED -> "写出这几篇共同的话题、各自的要点和分歧。"
                Review.Kind.TAG -> "写出这个主题下各篇合起来讲什么、相互印证的看法和分歧。"
            })
        }
        Panel {
            val problem = outlook?.problem
            if (outlook == null) Text("正在清点…", color = Spark.colors.muted)
            else if (problem != null) { if (!(hasTopic && wish.kind == Review.Kind.TOPIC && wish.topic.isBlank())) Text(problem, color = Spark.colors.warm) else Text(problem, color = Spark.colors.muted) }
            else if (model == null) {
                Text("${if (hasTopic) "检索范围" else "会用到"} ${outlook.articles} 篇")
                PlainButton("先选一个模型") { episodes.withModel(place) {} }
            }
            else { Text("模型：$model"); Meta(cost(wish, outlook, model)) }
        }
    }
}

private fun cost(wish: ReviewWish, outlook: Review.Outlook, model: String): String {
    val count = outlook.articles
    val search = "在 $count 篇里检索。先把提到这个主题的几段文字发给 $model 弄清含义，再请它判断最多 ${Review.MOST_SCREENED} 篇的标题和片段是否相关，最后用"
    val yours = "还有你的读后感、划线和笔记（每篇最多 12 处）发给 $model，问 1 次。"
    return when (wish.kind) {
        Review.Kind.TAG -> (if (outlook.all > count) "一共 ${outlook.all} 篇，用最近的 $count 篇。" else "") + "会把这 $count 篇的标题、小结或开头发给 $model，问 1 次。"
        Review.Kind.READING, Review.Kind.CLIPS -> (if (outlook.all > count) "一共 ${outlook.all} 篇，用最近的 $count 篇。" else "") + "会把这 $count 篇的标题、小结或开头，$yours"
        Review.Kind.PICKED -> "会把这 $count 篇的正文，${yours}太长的只取前面一部分。" + if (count < wish.articles.size) "其余的没有正文，或者是报告、简报，不用。" else ""
        Review.Kind.TOPIC -> "${search}最多 ${Review.MOST_ON_TOPIC} 篇的小结或开头写。最多问 ${outlook.questions} 次。"
        Review.Kind.CLAIMS -> if (wish.topic.isBlank()) "会把 $count 篇的小结发给 $model，最多问 ${outlook.questions} 次。" else "${search}找到的小结写。最多问 ${outlook.questions} 次。"
    } + "可能产生费用。"
}
