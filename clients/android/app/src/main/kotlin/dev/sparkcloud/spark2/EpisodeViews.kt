package dev.sparkcloud.spark2

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.Transcript

internal val session @Composable get() = (LocalContext.current.applicationContext as SparkApp).session

/** Runs [start] at once, or after the person has chosen a model. */
fun Episodes.withModel(place: Place, start: () -> Unit) {
    if (assistant.state.value.choice != null) start() else place.over = Place.Over.Assistant(start, place.over)
}

/** Under the title of an article of this phone: what can be done with it, how far that is, and why it failed. */
@Composable
fun EpisodeBar(page: ReaderPage, episodes: Episodes, place: Place) {
    val session = session
    val id = page.item.id
    val state by episodes.state.collectAsStateWithLifecycle()
    val reading by page.state.collectAsStateWithLifecycle()
    val title = reading.document?.title ?: page.item.title
    val job = state.job(id)
    var listening by rememberSaveable { mutableStateOf(false) }
    var translating by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(reading.document?.rev) { episodes.look(id) }
    // The summary came while the page was open.
    var worked by remember { mutableStateOf(false) }
    LaunchedEffect(job?.isOpen == true) { if (job?.isOpen == true) worked = true else if (worked) { worked = false; page.open(); episodes.look(id) } }
    if (job?.isOpen == true) return Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        Box(Modifier.weight(1f)) { if (job.step == Episodes.Job.Step.RUNNING) Working(job.words) else Text(job.words, color = Spark.colors.muted) }
        if (state.running == null) PlainButton("继续") { episodes.retry(id) }
        PlainButton("停止") { episodes.remove(id) }
    }
    val offer = state.offers[id] ?: return
    val failed = job?.takeIf { it.step == Episodes.Job.Step.FAILED }
    if (failed != null) {
        if (episodes.canHear(failed, offer)) Note(failed.words, "转写") { listening = true }
        else Note(failed.words, "重试") { episodes.withModel(place) { episodes.retry(id) } }
    } else if (offer.writer == null && offer.kind == Episodes.Offer.Kind.AUDIO) {
        if (episodes.canListen) PlainButton("转写并整理") { listening = true } else Note(DEAF)
    }
    val sums = offer.writer == null && offer.canSum && offer.kind != Episodes.Offer.Kind.AUDIO && (failed == null || failed.isTranslation)
    val translates = offer.canTranslate && failed?.isTranslation != true
    if (sums || translates) FlowRow(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
        if (sums) PlainButton(if (offer.kind == Episodes.Offer.Kind.ARTICLE) "写小结" else "整理") { episodes.withModel(place) { session.work { episodes.start(id, title) } } }
        if (translates) PlainButton(if (reading.bilingual == null) "翻译成中文" else "补上译文") { episodes.withModel(place) { translating = true } }
    }
    if (translating) AlertDialog({ translating = false }, { PlainButton("翻译") { translating = false; session.work { episodes.translate(id, title) } } }, containerColor = Spark.colors.paper,
                                 dismissButton = { PlainButton("取消") { translating = false } }, title = { Text("翻译这一篇？") },
                                 text = { Text("还没有译文的 ${offer.untranslated} 段会分批发给 ${episodes.assistant.state.value.choice?.model ?: "模型"}，可能产生费用。译文写在每段原文下面，原文不变。") })
    if (listening) ListenQuestion(offer, { listening = false }) { language -> session.work { episodes.start(id, title, language) } }
}

private const val DEAF = "这一期只有音频。这台设备不能在本机转写：需要 Android 13 或更新的系统，而且要自带本机语音识别。"

/** Whether listening is what helps now. The person may have chosen the wrong language before. */
private fun Episodes.canHear(failed: Episodes.Job, offer: Episodes.Offer?) = canListen && offer?.hasAudio == true && (failed.isWordless || failed.isHeard)

/** Asks before the audio of an episode is loaded, and what language to listen for. */
@Composable
fun ListenQuestion(offer: Episodes.Offer?, close: () -> Unit, start: (String) -> Unit) {
    val context = LocalContext.current
    var wanted by rememberSaveable { mutableStateOf<String?>(null) }
    val asker = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { isAllowed ->
        val language = wanted
        close()
        if (isAllowed && language != null) start(language) else tell(context, "没有这项权限，系统不让转写。可以在系统设置里给 Spark 打开「麦克风」。")
    }
    val isAllowed = context.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    val size = (offer?.seconds ?: 0) / 60
    val all = listOf("zh" to "中文", "en" to "英语")
    AlertDialog(close, {
        Column(horizontalAlignment = Alignment.End) {
            for ((code, name) in if (offer?.language?.startsWith("zh") == true) all else all.reversed()) PlainButton("按${name}转写") {
                if (isAllowed) { close(); start(code) } else { wanted = code; asker.launch(Manifest.permission.RECORD_AUDIO) }
            }
            PlainButton("取消", Spark.colors.muted, close)
        }
    }, containerColor = Spark.colors.paper, title = { Text("下载音频并转写？") }, text = {
        Text((if (size > 0) "音频大约 $size MB，" else "") + "转写在这台设备上完成，要一段时间，最好留在 Spark 里，离开后可能停下，回来接着写。写好后删除音频。选过模型的话，接着写小结和整理稿。" +
             if (isAllowed) "" else "\n\nAndroid 把转写归在「麦克风」权限里，所以会先问你一次。Spark 只读下载的音频，不会打开麦克风。")
    })
}

/** More to do with an article that has its summary, for the menu of the page. */
@Composable
fun EpisodeActions(page: ReaderPage, episodes: Episodes, place: Place, listen: () -> Unit, close: () -> Unit) {
    val session = session
    val state by episodes.state.collectAsStateWithLifecycle()
    val model by episodes.assistant.state.collectAsStateWithLifecycle()
    val id = page.item.id
    val offer = state.offers[id] ?: return
    val rests = state.job(id)?.isOpen != true
    if (offer.hasWords) DropdownMenuItem({ Text("文字记录") }, { close(); place.over = Place.Over.Words(page) })
    // The words may be in the wrong language, or not those of the episode.
    if (offer.hasWords && offer.hasAudio && episodes.canListen && rests) DropdownMenuItem({ Text("重新转写…") }, { close(); listen() })
    if (offer.writer != null && offer.canSum && model.choice != null && rests) DropdownMenuItem({ Text(if (offer.kind == Episodes.Offer.Kind.ARTICLE) "重新写小结" else "重新整理") }, {
        close()
        session.work { episodes.start(id, page.state.value.document?.title ?: page.item.title) }
    })
}

/** What was said, with its times. */
@Composable
fun WordsScreen(page: ReaderPage, episodes: Episodes, start: Int?, close: () -> Unit) {
    val context = LocalContext.current
    val original = page.state.collectAsStateWithLifecycle().value.original
    var words by remember(page) { mutableStateOf<Transcript?>(null) }
    var isMissing by remember(page) { mutableStateOf(false) }
    // The note about the origin is the first row.
    val rows = rememberLazyListState(start?.plus(1) ?: 0)
    LaunchedEffect(page) {
        words = episodes.words(page.item.id)
        isMissing = words == null
    }
    BackHandler(onBack = close)
    ListSheet("文字记录", close) {
        val found = words
        if (found == null) return@ListSheet Inset { if (isMissing) Note("文字记录没有读出来。") else Working("正在读取…") }
        val hasTimes = remember(found) { found.parts.any { it.at > 0 } }
        val video = original?.takeIf { android.net.Uri.parse(it).run { host?.endsWith("youtube.com") == true && isHierarchical && getQueryParameter("v") != null } }
        LazyColumn(Modifier.fillMaxSize(), rows, PaddingValues(bottom = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            item { Inset { Meta(found.origin.title + "。可能有识别错误。", Modifier.fillMaxWidth()) } }
            itemsIndexed(found.parts) { place, part ->
                Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp, vertical = 8.dp), Arrangement.spacedBy(3.dp)) {
                    part.speaker?.takeIf { place == 0 || found.parts[place - 1].speaker != it }?.let { Text(it, fontWeight = FontWeight.Medium) }
                    if (hasTimes && (part.at > 0 || place == 0)) {
                        if (video == null) Meta(clock(part.at)) else Box(Modifier.heightIn(min = 48.dp).clickable(onClickLabel = "从这里播放", role = Role.Button) { context.browse("$video&t=${part.at.toInt()}s") }, Alignment.CenterStart) {
                            Text(clock(part.at), color = Spark.colors.accent, style = Spark.meta)
                        }
                    }
                    SelectionContainer { Text(part.text) }
                }
            }
        }
    }
}

private fun clock(seconds: Double): String = seconds.toInt().let { if (it < 3600) "%02d:%02d".format(it / 60, it % 60) else "%d:%02d:%02d".format(it / 3600, it / 60 % 60, it % 60) }

/** One line on 「今天」 while summaries are being written or when they stopped. */
@Composable
fun EpisodeStatus(episodes: Episodes, open: () -> Unit) {
    val state by episodes.state.collectAsStateWithLifecycle()
    state.problem?.let { return StatusLine(it, false, true, "打开整理任务", open) }
    val first = state.running ?: state.open.firstOrNull()
    val words = state.halt ?: first?.let { it.words.trimEnd('。') + "：" + it.title + if (state.open.size > 1) "，还有 ${state.open.size - 1} 篇" else "" } ?: return
    StatusLine(words, state.running != null, state.halt != null, "打开整理任务", open)
}

/** 「整理任务」: what is being worked on, what waits and what came of the rest. */
@Composable
fun JobsScreen(episodes: Episodes, place: Place, close: () -> Unit) {
    val session = session
    val state by episodes.state.collectAsStateWithLifecycle()
    var listening by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(episodes) {
        episodes.resume()
        episodes.state.value.jobs.filter { (it.isWordless || it.isHeard) && it.id !in episodes.state.value.offers }.forEach { episodes.look(it.id) }
    }
    BackHandler(onBack = close)
    val ended = state.jobs.filter { !it.isOpen }.reversed()
    ListSheet("整理任务", close, if (ended.isEmpty()) null else ({ PlainButton("清除已结束的", run = episodes::clearDone) })) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            state.problem?.let { item("problem") { Inset { Note(it) } } }
            state.halt?.let { item("halt") { Inset { Note(it, "继续", episodes::goOn) } } }
            if (state.jobs.isEmpty()) item("empty") { Inset { Note("还没有整理任务。打开一篇节目或文章，点「整理」「写小结」或「翻译成中文」，也可以在「复盘」里写一篇。") } }
            val all = state.open + ended
            itemsIndexed(all, { _, job -> job.id }) { _, job ->
                Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp)) {
                    Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(job.hasPage, "打开这一篇", Role.Button) { if (job.review != null) place.tab = Place.Tab.REVIEW; place.show(ShelfItem.Key(ResourceKind.DOC, job.id)) }.padding(top = 10.dp), Alignment.CenterStart) {
                        Text(job.title, fontWeight = FontWeight.Medium)
                    }
                    if (job.step == Episodes.Job.Step.RUNNING) Working(job.words)
                    else Text(if (job.isOpen) job.words else job.words.removeSuffix("。") + "，" + agoText(job.changed), color = if (job.step == Episodes.Job.Step.FAILED) Spark.colors.warm else Spark.colors.muted, style = Spark.meta)
                    Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                        if (job.step == Episodes.Job.Step.FAILED) {
                            if (episodes.canHear(job, state.offers[job.id])) PlainButton("转写") { listening = job.id }
                            else PlainButton("重试") { episodes.withModel(place) { episodes.retry(job.id) } }
                        }
                        if (job.step == Episodes.Job.Step.WAITING && state.running == null) PlainButton("继续") { episodes.retry(job.id) }
                        PlainButton(if (job.isOpen) "停止" else "移除", if (job.isOpen) Spark.colors.accent else Spark.colors.muted) { episodes.remove(job.id) }
                    }
                    HorizontalDivider(color = Spark.colors.rule)
                }
            }
        }
    }
    listening?.let(state::job)?.let { job -> ListenQuestion(state.offers[job.id], { listening = null }) { language -> session.work { episodes.start(job.id, job.title, language) } } }
}

/** What happens with several articles at once is shown before anything is sent. */
@Composable
private fun PlanQuestion(episodes: Episodes, plan: Episodes.Plan, close: () -> Unit, start: () -> Unit) {
    val model by episodes.assistant.state.collectAsStateWithLifecycle()
    val count = plan.articles.size
    val skipped = if (plan.skipped.isEmpty()) "" else (if (count == 0) "" else "不整理的：") + plan.skipped + "。"
    AlertDialog(close, { if (count == 0) PlainButton("好", run = close) else PlainButton("整理") { close(); start() } }, containerColor = Spark.colors.paper,
                dismissButton = if (count == 0) null else ({ PlainButton("取消", run = close) }),
                title = { Text(if (count == 0) "没有可以整理的文章" else "整理 $count 篇？") },
                text = { Text(if (count == 0) skipped else "文字会一篇一篇发给 ${model.choice?.model ?: "模型"}，可能产生费用。节目写小结和整理稿，文章只写小结。$skipped") })
}

/** What would be written about several articles, while the person is asked. It outlives the page where it began. */
class PlanWish {
    var plan by mutableStateOf<Episodes.Plan?>(null)
    var started: () -> Unit = {}

    /** Counts first. [ids] is asked for only when a model is there. */
    fun ask(session: MobileSession, place: Place, started: () -> Unit = {}, ids: suspend () -> List<String>) {
        val episodes = session.episodes ?: return
        this.started = started
        episodes.withModel(place) { session.work { plan = episodes.plan(ids()) } }
    }
}

@Composable
fun PlanQuestion(wish: PlanWish) {
    val session = session
    val episodes = session.episodes ?: return
    wish.plan?.let { found -> PlanQuestion(episodes, found, { wish.plan = null }) { wish.started(); session.work { episodes.start(found.articles) } } }
}

/** One line that leads to more, over a list. */
@Composable
fun StatusLine(words: String, works: Boolean, isProblem: Boolean, action: String, open: () -> Unit) =
    Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().clickable(onClickLabel = action, role = Role.Button, onClick = open).heightIn(min = 48.dp).padding(horizontal = 21.dp, vertical = 6.dp),
        Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        if (works) CircularProgressIndicator(Modifier.size(16.dp), color = Spark.colors.control, strokeWidth = 2.dp)
        Text(words, Modifier.weight(1f), color = if (isProblem) Spark.colors.warm else Spark.colors.muted, style = Spark.meta, maxLines = 3, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
        Icon(painterResource(R.drawable.chevron), null, Modifier.size(18.dp), Spark.colors.muted)
    }

/** A page over the others that holds a long list. */
@Composable
private fun ListSheet(title: String, close: () -> Unit, action: (@Composable () -> Unit)? = null, content: @Composable () -> Unit) =
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp), verticalAlignment = Alignment.CenterVertically) {
            PlainButton("关闭", run = close)
            Text(title, Modifier.weight(1f).padding(start = 18.dp).semantics { heading() }, fontWeight = FontWeight.SemiBold)
            action?.invoke()
        }
        content()
    }
