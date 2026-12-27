package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.Organizer
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem

private enum class Record(val title: String) { OPERATIONS("操作记录"), REFUSALS("做不到的事") }

/** 「交代一件事」: where the person asks something or gives Spark something to do, after `AgentView.swift`. */
@Composable
fun OrganizerScreen(organizer: Organizer, episodes: Episodes, place: Place, covered: Boolean, close: () -> Unit) {
    val state by organizer.state.collectAsStateWithLifecycle()
    val model = episodes.assistant.state.collectAsStateWithLifecycle().value.choice?.model
    val work by episodes.state.collectAsStateWithLifecycle()
    var text by rememberSaveable { mutableStateOf(organizer.draft) }
    var record by rememberSaveable { mutableStateOf<Record?>(null) }
    var asked by rememberSaveable { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var clearing by rememberSaveable { mutableStateOf(false) }
    val focus = LocalFocusManager.current
    val rows = place.tidyRows
    val back = { if (record != null) record = null else close() }
    LaunchedEffect(organizer) {
        // From before the system ended Spark.
        if (organizer.draft.isEmpty()) organizer.draft = text
        organizer.load()
    }
    // The words are taken back when they were answered, and stay when they were not.
    var seen by remember { mutableStateOf(state.messages.size to state.isAsking) }
    LaunchedEffect(state.messages.size, state.isAsking) {
        val new = state.messages.size to state.isAsking
        if (new == seen) return@LaunchedEffect
        seen = new
        text = organizer.draft
        // An answer is read from its beginning.
        if (state.messages.isNotEmpty()) rows.animateScrollToItem(if (state.isAsking) state.messages.size else state.messages.size - 1)
    }
    // The questions asked so far, from where the person comes back here.
    if (asked) return DiscussionScreen(remember(episodes) { episodes.discussion(null) }, episodes, place, covered) { asked = false }
    BackHandler(!covered) { back() }
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top)), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 9.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
            BackButton(back)
            Text(record?.title ?: TITLE, Modifier.weight(1f).semantics { heading() }, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (record == null) Box {
                PictureButton(R.drawable.more, "更多操作") { menu = true }
                DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                    Record.entries.forEach { one -> DropdownMenuItem({ Text(one.title) }, { menu = false; focus.clearFocus(); record = one }) }
                    DropdownMenuItem({ Text("以前的问答") }, { menu = false; focus.clearFocus(); asked = true })
                    DropdownMenuItem({ Text("新对话") }, { menu = false; clearing = true }, enabled = state.messages.isNotEmpty() && !state.isAsking)
                }
            }
        }
        when (record) {
            Record.OPERATIONS -> Records(if (state.operations.isEmpty()) "还没有做过什么。Spark 替你做的每件事都会记在这里，可以撤销。" else null) {
                items(state.operations, { it.id }) { one ->
                    val asked = if (one.model.isEmpty()) "" else "，${one.model.substringAfterLast('/')}，听懂这句话问了${one.questions}次"
                    RecordRow(one.title, moment(one) + asked) {
                        Text(one.about, color = Spark.colors.muted, style = Spark.note)
                        Outcome(one, organizer, work) { place.open = ShelfItem.Key(ResourceKind.DOC, it) }
                    }
                }
                if (state.operations.isNotEmpty()) item("kept") { Inset { Meta("只留最近30条。") } }
            }
            Record.REFUSALS -> Records(if (state.refusals.isEmpty()) "提过但还做不到的事会记在这里，只存在这台手机上。" else null) {
                items(state.refusals, { it.id }) { one ->
                    RecordRow(one.asked, shortDay(one.at) + if (one.count > 1) "，提过${one.count}次" else "") {
                        Text(one.reason, style = Spark.note)
                        val session = session
                        PlainLink("移除") { session.work { organizer.forgetRefusal(one.id) } }
                    }
                }
            }
            null -> {
                LazyColumn(Modifier.weight(1f).fillMaxWidth(), rows, PaddingValues(vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    items(state.messages, { it.id }) { message ->
                        Inset {
                            Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
                                val open = { id: String -> place.open = ShelfItem.Key(ResourceKind.DOC, id) }
                                if (message.turn != null) TurnView(message.turn!!, showsQuestion = false, open = open)
                                else if (message.text.isNotEmpty()) SelectionContainer { Text(message.text, fontWeight = if (message.isMine) FontWeight.SemiBold else FontWeight.Normal) }
                                message.cards.forEach { card -> CardView(card, state.operations.firstOrNull { it.id == card.operation }, organizer, work, open) }
                            }
                        }
                    }
                    item("status") {
                        Inset {
                            Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
                                if (state.messages.isEmpty()) {
                                    Text(ABOUT, color = Spark.colors.muted)
                                    if (text.isEmpty()) Column { EXAMPLES.forEach { example -> PlainButton(example) { text = example; organizer.draft = example } } }
                                }
                                if (state.isAsking) Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite }, Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                                    Box(Modifier.weight(1f)) { Working(state.status) }
                                    PlainButton("停止", run = organizer::stop)
                                }
                                state.problem?.let { Note(it) }
                            }
                        }
                    }
                }
                Column(Modifier.fillMaxWidth().background(Spark.colors.soft).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom)), horizontalAlignment = Alignment.CenterHorizontally) {
                    Column(Modifier.widthIn(max = 708.dp).padding(horizontal = 21.dp, vertical = 10.dp), Arrangement.spacedBy(4.dp)) {
                        Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.Bottom) {
                            Box(Modifier.weight(1f).clip(RoundedCornerShape(14.dp)).background(Spark.colors.paper)) {
                                Field(text, { text = it; organizer.draft = it }, "要求", hint = TITLE, lines = 4, locked = state.isAsking)
                            }
                            val canSend = !state.isAsking && text.isNotBlank()
                            PlainButton("发送", if (canSend) Spark.colors.accent else Spark.colors.muted) { if (canSend) episodes.withModel(place) { focus.clearFocus(); organizer.ask(organizer.draft) } }
                        }
                        Meta(if (model == null) "还没有选模型，发送前先选一个。" else "发给 $model，可能产生费用。")
                    }
                }
            }
        }
    }
    if (clearing) Question({ clearing = false }, { PlainButton("清空", Spark.colors.warm) { clearing = false; organizer.clear() } }, dismissButton = { PlainButton("取消") { clearing = false } },
                           title = { Text("清空这次对话？") }, text = { Text("已执行的操作不受影响，仍可在「最近操作」里撤销。") })
}

private const val TITLE = "提问，或交代一件事"
private const val ABOUT = "可以问资料库里的内容，也可以让 Spark 办事：加星标、放进稍后再读、改标签、折叠、改标题和来源、替换文字、收录网址、加订阅、整理节目、写复盘。\n\n" +
    "加星标、稍后再读、标签和折叠会直接做，一次超过${Organizer.MOST_DIRECT}篇时先问你。其他改动先给你看卡片，点了才做。做过的都在「操作记录」里，可以撤销。Spark 不会删除文章，也不会把内容分享出去。\n\n" +
    "每句话会问模型1到4次，提问再加2次。标题、来源、标签和用到的正文片段、划线、笔记会发给模型。"
private val EXAMPLES = listOf("把最近一周的播客放进稍后再读", "把标题里有「Newsletter」的文章折成一组", "整理最近3天的节目", "写一篇近7天的阅读复盘")

private fun moment(one: Organizer.Operation) = if (isToday(one.at)) timeText(one.at) else shortDay(one.at)

@Composable
private fun ColumnScope.Records(empty: String?, content: LazyListScope.() -> Unit) = LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally) {
    if (empty != null) item("empty") { Inset { Note(empty) } }
    content()
}

@Composable
private fun RecordRow(title: String, about: String, end: @Composable () -> Unit) = Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().padding(horizontal = 21.dp).padding(top = 13.dp), Arrangement.spacedBy(3.dp)) {
    Text(title, style = Spark.row, fontWeight = FontWeight.Medium)
    Meta(about)
    end()
    HorizontalDivider(color = Spark.colors.rule)
}

/** What was made of it, and the way back. */
@Composable
private fun Outcome(one: Organizer.Operation, organizer: Organizer, work: Episodes.State, open: (String) -> Unit) = Column {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Text(if (one.isUndone) "已撤销" else listOfNotNull(one.result, organizer.progress(one, work)).filter { it.isNotEmpty() }.joinToString("，"), Modifier.weight(1f), color = Spark.colors.muted, style = Spark.note)
        organizer.page(one, work)?.let { PlainButton("打开") { open(it) } }
        if (!one.isUndone) PlainButton(if (one.isUndoing) "正在撤销…" else "撤销", if (one.isUndoing) Spark.colors.muted else Spark.colors.accent) { if (!one.isUndoing) organizer.undo(one.id) }
    }
    if (one.remark.isNotEmpty()) Text(one.remark, Modifier.padding(bottom = 10.dp), Spark.colors.warm, style = Spark.note)
}

private const val FEW = 3
/** Nobody looks through more of them on a card. */
private const val MANY = 200

@Composable
private fun CardView(card: Organizer.Card, done: Organizer.Operation?, organizer: Organizer, work: Episodes.State, open: (String) -> Unit) = Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft).padding(horizontal = 16.dp).padding(top = 14.dp, bottom = 6.dp)) {
    val preview = card.preview
    if (preview == null) return@Column Text(card.problem.orEmpty(), Modifier.padding(bottom = 8.dp), Spark.colors.warm, style = Spark.note)
    var isWhole by rememberSaveable(card.id) { mutableStateOf(false) }
    Text(preview.title, Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold)
    Text(preview.words, Modifier.padding(top = 4.dp), Spark.colors.muted, style = Spark.note)
    if (!card.isDismissed) {
        val rows = preview.rows.take(if (isWhole) MANY else FEW)
        rows.forEach { row ->
            val opens = if (row.isArticle) Modifier.clickable(onClickLabel = "打开这一篇", role = Role.Button) { open(row.id) } else Modifier
            Column(Modifier.fillMaxWidth().then(opens).heightIn(min = 48.dp).padding(vertical = 7.dp), Arrangement.spacedBy(2.dp)) {
                Text(row.title, style = Spark.note, fontWeight = FontWeight.Medium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (row.about.isNotEmpty()) Meta(row.about)
                row.samples.forEach { SampleView(it) }
            }
        }
        val more = preview.rows.size - rows.size
        if (preview.rows.size > FEW) Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            PlainLink(if (isWhole) "收起" else "全部${preview.rows.size}篇") { isWhole = !isWhole }
            if (isWhole && more > 0) Meta("还有${more}篇没有列出")
        }
        preview.note?.takeIf { it.isNotEmpty() }?.let { Text(it, Modifier.padding(vertical = 6.dp), style = Spark.note) }
        preview.earlier?.takeIf { it.isNotEmpty() }?.let { Text("原来的读后感：$it", Modifier.padding(vertical = 6.dp), Spark.colors.muted, style = Spark.note, maxLines = 6, overflow = TextOverflow.Ellipsis) }
    }
    (card.problem ?: preview.blocked)?.let { Text(it, Modifier.padding(vertical = 8.dp), Spark.colors.warm, style = Spark.note) }
    when {
        done != null -> Outcome(done, organizer, work, open)
        card.operation != null -> Text("已做，撤销记录已经清理。", Modifier.padding(vertical = 10.dp), Spark.colors.muted, style = Spark.note)
        card.isRunning -> Box(Modifier.heightIn(min = 48.dp), Alignment.CenterStart) { Working("正在执行…") }
        !preview.canRun || preview.blocked != null -> Unit
        card.isDismissed -> Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) { Text("不做这条", color = Spark.colors.muted, style = Spark.note); PlainButton("还是要这条") { organizer.dismiss(card.id, false) } }
        else -> Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
            PlainButton(preview.button) { organizer.run(card.id) }
            PlainButton("不要", Spark.colors.muted) { organizer.dismiss(card.id) }
        }
    }
}

@Composable
private fun SampleView(sample: Organizer.Sample) = Text(buildAnnotatedString {
    append(sample.before)
    withStyle(SpanStyle(color = Spark.colors.muted, textDecoration = TextDecoration.LineThrough)) { append(sample.old) }
    if (sample.new.isNotEmpty()) { append(" "); withStyle(SpanStyle(color = Spark.colors.accent, fontWeight = FontWeight.SemiBold)) { append(sample.new) }; append(" ") }
    append(sample.after)
}, style = Spark.note, maxLines = 3, overflow = TextOverflow.Ellipsis)
