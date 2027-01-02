package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.text.LineBreaker
import android.text.Layout
import android.text.Selection
import android.text.Spannable
import android.text.SpannableString
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextPaint
import android.text.style.ForegroundColorSpan
import android.text.style.LeadingMarginSpan
import android.text.style.LineHeightSpan
import android.text.style.LocaleSpan
import android.text.style.RelativeSizeSpan
import android.text.style.ReplacementSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.MetricAffectingSpan
import android.text.style.SuperscriptSpan
import android.text.style.TypefaceSpan
import android.util.TypedValue
import android.view.ActionMode
import android.view.GestureDetector
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.widget.TextView
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.graphics.withTranslation
import androidx.core.view.ViewCompat
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingStyle
import dev.sparkcloud.spark2.core.firstPoints
import java.util.Locale
import kotlin.math.roundToInt

/** WenKai Regular has no bold face. Use a real system weight for emphasis in both layout and paint. */
internal val systemSemiBold: Typeface by lazy {
    if (android.os.Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.SANS_SERIF, 600, false)
    else Typeface.create("sans-serif-medium", Typeface.NORMAL)
}

internal val systemMedium: Typeface by lazy {
    Typeface.create("sans-serif-medium", Typeface.NORMAL)
}

internal class NativeEmphasis : MetricAffectingSpan() {
    override fun updateDrawState(tp: TextPaint) = applyFace(tp)
    override fun updateMeasureState(tp: TextPaint) = applyFace(tp)
    private fun applyFace(tp: TextPaint) {
        tp.typeface = systemSemiBold
        tp.isFakeBoldText = false
    }
}

/** How one text of an article looks. [size] is in sp, [line] counts from the size of the letters to the next line. */
data class Look(val size: Float, val line: Float, val font: String = ReadingStyle.SYSTEM, val bold: Boolean = false, val tone: Tone = Tone.INK, val justified: Boolean = false, val isHeading: Boolean = false) {
    enum class Tone { INK, MUTED, ACCENT }
}

/** One text among those of a view, with what stands around it. Sizes are in sp. */
data class TextPiece(
    val path: List<Int>, val text: ArticleText, val marks: List<ReaderPage.Marked>, val look: Look,
    /** Where the text begins in its paragraph, when the paragraph was cut. */ val from: Int = 0,
    /** Below it, when another one follows. */ val gap: Float = 0f, val indent: Float = 0f, val marker: String? = null, /** The block of the quote it belongs to. */ val quote: Int? = null,
)

/** What a touch inside the text can ask for. */
class TextTouch(val highlight: (ranges: List<ReaderPage.Range>, writes: Boolean) -> Unit, val openMark: (String) -> Unit, val openLink: (String) -> Unit, val openNote: (String) -> Unit, /** One that is too wide for its line and stands there smaller. */ val openFormula: (String) -> Unit = {},
                /** Puts the words into a research project, where there are any. */ val gather: ((List<ReaderPage.Range>) -> Unit)? = null)

/** The first line of each text of a view, from its top. Empty until the lines are broken. */
interface Tops {
    fun find(): List<Int>
    /** All lines, also those that go on in the same text. */
    fun lines(): List<Line>
    /** From the top of the view. The letters of the line end at [foot], and the room below them does not count. */
    class Line(val top: Int, val foot: Int)
}

/**
 * Texts whose words can be selected and marked, also over several of them. Compose shows a selection but does not
 * tell where it is, so this is a view of the system.
 */
@Composable
fun SelectableText(pieces: List<TextPiece>, canMark: Boolean, touch: TextTouch, modifier: Modifier = Modifier, tops: (Tops?) -> Unit = {}) {
    val colors = Spark.colors
    val app = LocalContext.current.applicationContext as SparkApp
    // The size of the letters can change while the text is on the screen.
    val density = LocalDensity.current
    val fonts = app.appearance.fonts.added
    // Only a text with a formula has to be drawn again when one arrives.
    val formulas = if (pieces.any { piece -> piece.text.spans.any { it.style == ArticleText.Style.FORMULA } }) app.formulas.version else 0
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val room = constraints.maxWidth
        val shown = remember(pieces, colors, density, fonts, formulas, room) { Written(pieces, colors, density, app, room) }
        val current = rememberUpdatedState(touch)
        val told = rememberUpdatedState(tops)
        AndroidView({ context -> MarkableView(context) { current.value } }, Modifier.fillMaxWidth()) {
            it.show(shown, canMark)
            told.value(it)
        }
        DisposableEffect(Unit) { onDispose { told.value(null) } }
    }
}

/** All texts of a view as one, ready to be shown. */
private class Written(val pieces: List<TextPiece>, colors: SparkColors, density: Density, app: SparkApp, room: Int) {
    val starts = IntArray(pieces.size)
    val text: Spannable
    val size = density.px(pieces[0].look.size)
    val face = app.appearance.fonts.typeface(pieces[0].look.font)

    init {
        val all = SpannableStringBuilder()
        pieces.forEachIndexed { index, piece ->
            starts[index] = all.length
            val markerWidth = piece.marker?.let { marker -> TextPaint().apply { textSize = density.px(piece.look.size); typeface = face }.measureText(marker) } ?: 0f
            val hang = density.px(piece.indent) + if (piece.marker == null) 0f else markerWidth + density.px(8f)
            all.append(styled(piece, colors, density, app, room - hang.roundToInt()))
            if (index < pieces.lastIndex) all.append('\n')
            all.setSpan(Setting(starts[index], starts[index] + piece.text.text.length, index == pieces.lastIndex, density.px(piece.look.size),
                                density.px(piece.look.size) * line(piece), density.px(piece.gap), hang.roundToInt(), density.px(piece.indent), piece.marker,
                                colors.muted.toArgb(), if (piece.quote != null) colors.rule.toArgb() else null, density.px(2f),
                                piece.quote != null && pieces.getOrNull(index + 1)?.quote == piece.quote),
                        starts[index], all.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        text = all
    }

    /** Leads from a selection in the view to the words of each text. What lies between the texts belongs to none of them. */
    fun ranges(from: Int, to: Int): List<ReaderPage.Range> = pieces.mapIndexedNotNull { index, piece ->
        val plain = piece.text.text
        val low = (from - starts[index]).coerceAtLeast(0)
        val high = (to - starts[index]).coerceAtMost(plain.length)
        if (low >= high) null else ReaderPage.Range(piece.path, piece.from + plain.codePointCount(0, low), piece.from + plain.codePointCount(0, high))
    }

    companion object {
        /** Latin letters are lower than Chinese ones and need less room between the lines. */
        private fun line(piece: TextPiece) = if (isLatin(piece.text.text) && !piece.look.isHeading) maxOf(1.2f, piece.look.line * 0.86f) else piece.look.line
    }
}

internal fun isLatin(text: String): Boolean {
    var latin = 0
    var chinese = 0
    for (letter in text.take(600)) if (letter in 'A'..'Z' || letter in 'a'..'z') latin += 1 else if (letter.code in 0x2e80..0x9fff) chinese += 1
    return latin >= 20 && chinese * 10 < latin
}

private fun Density.px(size: Float) = size.sp.toPx()

/** The room around one text: its indent, the sign before it, the line beside a quote, and the height of its lines. */
private class Setting(val start: Int, val end: Int, val isLast: Boolean, val size: Float, val height: Float, val gap: Float, val hang: Int, val indent: Float, val marker: String?,
                      val muted: Int, val rule: Int?, val stroke: Float, val goesOn: Boolean) : LeadingMarginSpan, LineHeightSpan {
    private var added = 0
    private var given = 0

    override fun getLeadingMargin(first: Boolean) = hang

    override fun drawLeadingMargin(canvas: Canvas, paint: Paint, x: Int, dir: Int, top: Int, baseline: Int, bottom: Int, text: CharSequence, start: Int, end: Int, first: Boolean, layout: Layout) {
        val color = paint.color
        if (rule != null) {
            paint.color = rule
            // The room below a quote is not the quote.
            val low = if (end >= this.end && !isLast && !goesOn) minOf(bottom.toFloat(), baseline + paint.fontMetrics.descent + size * 0.2f) else bottom.toFloat()
            canvas.drawRect(x.toFloat(), top.toFloat(), x + stroke, low, paint)
        }
        if (marker != null && start == this.start) {
            paint.color = muted
            canvas.drawText(marker, x + indent, baseline.toFloat(), paint)
        }
        paint.color = color
    }

    override fun chooseHeight(text: CharSequence, start: Int, end: Int, spanStart: Int, lineHeight: Int, font: Paint.FontMetricsInt) {
        // The layout hands the numbers of one line on to the next one, with what was added here.
        if (start == this.start) added = 0 else if (font.descent == given) font.descent -= added
        val more = (height - (font.descent - font.ascent)).roundToInt().coerceAtLeast((size * 0.12f).roundToInt())
        // Below the last line comes the room between two texts, where the room between two lines is already.
        val below = if (end < this.end) more else if (isLast) 0 else maxOf(more, gap.roundToInt())
        font.descent += below
        font.bottom = font.descent
        added = below
        given = font.descent
    }
}

/** A formula in the place of its TeX. */
private class FormulaSpan(private val drawn: Formulas.Drawn, room: Int) : ReplacementSpan() {
    val scale = minOf(1f, room / drawn.image.width.toFloat())
    private val width = drawn.image.width * scale
    private val height = drawn.image.height * scale
    private val depth = drawn.depth * scale

    override fun getSize(paint: Paint, text: CharSequence, start: Int, end: Int, font: Paint.FontMetricsInt?): Int {
        if (font != null) {
            font.ascent = minOf(font.ascent, -(height - depth).roundToInt())
            font.descent = maxOf(font.descent, depth.roundToInt())
            font.top = font.ascent
            font.bottom = font.descent
        }
        return width.roundToInt()
    }

    override fun draw(canvas: Canvas, text: CharSequence, start: Int, end: Int, x: Float, top: Int, baseline: Int, bottom: Int, paint: Paint) =
        canvas.drawBitmap(drawn.image, null, RectF(x, baseline + depth - height, x + width, baseline + depth), INK)

    private companion object {
        /** The picture has its colour already. That of the view would make it paler. */
        val INK = Paint(Paint.FILTER_BITMAP_FLAG)
    }
}

/** A colour behind the words. The span of the system would also fill the room between two lines. */
class Shade(val color: Int)

/** A place that answers to a tap. */
private class Tap(val name: String, val isMark: Boolean = false, val run: (TextTouch) -> Unit)

private fun styled(piece: TextPiece, colors: SparkColors, density: Density, app: SparkApp, room: Int): Spannable {
    val found = piece.text
    val look = piece.look
    val size = density.px(look.size)
    val color = when (look.tone) { Look.Tone.INK -> colors.ink; Look.Tone.MUTED -> colors.muted; Look.Tone.ACCENT -> colors.accent }.toArgb()
    val formulas = found.spans.filter { it.style == ArticleText.Style.FORMULA }.mapNotNull { span ->
        app.formulas.drawing(found.text.substring(span.start, span.end), span.address != null, size, color)?.let { span to it }
    }
    // The layout would show a formula once for each of its lines.
    val shown = StringBuilder(found.text)
    for ((span, _) in formulas) for (index in span.start until span.end) if (shown[index] == '\n') shown[index] = ' '
    val text = SpannableString(shown)
    fun add(start: Int, end: Int, vararg spans: Any) = spans.forEach { text.setSpan(it, start, end, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE) }
    fun name(span: ArticleText.Span) = found.text.substring(span.start, span.end).firstPoints(20)
    add(0, text.length, ForegroundColorSpan(color))
    if (isLatin(found.text)) add(0, text.length, LocaleSpan(Locale.ENGLISH))
    for ((span, drawn) in formulas) FormulaSpan(drawn, room).let { formula ->
        add(span.start, span.end, formula)
        if (formula.scale < 0.8f) add(span.start, span.end, Tap("放大公式") { it.openFormula(found.text.substring(span.start, span.end)) })
    }
    for (span in found.spans) {
        val address = span.address
        when (span.style) {
            ArticleText.Style.BOLD -> add(span.start, span.end, NativeEmphasis())
            ArticleText.Style.ITALIC -> add(span.start, span.end, StyleSpan(Typeface.ITALIC))
            ArticleText.Style.STRIKE -> add(span.start, span.end, StrikethroughSpan())
            ArticleText.Style.CODE -> add(span.start, span.end, TypefaceSpan("monospace"), Shade(colors.side.toArgb()))
            ArticleText.Style.HIGHLIGHT -> add(span.start, span.end, Shade(colors.mark.toArgb()))
            ArticleText.Style.LINK -> if (address != null) add(span.start, span.end, ForegroundColorSpan(colors.accent.toArgb()), Tap("打开链接「${name(span)}」") { it.openLink(address) })
            ArticleText.Style.FORMULA -> add(span.start, span.end, TypefaceSpan("serif"), StyleSpan(Typeface.ITALIC))
            ArticleText.Style.FOOTNOTE -> if (address != null) add(span.start, span.end, SuperscriptSpan(), RelativeSizeSpan(0.7f), ForegroundColorSpan(colors.accent.toArgb()), Tap(SparkText.spaced("看注释", address)) { it.openNote(address) })
        }
    }
    for (mark in piece.marks) {
        val start = found.text.offsetByCodePoints(0, mark.spot.start)
        val end = found.text.offsetByCodePoints(start, mark.spot.end - mark.spot.start)
        // Words with a note stand on a deeper ground than words that are only marked.
        add(start, end, Shade((if (mark.highlight.note.isEmpty()) colors.mark else colors.noted).toArgb()), Tap("打开划线「${found.text.substring(start, end).firstPoints(20)}」", isMark = true) { it.openMark(mark.highlight.id) })
    }
    return text
}

@SuppressLint("ViewConstructor", "AppCompatCustomView")
private class MarkableView(context: Context, private val touch: () -> TextTouch) : TextView(context), Tops {
    private var written: Written? = null
    private val spans get() = written?.text
    private var canMark = false

    private val taps = GestureDetector(context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onSingleTapUp(event: MotionEvent): Boolean {
            if (hasSelection()) return false
            val layout = layout ?: return false
            val x = event.x - totalPaddingLeft + scrollX
            val line = layout.getLineForVertical((event.y - totalPaddingTop + scrollY).toInt())
            // The last line reaches into the room below the text.
            if (event.y - totalPaddingTop + scrollY > layout.getLineBaseline(line) + layout.paint.fontMetrics.descent * 2.5f) return false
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
                    if (touch().gather != null) menu.add(Menu.NONE, R.id.gather_words, 2, "加入研究")
                }
                return true
            }

            override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = false

            override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
                if (item.itemId != R.id.mark_words && item.itemId != R.id.write_note && item.itemId != R.id.gather_words) return false
                val start = minOf(selectionStart, selectionEnd)
                val end = maxOf(selectionStart, selectionEnd)
                mode.finish()
                (text as? Spannable)?.let(Selection::removeSelection)
                if (start in 0 until end) written?.ranges(start, end)?.takeIf { it.isNotEmpty() }?.let { if (item.itemId == R.id.gather_words) touch().gather?.invoke(it) else touch().highlight(it, item.itemId == R.id.write_note) }
                return true
            }

            override fun onDestroyActionMode(mode: ActionMode) = Unit
        }
    }

    fun show(new: Written, canMark: Boolean) {
        val look = new.pieces[0].look
        val plain = new.text.toString()
        if (canMark != this.canMark || written !== new) name(new, canMark && plain.isNotBlank())
        this.canMark = canMark
        ViewCompat.setAccessibilityHeading(this, look.isHeading)
        if (written === new) return
        val isLatin = new.pieces.all { isLatin(it.text.text) }
        // Finding the best line ends of a very long text takes too long. Up to Android 14 it also puts more into an aligned line
        // than fits, and the last letters are cut off.
        breakStrategy = if (plain.length > 2000 || look.justified && !canSpreadHan) LineBreaker.BREAK_STRATEGY_SIMPLE else LineBreaker.BREAK_STRATEGY_HIGH_QUALITY
        hyphenationFrequency = if (look.justified && isLatin) Layout.HYPHENATION_FREQUENCY_NORMAL else Layout.HYPHENATION_FREQUENCY_NONE
        justificationMode = when {
            !look.justified || look.isHeading -> Layout.JUSTIFICATION_MODE_NONE
            isLatin || !canSpreadHan -> Layout.JUSTIFICATION_MODE_INTER_WORD
            else -> 2 // JUSTIFICATION_MODE_INTER_CHARACTER
        }
        setTextSize(TypedValue.COMPLEX_UNIT_PX, new.size)
        val face = new.face
        paint.isFakeBoldText = false
        typeface = when {
            !look.bold -> face
            look.isHeading && look.font != ReadingStyle.SYSTEM && face != Typeface.DEFAULT -> face
            else -> systemMedium
        }
        // The same words with other marks must not end a selection that somebody is making.
        val keeps = hasSelection() && written?.text?.toString() == plain
        written = new
        if (keeps) {
            // A new text takes the handles away, so the marks wait until the words are let go.
            waits = true
            return
        }
        setText(new.text, BufferType.SPANNABLE)
    }

    private var waits = false

    override fun onSelectionChanged(start: Int, end: Int) {
        super.onSelectionChanged(start, end)
        if (start == end && waits) post {
            if (!waits || hasSelection()) return@post
            waits = false
            written?.let { setText(it.text, BufferType.SPANNABLE) }
        }
    }

    override fun lines(): List<Tops.Line> {
        val layout = layout ?: return emptyList()
        val foot = layout.paint.fontMetrics.descent.roundToInt()
        return List(layout.lineCount) { Tops.Line(totalPaddingTop + layout.getLineTop(it), totalPaddingTop + layout.getLineBaseline(it) + foot) }
    }

    override fun find(): List<Int> {
        val layout = layout ?: return emptyList()
        val now = written ?: return emptyList()
        return now.starts.map { totalPaddingTop + layout.getLineTop(layout.getLineForOffset(minOf(it, layout.text.length))) }
    }

    private var actions = emptyList<Int>()

    /** What a finger does in the text, for those who do not see where to touch. */
    private fun name(new: Written, canMark: Boolean) {
        val shown = new.text
        actions.forEach { ViewCompat.removeAccessibilityAction(this, it) }
        val found = shown.getSpans(0, shown.length, Tap::class.java).take(16).mapTo(mutableListOf()) { tap ->
            ViewCompat.addAccessibilityAction(this, tap.name) { _, _ -> tap.run(touch()); true }
        }
        if (canMark) for ((name, writes) in listOf("给整段划线" to false, "给整段写笔记" to true)) {
            found += ViewCompat.addAccessibilityAction(this, name) { _, _ -> touch().highlight(new.ranges(0, shown.length), writes); true }
        }
        if (canMark && touch().gather != null) found += ViewCompat.addAccessibilityAction(this, "把整段加入研究") { _, _ -> touch().gather?.invoke(new.ranges(0, shown.length)); true }
        actions = found
    }

    private val paper = Paint()

    override fun onDraw(canvas: Canvas) {
        val layout = layout
        val shades = spans?.let { it.getSpans(0, it.length, Shade::class.java) }.orEmpty()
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
