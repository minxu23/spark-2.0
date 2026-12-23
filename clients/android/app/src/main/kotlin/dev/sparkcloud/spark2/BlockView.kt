package dev.sparkcloud.spark2

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.os.Build
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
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
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.ArticleBlock.Kind
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import java.nio.ByteBuffer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 19 points with a line height of 1.88, as in the visual guide. */
private val reading = TextStyle(fontSize = 19.sp, lineHeight = 35.7.sp, letterSpacing = 0.sp)
private val gap = 23.dp

/** One block of an article. [last]: nothing follows inside the quote, whose own gap comes next. */
@Composable
fun BlockView(block: ArticleBlock, page: ReaderPage, state: ReaderPage.State, quoted: Boolean = false, last: Boolean = false) {
    val below = if (last) 0.dp else gap
    when (val kind = block.kind) {
        is Kind.Heading -> Words(
            kind.text, Modifier.padding(top = if (kind.level <= 2) 28.dp else 21.dp, bottom = 9.dp).semantics { heading() },
            reading.copy(fontSize = if (kind.level <= 2) 23.sp else 20.5.sp, lineHeight = 31.sp, fontWeight = FontWeight.SemiBold), quoted)
        is Kind.Paragraph -> Words(kind.text, Modifier.padding(bottom = below), quoted = quoted)
        is Kind.Item -> Row(Modifier.padding(start = 23.dp * kind.depth, bottom = below * 0.6f).semantics(mergeDescendants = true) {},
                            Arrangement.spacedBy(8.dp)) {
            Text(kind.marker, Modifier.alignByBaseline(), Spark.colors.muted, style = reading)
            Words(kind.text, Modifier.alignByBaseline(), quoted = quoted)
        }
        is Kind.Quote -> {
            val line = Spark.colors.rule
            Column(Modifier.padding(bottom = below).drawBehind { drawRect(line, size = size.copy(width = 2.dp.toPx())) }.padding(start = 14.dp)) {
                kind.blocks.forEachIndexed { index, inner -> BlockView(inner, page, state, quoted = true, last = index == kind.blocks.lastIndex) }
            }
        }
        is Kind.Code -> Box(Modifier.padding(bottom = below).fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.side)
                                .horizontalScroll(rememberScrollState()).padding(12.dp)) {
            SelectionContainer { Text(kind.text, fontFamily = FontFamily.Monospace, fontSize = 15.sp, lineHeight = 22.sp, softWrap = false) }
        }
        is Kind.Table -> TableView(kind, Modifier.padding(bottom = below))
        is Kind.Image -> Box(Modifier.padding(bottom = below).fillMaxWidth(), Alignment.Center) { PictureView(kind, page, state) }
        Kind.Rule -> HorizontalDivider(Modifier.padding(vertical = gap), color = Spark.colors.rule)
    }
}

@Composable
private fun Words(text: String, modifier: Modifier = Modifier, style: TextStyle = reading, quoted: Boolean = false) =
    SelectionContainer(modifier) { Text(styled(text), Modifier.fillMaxWidth(), if (quoted) Spark.colors.muted else Spark.colors.ink, style = style) }

@Composable
private fun styled(source: String): AnnotatedString {
    val colors = Spark.colors
    return remember(source, colors) {
        val found = ArticleText.inline(source)
        buildAnnotatedString {
            append(found.text)
            found.spans.forEach { span ->
                val style = when (span.style) {
                    ArticleText.Style.BOLD -> SpanStyle(fontWeight = FontWeight.Bold)
                    ArticleText.Style.ITALIC -> SpanStyle(fontStyle = FontStyle.Italic)
                    ArticleText.Style.STRIKE -> SpanStyle(textDecoration = TextDecoration.LineThrough)
                    ArticleText.Style.CODE -> SpanStyle(fontFamily = FontFamily.Monospace, background = colors.side)
                    ArticleText.Style.HIGHLIGHT -> SpanStyle(background = colors.mark)
                    ArticleText.Style.LINK -> SpanStyle(color = colors.accent)
                }
                val address = span.address
                if (address == null) addStyle(style, span.start, span.end)
                else addLink(LinkAnnotation.Url(address, TextLinkStyles(style)), span.start, span.end)
            }
        }
    }
}

/** A row becomes a card, because the cells of a report are often whole paragraphs. */
@Composable
private fun TableView(table: Kind.Table, modifier: Modifier) =
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Spark.colors.side).padding(horizontal = 16.dp)) {
        table.rows.forEachIndexed { index, row ->
            if (index > 0) HorizontalDivider(color = Spark.colors.rule)
            SelectionContainer {
                Column(Modifier.fillMaxWidth().padding(vertical = 15.dp), Arrangement.spacedBy(11.dp)) {
                    row.forEachIndexed { column, cell ->
                        if (cell.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
                            table.header.getOrNull(column)?.takeIf { it.isNotEmpty() }?.let { Text(styled(it), color = Spark.colors.muted, style = Spark.meta) }
                            Text(styled(cell), fontSize = 17.sp, lineHeight = 26.sp, fontWeight = if (column == 0) FontWeight.SemiBold else null)
                        }
                    }
                }
            }
        }
    }

@Composable
private fun PictureView(image: Kind.Image, page: ReaderPage, state: ReaderPage.State) {
    val address = ArticleBlock.webAddress(image.source)
    if (address != null) {
        // Loading it here would tell another site what is being read.
        val label = image.alt.ifEmpty { ArticleBlock.host(address) ?: "外部图片" }
        return Text(buildAnnotatedString {
            withLink(LinkAnnotation.Url(address, TextLinkStyles(SpanStyle(color = Spark.colors.accent)))) { append("图片：$label（在浏览器打开）") }
        }, Modifier.heightIn(min = 48.dp))
    }
    val data = ArticleBlock.attachment(image.source)?.let(state.files::get)
    var picture by remember(data) { mutableStateOf<Bitmap?>(null) }
    var damaged by remember(data) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(data) {
        if (data == null) return@LaunchedEffect
        picture = withContext(Dispatchers.Default) { decoded(data) }
        damaged = picture == null
    }
    val shown = picture
    when {
        shown != null -> Image(
            shown.asImageBitmap(), image.alt.ifEmpty { "图片" },
            Modifier.widthIn(max = maxOf(1, shown.width / 3).dp).fillMaxWidth().clip(RoundedCornerShape(6.dp)), contentScale = ContentScale.FillWidth)
        state.pictures == ReaderPage.Pictures.FAILED -> Note("图片没有取到。", "重试") { scope.launch { page.loadPictures() } }
        damaged || state.pictures == ReaderPage.Pictures.READY && data == null ->
            Note("这张图片缺失或已损坏" + if (image.alt.isEmpty()) "。" else "：${image.alt}")
        else -> Box(Modifier.fillMaxWidth().height(160.dp).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)
                        .semantics { contentDescription = "正在读取图片" }, Alignment.Center) { CircularProgressIndicator() }
    }
}

private const val LARGEST = 2400

/** A small file can claim to be huge, so decode no more than a screen needs. */
private fun decoded(data: ByteArray): Bitmap? = try {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
        ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(data))) { decoder, info, _ ->
            val largest = maxOf(info.size.width, info.size.height)
            if (largest > LARGEST) {
                val scale = LARGEST.toDouble() / largest
                decoder.setTargetSize(maxOf(1, (info.size.width * scale).toInt()), maxOf(1, (info.size.height * scale).toInt()))
            }
        }
    } else {
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(data, 0, data.size, options)
        options.inSampleSize = generateSequence(1) { it * 2 }.first { maxOf(options.outWidth, options.outHeight) / it <= LARGEST }
        options.inJustDecodeBounds = false
        BitmapFactory.decodeByteArray(data, 0, data.size, options)
    }
} catch (_: java.io.IOException) {
    null
} catch (_: OutOfMemoryError) {
    null
}
