package dev.sparkcloud.spark2

import android.graphics.Bitmap
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.ArticleBlock.Kind
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 19 points with a line height of 1.88, as in the visual guide. */
private val reading = TextStyle(fontSize = 19.sp, lineHeight = 35.7.sp, letterSpacing = 0.sp)
private val gap = 23.dp

/**
 * One block of an article. [path] leads to it, for the highlights. [last]: nothing follows inside the quote,
 * whose own gap comes next.
 */
@Composable
fun BlockView(block: ArticleBlock, path: List<Int>, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch, quoted: Boolean = false, last: Boolean = false) {
    val below = if (last) 0.dp else gap

    @Composable
    fun words(source: String, at: List<Int>, modifier: Modifier = Modifier, look: Look = Look(), isHeading: Boolean = false) {
        val text = remember(source) { ArticleText.inline(source) }
        val marks = remember(state.record.highlights, state.spots, state.section, at) { state.marks(at) }
        SelectableText(text, look.copy(muted = look.muted || quoted), marks, page.canNote, touch.at(at, 0), modifier, isHeading)
    }

    when (val kind = block.kind) {
        is Kind.Heading -> words(
            kind.text, path, Modifier.padding(top = if (kind.level <= 2) 28.dp else 21.dp, bottom = 9.dp),
            Look(if (kind.level <= 2) 23f else 20.5f, 31f, bold = true), isHeading = true)
        is Kind.Paragraph -> {
            val formula = remember(kind.text) { ArticleText.wholeFormula(kind.text) }
            if (formula != null) FormulaView(formula, Modifier.padding(bottom = below)) else words(kind.text, path, Modifier.padding(bottom = below))
        }
        is Kind.Item -> Row(Modifier.padding(start = 23.dp * kind.depth, bottom = below * 0.6f), Arrangement.spacedBy(8.dp)) {
            // Latin letters alone stand a little higher than a line with Chinese ones.
            Text(kind.marker, Modifier.padding(top = 4.dp), color = Spark.colors.muted, style = reading)
            words(kind.text, path)
        }
        is Kind.Quote -> {
            val line = Spark.colors.rule
            Column(Modifier.padding(bottom = below).drawBehind { drawRect(line, size = size.copy(width = 2.dp.toPx())) }.padding(start = 14.dp)) {
                kind.blocks.forEachIndexed { index, inner -> BlockView(inner, path + index, page, state, touch, quoted = true, last = index == kind.blocks.lastIndex) }
            }
        }
        is Kind.Code -> Box(Modifier.padding(bottom = below).fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.side)
                                .horizontalScroll(rememberScrollState()).padding(12.dp)) {
            SelectionContainer { Text(kind.text, fontFamily = FontFamily.Monospace, fontSize = 15.sp, lineHeight = 22.sp, softWrap = false) }
        }
        // A row becomes a card, because the cells of a report are often whole paragraphs.
        is Kind.Table -> Column(Modifier.padding(bottom = below).fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Spark.colors.side).padding(horizontal = 16.dp)) {
            kind.rows.forEachIndexed { index, row ->
                if (index > 0) HorizontalDivider(color = Spark.colors.rule)
                Column(Modifier.fillMaxWidth().padding(vertical = 15.dp), Arrangement.spacedBy(11.dp)) {
                    row.forEachIndexed { column, cell ->
                        if (cell.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            kind.header.getOrNull(column)?.takeIf { it.isNotEmpty() }?.let { Meta(ArticleText.plain(it)) }
                            words(cell, path + index + column, look = Look(17f, 26f, bold = column == 0))
                        }
                    }
                }
            }
        }
        is Kind.Image -> Box(Modifier.padding(bottom = below).fillMaxWidth(), Alignment.Center) { PictureView(kind, page, state, touch) }
        is Kind.Formula -> FormulaView(kind.text, Modifier.padding(bottom = below))
        is Kind.Footnote -> Row(Modifier.padding(bottom = below * 0.6f), Arrangement.spacedBy(8.dp)) {
            Text(kind.label, color = Spark.colors.accent, fontSize = 15.sp, lineHeight = 24.sp)
            words(kind.text, path, look = Look(15f, 24f, muted = true))
        }
        Kind.Rule -> HorizontalDivider(Modifier.padding(vertical = gap), color = Spark.colors.rule)
    }
}

/** What the blocks of one page can ask for. */
class BlockTouch(val at: (path: List<Int>, from: Int) -> TextTouch, val openLink: (String) -> Unit, val openFile: (String, ByteArray) -> Unit)

/** A part of a paragraph that is too long to be shown in one piece. */
@Composable
fun PartView(part: ReaderPage.Part, path: List<Int>, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch) {
    val marks = remember(state.record.highlights, state.spots, state.section, path, part) { state.marks(path, part) }
    // The room that a line has above the next one.
    SelectableText(part.text, Look(), marks, page.canNote, touch.at(path, part.start), Modifier.padding(bottom = if (part.isLast) gap else 13.dp))
}

/** The source of a formula, until this app can draw it. */
@Composable
private fun FormulaView(source: String, modifier: Modifier) =
    Box(modifier.fillMaxWidth().horizontalScroll(rememberScrollState())) {
        SelectionContainer { Text(source, fontFamily = FontFamily.Serif, fontStyle = FontStyle.Italic, fontSize = 18.sp, lineHeight = 28.sp, softWrap = false) }
    }

@Composable
private fun PictureView(image: Kind.Image, page: ReaderPage, state: ReaderPage.State, touch: BlockTouch) {
    val address = ArticleBlock.webAddress(image.source)
    if (address != null) {
        // Loading it here would tell another site what is being read.
        val label = image.alt.ifEmpty { ArticleBlock.host(address) ?: "外部图片" }
        return PlainButton("图片：$label（在浏览器打开）") { touch.openLink(address) }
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
            Modifier.widthIn(max = maxOf(1, size.first / 3).dp).fillMaxWidth().aspectRatio(size.first.toFloat() / size.second).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)) {
            if (shown != null) Image(shown.asImageBitmap(), image.alt.ifEmpty { "图片" }, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
        }
        state.pictures == ReaderPage.Pictures.FAILED -> Note("图片没有取到。", "重试") { scope.launch { page.loadPictures() } }
        // An attachment that is no picture opens in the app for it.
        damaged && name != null && data != null && !looksLikePicture(name) -> PlainButton("附件：${image.alt.ifEmpty { name }}") { touch.openFile(name, data) }
        damaged || state.pictures == ReaderPage.Pictures.READY && data == null ->
            Note("这张图片缺失或已损坏" + if (image.alt.isEmpty()) "。" else "：${image.alt}")
        else -> Box(Modifier.fillMaxWidth().height(160.dp).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)
                        .semantics { contentDescription = "正在读取图片" }, Alignment.Center) { CircularProgressIndicator() }
    }
}

private fun looksLikePicture(name: String) = name.substringAfterLast('.', "").lowercase() in listOf("jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "bmp", "svg")
