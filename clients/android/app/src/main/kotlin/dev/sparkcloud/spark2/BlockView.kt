package dev.sparkcloud.spark2

import android.graphics.Bitmap
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onLongClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.ArticleBlock.Kind
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ReadingRow
import dev.sparkcloud.spark2.core.Unused
import dev.sparkcloud.spark2.core.ReadingStyle
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The reading style with everything that decides how a text is drawn. */
@Immutable
data class ReadingLook(val style: ReadingStyle = ReadingStyle(), val tablet: Boolean = false) {
    val size get() = style.size.toFloat()
    /** Between two paragraphs, in the measure of the letters. */
    val gap get() = size * 1.2f * style.paragraphGap.toFloat()
    val body get() = Look(size, style.line.toFloat(), style.body, justified = style.justified)
    val cell get() = body.copy(size = size * 0.9f, line = maxOf(1.25f, body.line * 0.82f), justified = false)
    val small get() = body.copy(size = size * 0.8f, line = maxOf(1.25f, body.line * 0.85f), tone = Look.Tone.MUTED, justified = false)

    fun heading(level: Int) = Look((if (level <= 2) size else size * 0.94f) * style.headings.scale.toFloat(),
        1.44f, style.heading, bold = true, tone = if (style.tinted) Look.Tone.ACCENT else Look.Tone.INK, isHeading = true)

    val titleSize get() = size * (if (tablet) 1.8f else 5f / 3f) * style.headings.scale.toFloat()

    @Composable
    fun titleStyle(): androidx.compose.ui.text.TextStyle {
        val fonts = (LocalContext.current.applicationContext as SparkApp).appearance.fonts
        val face = fonts.typeface(style.heading)
        val system = style.heading == ReadingStyle.SYSTEM || face == android.graphics.Typeface.DEFAULT
        return Spark.article.copy(
            color = if (style.tinted) Spark.colors.accent else Spark.colors.ink,
            fontSize = titleSize.sp, lineHeight = (titleSize * 1.43f).sp,
            fontFamily = if (system) FontFamily.SansSerif else FontFamily(face),
            fontWeight = if (system) androidx.compose.ui.text.font.FontWeight.Medium else androidx.compose.ui.text.font.FontWeight.Normal)
    }
}

// Words that are no article keep the type of the system.
val LocalReadingLook = staticCompositionLocalOf { ReadingLook(ReadingStyle(body = ReadingStyle.SYSTEM)) }

/** Letters grow with the size that the person chose in the system, and the room between them follows. */
@Composable
private fun Float.room(): Dp = with(LocalDensity.current) { sp.toDp() }

/**
 * One block of an article. [path] leads to it, for the highlights. [last]: nothing follows inside the quote,
 * whose own gap comes next.
 */
@Composable
fun BlockView(block: ArticleBlock, path: List<Int>, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch, quoted: Boolean = false, last: Boolean = false) {
    val look = LocalReadingLook.current
    val gap = look.gap.room()
    val below = if (last) 0.dp else gap

    @Composable
    fun words(source: String, at: List<Int>, modifier: Modifier = Modifier, look: Look, indent: Float = 0f, marker: String? = null) {
        val text = remember(source) { ArticleText.inline(source) }
        val marks = remember(state.record.highlights, state.spots, state.section, at) { state.marks(at) }
        val tone = if (quoted && look.tone == Look.Tone.INK) Look.Tone.MUTED else look.tone
        SelectableText(remember(text, marks, look, tone, indent, marker) { listOf(TextPiece(at, text, marks, look.copy(tone = tone), indent = indent, marker = marker)) }, page.canNote && !state.isGlance, touch.words, modifier)
    }

    when (val kind = block.kind) {
        is Kind.Heading -> {
            val back by page.reportReturn.collectAsStateWithLifecycle()
            Column {
                back?.takeIf { it.section == state.section && path == listOf(it.chapter) }?.let { target ->
                    PlainButton("返回阅读地图") { page.reopenReport(target) }
                }
                words(kind.text, path, Modifier.padding(top = gap * if (kind.level <= 2) 1.2f else 0.9f, bottom = gap * 0.4f), look.heading(kind.level))
            }
        }
        is Kind.Paragraph -> {
            val formula = remember(kind.text) { ArticleText.wholeFormula(kind.text) }
            if (formula != null) FormulaView(formula, Modifier.padding(bottom = below)) else words(kind.text, path, Modifier.padding(bottom = below), look.body)
        }
        is Kind.Item -> words(kind.text, path, Modifier.padding(bottom = below * 0.6f), look.body, look.size * 1.2f * kind.depth, kind.marker)
        is Kind.Quote -> {
            val line = Spark.colors.rule
            Column(Modifier.padding(bottom = below).drawBehind { drawRect(line, size = size.copy(width = 2.dp.toPx())) }.padding(start = 14.dp)) {
                kind.blocks.forEachIndexed { index, inner -> BlockView(inner, path + index, page, state, touch, quoted = true, last = index == kind.blocks.lastIndex) }
            }
        }
        is Kind.Code -> Box(Modifier.padding(bottom = below).fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.side)
                                .horizontalScroll(rememberScrollState()).padding(12.dp)) {
            SelectionContainer { Text(kind.text, fontFamily = FontFamily.Monospace, fontSize = (look.size * 0.8f).sp, lineHeight = (look.size * 1.16f).sp, softWrap = false) }
        }
        // A row becomes a card, because the cells of a report are often whole paragraphs.
        is Kind.Table -> {
            val chapters = state.reportChapters(path, kind)
            val opened by page.openedReport.collectAsStateWithLifecycle()
            val preview = opened == (state.section to path.first())
            if (chapters.isNotEmpty()) {
                PlainButton(if (preview) "查看原表与划线" else "阅读地图") {
                    page.showReport(state.section, path.single(), !preview)
                }
            }
            if (preview && chapters.isNotEmpty()) {
                Column(Modifier.padding(bottom = below), Arrangement.spacedBy(6.dp)) {
                    kind.rows.forEachIndexed { i, row ->
                        val label = ArticleText.plain(row[0]) + "  " + ArticleText.plain(row[1])
                        val destination = chapters[i]
                        if (destination == null) Text(label, style = Spark.row)
                        else PlainButton(label) { page.goFromReport(state.section, path.single(), destination) }
                        Meta(ArticleText.plain(row[2]))
                    }
                }
            } else Column(Modifier.padding(bottom = below).fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Spark.colors.side).padding(horizontal = 16.dp)) {
                kind.rows.forEachIndexed { index, row ->
                    if (index > 0) HorizontalDivider(color = Spark.colors.rule)
                    Column(Modifier.fillMaxWidth().padding(vertical = 15.dp), Arrangement.spacedBy(11.dp)) {
                        row.forEachIndexed { column, cell ->
                            if (cell.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                                kind.header.getOrNull(column)?.takeIf { it.isNotEmpty() }?.let { Meta(ArticleText.plain(it)) }
                                words(cell, path + index + column, look = look.cell.copy(bold = column == 0))
                            }
                        }
                    }
                }
            }
        }
        is Kind.Image -> {
            var menu by remember(kind.source) { mutableStateOf(false) }
            val hold: (() -> Unit)? = if (touch.allowPictureRemoval && page.canRemovePictures && !state.isGlance) ({ menu = true }) else null
            Box(Modifier.padding(bottom = below).fillMaxWidth(), Alignment.Center) {
                PictureView(kind, page, state, touch, hold)
                if (menu) {
                    val session = (LocalContext.current.applicationContext as SparkApp).session
                    DropdownMenu(true, { menu = false }, containerColor = Spark.colors.bar) {
                        DropdownMenuItem({ Text("删除这张图片", color = Spark.colors.grave) }, {
                            menu = false
                            session.work { page.removePicture(kind.source) }
                        })
                    }
                }
            }
        }
        is Kind.Formula -> FormulaView(kind.text, Modifier.padding(bottom = below))
        is Kind.Footnote -> Row(Modifier.padding(bottom = below * 0.6f), Arrangement.spacedBy(8.dp)) {
            Text(kind.label, color = Spark.colors.accent, fontSize = look.small.size.sp, lineHeight = (look.small.size * look.small.line).sp)
            words(kind.text, path, look = look.small)
        }
        Kind.Rule -> HorizontalDivider(Modifier.padding(vertical = gap), color = Spark.colors.rule)
    }
}

/** What the blocks of one page can ask for. */
class BlockTouch(val words: TextTouch, val openLink: (String) -> Unit, val openFile: (String) -> Unit, val allowPictureRemoval: Boolean = false)

/** Paragraphs, items and quotes in one view, where a selection can go over several of them. */
@Composable
fun RunView(pieces: List<ReadingRow.Piece>, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch, tops: (Tops?) -> Unit) {
    val look = LocalReadingLook.current
    val texts = remember(pieces) { pieces.map { ArticleText.inline(it.text) } }
    val shown = remember(pieces, state.record.highlights, state.spots, state.section, look) {
        pieces.mapIndexed { index, piece ->
            val style = piece.style
            val marks = state.marks(piece.path)
            when (style) {
                ReadingRow.Style.Body -> TextPiece(piece.path, texts[index], marks, look.body, gap = look.gap)
                ReadingRow.Style.Quote -> TextPiece(piece.path, texts[index], marks, look.body.copy(tone = Look.Tone.MUTED), gap = look.gap, indent = 14f, quote = piece.block)
                is ReadingRow.Style.Item -> TextPiece(piece.path, texts[index], marks, look.body, gap = look.gap * 0.6f, indent = look.size * 1.2f * style.depth, marker = style.marker)
            }
        }
    }
    SelectableText(shown, page.canNote && !state.isGlance, touch.words, Modifier.padding(bottom = shown.last().gap.room()), tops)
}

/** A part of a paragraph that is too long to be shown in one piece. */
@Composable
fun PartView(part: ReaderPage.Part, path: List<Int>, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch, tops: (Tops?) -> Unit = {}) {
    val look = LocalReadingLook.current
    val shown = remember(state.record.highlights, state.spots, state.section, path, part, look) { listOf(TextPiece(path, part.text, state.marks(path, part), look.body, from = part.start)) }
    // The room that a line has above the next one.
    SelectableText(shown, page.canNote && !state.isGlance, touch.words, Modifier.padding(bottom = (if (part.isLast) look.gap else look.size * 0.68f).room()), tops)
}

/** A formula on lines of its own. One that is wider than the page moves sideways. */
@Composable
fun FormulaView(source: String, modifier: Modifier) {
    val formulas = (LocalContext.current.applicationContext as SparkApp).formulas
    val size = LocalReadingLook.current.size
    val density = LocalDensity.current
    formulas.version
    val drawn = formulas.drawing(source, true, with(density) { size.sp.toPx() }, Spark.colors.ink.toArgb())
    BoxWithConstraints(modifier.fillMaxWidth()) {
        Box(Modifier.horizontalScroll(rememberScrollState()).widthIn(min = maxWidth), Alignment.Center) {
            if (drawn != null) with(density) { Image(drawn.image.asImageBitmap(), SparkText.spaced("公式", source), Modifier.size(drawn.image.width.toDp(), drawn.image.height.toDp())) }
            else SelectionContainer { Text(source, fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, fontSize = (size * 0.95f).sp, lineHeight = (size * 1.5f).sp, softWrap = false) }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun PictureView(image: Kind.Image, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch, hold: (() -> Unit)?) {
    val placeholder = if (hold == null) Modifier else Modifier.pointerInput(hold) { detectTapGestures(onLongPress = { hold() }) }
        .semantics { onLongClick("更多操作") { hold(); true } }
    val address = ArticleBlock.webAddress(image.source)
    if (address != null) {
        // Loading it here would tell another site what is being read.
        val label = image.alt.ifEmpty { ArticleBlock.host(address) ?: "外部图片" }
        val clipper = page.host.clipper?.takeIf { page.item.kind == ResourceKind.DOC } ?: return PlainButton("图片：$label（在浏览器打开）") { touch.openLink(address) }
        val states by clipper.states.collectAsStateWithLifecycle()
        val scope = rememberCoroutineScope()
        val isFetching = states[page.item.id]?.fetching == true
        return Box(placeholder) {
            Panel {
                Text("图片没有存下" + if (image.alt.isEmpty()) "" else "：${image.alt}")
                FlowRow(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
                    PlainButton(if (isFetching) "正在下载…" else "下载图片") { if (!isFetching) scope.launch { clipper.fetchPictures(page.item.id); page.open() } }
                    PlainButton("在浏览器打开") { touch.openLink(address) }
                }
            }
        }
    }
    val name = ArticleBlock.attachment(image.source)
    val data = name?.let(state.files::get)
    // Known before the picture is open, so that the text below does not move.
    val size = remember(data) { data?.let(Pictures::size) }
    var picture by remember(data) { mutableStateOf<Bitmap?>(null) }
    var damaged by remember(data) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(data) {
        if (data == null) return@LaunchedEffect
        if (size != null) picture = withContext(Dispatchers.Default) { Pictures.shown(data) }
        damaged = picture == null
    }
    val shown = picture
    when {
        size != null && !damaged -> Box(
            Modifier.widthIn(max = maxOf(1, size.first / 3).dp).fillMaxWidth().aspectRatio(size.first.toFloat() / size.second).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)
                .combinedClickable(onClickLabel = "看大图", role = Role.Image, onLongClickLabel = "更多操作", onLongClick = hold) { touch.openFile(name!!) }) {
            if (shown != null) Image(shown.asImageBitmap(), image.alt.ifEmpty { "图片" }, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        }
        state.pictures == ReaderPage.Pictures.FAILED -> Box(placeholder) { Note("图片没有取到。", "重试") { scope.launch { page.loadPictures() } } }
        // An attachment that is no picture opens in the app for it.
        damaged && name != null && data != null && !Unused.isPicture(name) -> PlainButton("附件：${image.alt.ifEmpty { name }}") { touch.openFile(name) }
        damaged || state.pictures == ReaderPage.Pictures.READY && data == null ->
            Box(placeholder) { Note("这张图片缺失或已损坏" + if (image.alt.isEmpty()) "。" else "：${image.alt}") }
        else -> Box(placeholder.fillMaxWidth().height(160.dp).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)
                        .semantics { contentDescription = "正在读取图片" }, Alignment.Center) { CircularProgressIndicator() }
    }
}


