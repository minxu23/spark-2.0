package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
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
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.ArticleBlock.Kind
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.Discussion
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem

/** Questions about one article or about the whole library, as in Spark 1.0. */
@Composable
fun DiscussionScreen(discussion: Discussion, episodes: Episodes, place: Place, covered: Boolean, close: () -> Unit) {
    val state by discussion.state.collectAsStateWithLifecycle()
    val model = episodes.assistant.state.collectAsStateWithLifecycle().value.choice?.model
    val isLibrary = discussion.article == null
    var clearing by rememberSaveable { mutableStateOf(false) }
    // The field belongs to this page, and the words to the conversation. They are taken back only when they were answered.
    val mine = remember(place, discussion) { place.rows(discussion) }
    var text by remember(discussion) { mutableStateOf(discussion.draft) }
    val focus = LocalFocusManager.current
    val rows = mine.list
    LaunchedEffect(discussion) { discussion.load() }
    // What a screen reader says when an answer or a problem has come.
    var heard by remember(discussion) { mutableStateOf("") }
    LaunchedEffect(state.turns.size, state.asking, state.problem, state.kept) {
        text = discussion.draft
        val count = state.turns.size
        // The answers are read from their file first.
        mine.left?.let { (all, row, offset) ->
            if (count < all) return@LaunchedEffect
            mine.left = null
            rows.scrollToItem(row, offset)
            mine.seen = count
        }
        val seen = mine.seen
        val tells = state.isBusy || state.problem != null || state.status.isNotEmpty()
        val told = Triple(state.isBusy, state.problem, state.status.isNotEmpty())
        // A new answer is read from its beginning. Everything else is told below the last one. Whoever comes back finds the same place.
        if (count > 0 && (seen < 0 && !tells || seen in 0 until count)) rows.scrollToItem(count - 1)
        else if (tells && told != mine.told) rows.animateScrollToItem(count)
        if (seen in 0 until count && mine.told?.first == true) heard = "回答写好了"
        state.problem?.let { heard = it }
        if (state.isBusy) heard = ""
        mine.seen = count
        mine.told = told
    }
    fun send() {
        focus.clearFocus()
        discussion.ask(discussion.draft)
    }
    BackHandler(!covered, close)
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal + WindowInsetsSides.Top)), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.widthIn(max = 708.dp).fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 9.dp), Arrangement.spacedBy(6.dp), Alignment.CenterVertically) {
            BackButton(close)
            Text(if (!isLibrary) "追问" else discussion.tag?.let { "讨论：$it" } ?: "讨论", Modifier.weight(1f).semantics {
                heading()
                liveRegion = LiveRegionMode.Polite
                if (heard.isNotEmpty()) stateDescription = heard
            }, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (state.turns.isNotEmpty()) {
                PlainButton(if (isLibrary) "存成复盘" else "存进本文", if (state.canKeep) Spark.colors.accent else Spark.colors.muted) { if (state.canKeep) discussion.keep() }
                IconButton({ clearing = true }, Modifier.size(48.dp), enabled = !state.isBusy) { Icon(painterResource(R.drawable.refresh), "重新开始", tint = if (state.isBusy) Spark.colors.muted else Spark.colors.accent) }
            }
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth(), rows, PaddingValues(vertical = 12.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            itemsIndexed(state.turns, { _, turn -> turn.id }) { _, turn -> Inset { TurnView(turn) { place.review = ShelfItem.Key(ResourceKind.DOC, it) } } }
            item("status") {
                Inset {
                    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
                        val asking = state.asking
                        if (state.turns.isEmpty() && asking == null) Text(if (!isLibrary) ARTICLE else discussion.tag?.let { LIBRARY.replaceFirst("在资料库里", "只在主题「$it」的文章里") } ?: LIBRARY, color = Spark.colors.muted)
                        if (asking != null) Text(asking, fontWeight = FontWeight.Medium)
                        if (state.status.isNotEmpty()) Row(Modifier.semantics { liveRegion = LiveRegionMode.Polite }, Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
                            Box(Modifier.weight(1f)) { if (asking != null) Working(state.status) else Text(state.status, color = Spark.colors.muted) }
                            if (asking != null) PlainButton("停止", run = discussion::stop)
                            state.report?.let { report -> PlainButton("打开") { place.review = ShelfItem.Key(ResourceKind.DOC, report) } }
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
                        Field(text, { text = it; discussion.draft = it }, "问题", hint = "输入问题", lines = 4, locked = state.isBusy)
                    }
                    val canSend = !state.isBusy && text.isNotBlank()
                    PlainButton("发送", if (canSend) Spark.colors.accent else Spark.colors.muted) { if (canSend) episodes.withModel(place) { send() } }
                }
                Meta(if (model == null) "还没有选模型，发送前先选一个。" else "${SparkText.spaced("发给", model)}，可能产生费用。")
            }
        }
    }
    if (clearing) (state.turns.size - state.kept).let { left ->
        Question({ clearing = false }, { PlainButton("清空", Spark.colors.warm) { clearing = false; discussion.clear() } },
                    dismissButton = { PlainButton("取消") { clearing = false } }, title = { Text("清空这次对话？") }, text = { Text(if (left > 0) "有${left}组问答还没有存，清空后找不回来。" else "存过的内容不受影响。") })
    }
}

private const val LIBRARY = "在资料库里找相关的内容，再回答。回答里的 [编号] 对应下面列出的出处，点出处打开原文。每个问题会问两次模型：先定检索词，再根据找到的内容回答，最多用${Discussion.MOST_TEXTS}篇的片段；问「有哪些」时，最多用${Discussion.MOST_TITLES}篇的标题、来源和一句摘要。片段里可能有你的划线和笔记，之前的问答也可能带上。对话只存在这台设备上。"
private const val ARTICLE = "根据这一篇的内容回答。每个问题都会把正文发给模型，也可能带上之前的问答；对复盘追问时，还会带上它用到的原文。对话只存在这台设备上，点「存进本文」才写到文章末尾。"

@Composable
internal fun TurnView(turn: Discussion.Turn, showsQuestion: Boolean = true, open: (String) -> Unit) = Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
    if (showsQuestion) SelectionContainer { Text(turn.question, Modifier.semantics { heading() }, fontWeight = FontWeight.Medium) }
    PlainArticle(turn.answer)
    if (turn.remark.isNotEmpty()) Meta(turn.remark)
    if (turn.sources.isNotEmpty()) Column {
        Text("出处", color = Spark.colors.muted, style = Spark.meta, fontWeight = FontWeight.Medium)
        turn.sources.forEach { source ->
            Row(Modifier.fillMaxWidth().clickable(onClickLabel = "打开这一篇", role = Role.Button) { open(source.id) }.heightIn(min = 48.dp).padding(vertical = 6.dp), Arrangement.spacedBy(10.dp)) {
                Text("[${source.number}]", Modifier.alignByBaseline(), color = Spark.colors.muted)
                Column(Modifier.alignByBaseline(), Arrangement.spacedBy(3.dp)) { Text(source.title); Meta(source.about) }
            }
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

/** A text that is no article of the person, so nothing in it can be marked, and no picture is loaded. */
@Composable
fun PlainArticle(text: String, body: TextStyle = Spark.body) {
    val blocks = remember(text) { ArticleBlock.parse(text) }
    SelectionContainer { Column(verticalArrangement = Arrangement.spacedBy(10.dp)) { blocks.forEach { AnswerBlock(it.kind, body) } } }
}

@Composable
private fun AnswerBlock(kind: Kind, body: TextStyle) {
    when (kind) {
        is Kind.Heading -> Styled(kind.text, Modifier.padding(top = 6.dp), Spark.body.copy(fontWeight = FontWeight.Medium))
        is Kind.Paragraph -> Styled(kind.text, style = body)
        is Kind.Item -> Row(Modifier.padding(start = 18.dp * kind.depth), Arrangement.spacedBy(8.dp)) {
            Text(kind.marker, color = Spark.colors.muted)
            Styled(kind.text, style = body)
        }
        is Kind.Quote -> Row(Modifier.height(IntrinsicSize.Min), Arrangement.spacedBy(12.dp)) {
            Box(Modifier.width(2.dp).fillMaxHeight().background(Spark.colors.rule))
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) { kind.blocks.forEach { AnswerBlock(it.kind, body) } }
        }
        is Kind.Code -> Code(kind.text)
        is Kind.Formula -> Code(kind.text)
        is Kind.Table -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            kind.rows.forEach { row -> Styled(row.withIndex().joinToString("；") { (place, cell) -> kind.header.getOrNull(place)?.ifEmpty { null }?.let { "$it：" }.orEmpty() + cell }) }
        }
        is Kind.Image -> Styled(kind.alt)
        Kind.Rule -> HorizontalDivider(color = Spark.colors.rule)
        is Kind.Footnote -> Styled(kind.label + " " + kind.text, style = Spark.meta)
    }
}

@Composable
private fun Code(text: String) = Box(Modifier.clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).horizontalScroll(rememberScrollState()).padding(12.dp)) {
    Text(text, style = Spark.meta, fontFamily = FontFamily.Monospace)
}

@Composable
private fun Styled(source: String, modifier: Modifier = Modifier, style: TextStyle = Spark.body) = Text(remember(source) { styled(ArticleText.inline(source)) }, modifier, style = style)

private fun styled(text: ArticleText): AnnotatedString = buildAnnotatedString {
    append(text.text)
    for (span in text.spans) addStyle(when (span.style) {
        ArticleText.Style.BOLD -> SpanStyle(fontWeight = FontWeight.SemiBold, fontFamily = FontFamily.SansSerif)
        ArticleText.Style.ITALIC -> SpanStyle(fontStyle = FontStyle.Italic)
        ArticleText.Style.STRIKE -> SpanStyle(textDecoration = TextDecoration.LineThrough)
        ArticleText.Style.CODE, ArticleText.Style.FORMULA -> SpanStyle(fontFamily = FontFamily.Monospace)
        // An address that a model wrote may lead anywhere, so it can only be read.
        ArticleText.Style.HIGHLIGHT, ArticleText.Style.LINK, ArticleText.Style.FOOTNOTE -> SpanStyle()
    }, span.start, span.end)
}
