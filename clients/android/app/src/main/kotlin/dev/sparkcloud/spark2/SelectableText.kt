package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.text.LineBreaker
import android.os.Build
import android.text.Spannable
import android.text.SpannableString
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.RelativeSizeSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.SuperscriptSpan
import android.text.style.TypefaceSpan
import android.text.style.UnderlineSpan
import android.util.TypedValue
import android.view.ActionMode
import android.view.GestureDetector
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.widget.TextView
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.graphics.withTranslation
import androidx.core.view.ViewCompat
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.firstPoints
import java.util.Locale
import kotlin.math.roundToInt

/** How one text of an article looks. Sizes are in sp. */
data class Look(val size: Float = 19f, val line: Float = 35.7f, val bold: Boolean = false, val muted: Boolean = false)

/** What a touch inside the text can ask for. */
class TextTouch(val highlight: (start: Int, end: Int, writes: Boolean) -> Unit, val openMark: (String) -> Unit, val openLink: (String) -> Unit, val openNote: (String) -> Unit)

/**
 * One text whose words can be selected and marked. Compose shows a selection but does not tell where it is,
 * so this is a view of the system.
 */
@Composable
fun SelectableText(text: ArticleText, look: Look, marks: List<ReaderPage.Marked>, canMark: Boolean, touch: TextTouch, modifier: Modifier = Modifier, isHeading: Boolean = false) {
    val colors = Spark.colors
    val shown = remember(text, marks, colors) { styled(text, marks, colors) }
    val current = rememberUpdatedState(touch)
    // The size of the letters can change while the text is on the screen.
    val density = LocalDensity.current
    AndroidView({ context -> MarkableView(context) { current.value } }, modifier.fillMaxWidth()) {
        it.show(text.text, shown, look, canMark, if (look.muted) colors.muted else colors.ink, density, isHeading)
    }
}

/** A colour behind the words. The span of the system would also fill the room between two lines. */
class Shade(val color: Int)

/** A place that answers to a tap. */
private class Tap(val name: String, val isMark: Boolean = false, val run: (TextTouch) -> Unit)

private fun styled(found: ArticleText, marks: List<ReaderPage.Marked>, colors: SparkColors): Spannable {
    val text = SpannableString(found.text)
    fun add(start: Int, end: Int, vararg spans: Any) = spans.forEach { text.setSpan(it, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
    fun name(span: ArticleText.Span) = found.text.substring(span.start, span.end).firstPoints(20)
    for (span in found.spans) {
        val address = span.address
        when (span.style) {
            ArticleText.Style.BOLD -> add(span.start, span.end, StyleSpan(Typeface.BOLD))
            ArticleText.Style.ITALIC -> add(span.start, span.end, StyleSpan(Typeface.ITALIC))
            ArticleText.Style.STRIKE -> add(span.start, span.end, StrikethroughSpan())
            ArticleText.Style.CODE -> add(span.start, span.end, TypefaceSpan("monospace"), Shade(colors.side.toArgb()))
            ArticleText.Style.HIGHLIGHT -> add(span.start, span.end, Shade(colors.mark.toArgb()))
            ArticleText.Style.LINK -> if (address != null) add(span.start, span.end, ForegroundColorSpan(colors.accent.toArgb()), Tap("打开链接「${name(span)}」") { it.openLink(address) })
            ArticleText.Style.FORMULA -> add(span.start, span.end, TypefaceSpan("serif"), StyleSpan(Typeface.ITALIC))
            ArticleText.Style.FOOTNOTE -> if (address != null) add(span.start, span.end, SuperscriptSpan(), RelativeSizeSpan(0.7f), ForegroundColorSpan(colors.accent.toArgb()), Tap("看注释 $address") { it.openNote(address) })
        }
    }
    for (mark in marks) {
        val start = found.text.offsetByCodePoints(0, mark.spot.start)
        val end = found.text.offsetByCodePoints(start, mark.spot.end - mark.spot.start)
        add(start, end, Shade(colors.mark.toArgb()), Tap("打开划线「${found.text.substring(start, end).firstPoints(20)}」", isMark = true) { it.openMark(mark.highlight.id) })
        // Words with a note look different from words that are only marked.
        if (mark.highlight.note.isNotEmpty()) add(start, end, UnderlineSpan())
    }
    return text
}

@SuppressLint("ViewConstructor", "AppCompatCustomView")
private class MarkableView(context: Context, private val touch: () -> TextTouch) : TextView(context) {
    private var plain = ""
    private var spans: Spannable? = null
    private var canMark = false

    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(event: MotionEvent): Boolean {
            if (hasSelection()) return false
            val layout = layout ?: return false
            val x = event.x - totalPaddingLeft + scrollX
            val line = layout.getLineForVertical((event.y - totalPaddingTop + scrollY).toInt())
            // The room behind the last word is not the word.
            if (x < layout.getLineLeft(line) || x > layout.getLineRight(line)) return false
            // The nearest gap between two letters, and the letter beside it that was touched.
            val gap = layout.getOffsetForHorizontal(line, x)
            val place = if (gap > layout.getLineStart(line) && layout.getPrimaryHorizontal(gap) > x) gap - 1 else gap
            val text = spans ?: return false
            // A link goes before the mark around it, whose other words and the page of notes lead to the mark.
            val found = text.getSpans(place, place + 1, Tap::class.java).filter { text.getSpanStart(it) <= place && place < text.getSpanEnd(it) }.minByOrNull { it.isMark } ?: return false
            found.run(touch())
            return true
        }
    })

    init {
        includeFontPadding = false
        textLocale = Locale.SIMPLIFIED_CHINESE
        setTextIsSelectable(true)
        customSelectionActionModeCallback = object : ActionMode.Callback {
            override fun onCreateActionMode(mode: ActionMode, menu: Menu): Boolean {
                if (canMark) {
                    menu.add(Menu.NONE, R.id.mark_words, 0, "划线")
                    menu.add(Menu.NONE, R.id.write_note, 1, "写笔记")
                }
                return true
            }

            override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = false

            override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
                if (item.itemId != R.id.mark_words && item.itemId != R.id.write_note) return false
                val start = minOf(selectionStart, selectionEnd)
                val end = maxOf(selectionStart, selectionEnd)
                mode.finish()
                if (start in 0 until end && end <= plain.length) {
                    touch().highlight(plain.codePointCount(0, start), plain.codePointCount(0, end), item.itemId == R.id.write_note)
                }
                return true
            }

            override fun onDestroyActionMode(mode: ActionMode) = Unit
        }
    }

    fun show(plain: String, shown: Spannable, look: Look, canMark: Boolean, color: Color, density: Density, isHeading: Boolean) {
        if (canMark != this.canMark || spans !== shown) name(shown, canMark && plain.isNotBlank())
        this.canMark = canMark
        ViewCompat.setAccessibilityHeading(this, isHeading)
        // Finding the best line ends of a very long text takes too long.
        breakStrategy = if (plain.length > 2000) LineBreaker.BREAK_STRATEGY_SIMPLE else LineBreaker.BREAK_STRATEGY_HIGH_QUALITY
        setTextColor(color.toArgb())
        setTextSize(TypedValue.COMPLEX_UNIT_PX, with(density) { look.size.sp.toPx() })
        typeface = if (look.bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
        // Large letters grow less than small ones, and the space between their lines must follow the letters.
        val height = (textSize * look.line / look.size).roundToInt()
        setLineSpacing((height - paint.getFontMetricsInt(null)).toFloat(), 1f)
        // Setting the same text again would take the selection away.
        if (spans !== shown) {
            spans = shown
            this.plain = plain
            setText(shown, BufferType.SPANNABLE)
        }
    }

    private var actions = emptyList<Int>()

    /** What a finger does in the text, for those who do not see where to touch. */
    private fun name(shown: Spannable, canMark: Boolean) {
        actions.forEach { ViewCompat.removeAccessibilityAction(this, it) }
        val found = shown.getSpans(0, shown.length, Tap::class.java).take(16).mapTo(mutableListOf()) { tap ->
            ViewCompat.addAccessibilityAction(this, tap.name) { _, _ -> tap.run(touch()); true }
        }
        if (canMark) for ((name, writes) in listOf("给整段划线" to false, "给整段写笔记" to true)) {
            found += ViewCompat.addAccessibilityAction(this, name) { _, _ -> touch().highlight(0, plain.codePointCount(0, plain.length), writes); true }
        }
        actions = found
    }

    private val paper = Paint()

    override fun onDraw(canvas: Canvas) {
        val layout = layout
        val shades = spans?.getSpans(0, plain.length, Shade::class.java).orEmpty()
        if (layout != null) canvas.withTranslation(totalPaddingLeft.toFloat(), totalPaddingTop.toFloat()) {
            val font = layout.paint.fontMetrics
            for (shade in shades) {
                val start = spans!!.getSpanStart(shade)
                val end = spans!!.getSpanEnd(shade)
                paper.color = shade.color
                for (line in layout.getLineForOffset(start)..layout.getLineForOffset(end)) {
                    val from = maxOf(start, layout.getLineStart(line))
                    val to = minOf(end, layout.getLineVisibleEnd(line))
                    if (from >= to) continue
                    val left = layout.getPrimaryHorizontal(from)
                    val right = if (to >= layout.getLineVisibleEnd(line)) layout.getLineRight(line) else layout.getPrimaryHorizontal(to)
                    val base = layout.getLineBaseline(line)
                    drawRect(minOf(left, right), base + font.ascent, maxOf(left, right), base + font.descent, paper)
                }
            }
        }
        super.onDraw(canvas)
    }

    // A view of its own needs both to answer to a tap and to the selection of the system.
    @SuppressLint("ClickableViewAccessibility")
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val tapped = taps.onTouchEvent(event)
        if (tapped) {
            MotionEvent.obtain(event).run { action = MotionEvent.ACTION_CANCEL; super.onTouchEvent(this); recycle() }
            return true
        }
        return try { super.onTouchEvent(event) } catch (_: IndexOutOfBoundsException) {
            // Some phones look for a selection in the text that was there before.
            true
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        // Known fault of Android: a text that comes back to a list can no longer be selected.
        isEnabled = false
        isEnabled = true
    }

}
