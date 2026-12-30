package dev.sparkcloud.spark2

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.QuoteMarkup
import dev.sparkcloud.spark2.core.ReadingStyle

private val dotByDay = Color(0xFFE3B84F)
private val dotByNight = Color(0xFFC79E45)

/**
 * The one layout for a quoted highlight and its comment, on every page that lists them: a yellow dot, the words without the
 * signs of Markdown, and the comment in a grey box below. A long one is folded.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun QuoteRecord(
    /** Null or empty where the place was not found. */ words: String?, note: String = "", modifier: Modifier = Modifier,
    /** Opens the passage. The control that unfolds a long one stays outside of it. */ open: (() -> Unit)? = null,
    /** A long press on the words, and a tap on the comment. */ edit: (() -> Unit)? = null,
) {
    val source = words.orEmpty()
    val marked = remember(source) { QuoteMarkup.isMarked(source) }
    val all = remember(source) { if (marked) QuoteMarkup.blocks(source) else QuoteMarkup.literal(source) }
    val (short, isCut) = remember(all) { QuoteMarkup.folded(all) }
    var isUnfolded by rememberSaveable(source) { mutableStateOf(false) }
    val family = readingQuoteFamily()
    Column(modifier.fillMaxWidth()) {
        val press = when {
            open == null -> Modifier
            else -> Modifier.combinedClickable(role = Role.Button, onClickLabel = "打开这一处", onLongClickLabel = if (note.isEmpty()) "写批注" else "改批注", onLongClick = edit, onClick = open)
        }
        Row(press.fillMaxWidth().heightIn(min = 40.dp).padding(vertical = 4.dp), Arrangement.spacedBy(12.dp)) {
            val down = with(LocalDensity.current) { (16.sp.toDp() * 0.6f) }
            Box(Modifier.padding(top = down).size(7.dp).background(if (Spark.colors.isDark) dotByNight else dotByDay, CircleShape))
            Column(Modifier.weight(1f), Arrangement.spacedBy(6.dp)) {
                if (all.isEmpty()) Text("找不到这处原文", color = Spark.colors.muted, style = Spark.note)
                (if (isUnfolded) all else short).forEach { block ->
                    val line = buildAnnotatedString {
                        if (!marked) append(block.text) else QuoteMarkup.runs(block.text).forEach { run ->
                            withStyle(SpanStyle(fontFamily = if (run.isBold) FontFamily.SansSerif else null, fontSynthesis = androidx.compose.ui.text.font.FontSynthesis.None, fontWeight = if (run.isBold) FontWeight.SemiBold else null, fontStyle = if (run.isItalic) FontStyle.Italic else null)) { append(run.text) }
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        block.marker?.let { Text(it, Modifier.widthIn(min = 12.dp), fontSize = 16.sp, lineHeight = 26.sp) }
                        Text(line, style = Spark.body, fontFamily = if (block.isHeading) FontFamily.SansSerif else family, fontSize = 16.sp, lineHeight = 26.sp, fontWeight = if (block.isHeading) FontWeight.Medium else FontWeight.Normal)
                    }
                }
            }
        }
        if (isCut) Box(Modifier.padding(start = 19.dp).heightIn(min = 40.dp).clickable(role = Role.Button) { isUnfolded = !isUnfolded }, Alignment.CenterStart) {
            Text(if (isUnfolded) "收起" else "展开", color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.Medium)
        }
        if (note.isNotEmpty()) Row(
            Modifier.padding(start = 19.dp, top = 4.dp).fillMaxWidth().clip(RoundedCornerShape(8.dp)).background(Spark.colors.ink.copy(alpha = 0.06f))
                .then(if (edit == null) Modifier else Modifier.clickable(onClickLabel = "改批注", role = Role.Button, onClick = edit)).padding(horizontal = 12.dp, vertical = 9.dp),
            Arrangement.spacedBy(10.dp)) {
            Text("批注", color = Spark.colors.muted, fontSize = 13.sp, lineHeight = 22.sp)
            Text(note, Modifier.weight(1f), fontSize = 14.5.sp, lineHeight = 22.sp)
        }
    }
}

@Composable
internal fun readingQuoteFamily(): FontFamily? {
    val app = LocalContext.current.applicationContext as SparkApp
    val face = app.appearance.style.body
    return remember(face, app.appearance.fonts.added) { if (face == ReadingStyle.SYSTEM) null else FontFamily(app.appearance.fonts.typeface(face)) }
}
