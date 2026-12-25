package dev.sparkcloud.spark2.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.withContext

/** One open article or episode draft. */
class ReaderPage internal constructor(val item: ShelfItem, private val connection: Connection) {
    enum class Pictures { NONE, LOADING, FAILED, READY }

    data class Heading(val block: Int, val level: Int, val title: String)
    /** The screen follows each of them once. */
    class Jump(val section: ReadingSection, val row: Int)

    /** What the screen shows as one: a block, or a part of a very long paragraph, which would be slow in one piece. */
    class Row(val block: Int, val part: Part? = null)
    /** [start] counts the characters of the paragraph before it. */
    class Part(val text: ArticleText, val start: Int, val end: Int, val isLast: Boolean)
    class Marked(val highlight: Highlight, val spot: Spot)

    /** Compared by identity in the flow: every change makes a new one. */
    class State internal constructor(
        val document: ReaderDocument? = null,
        val loading: Boolean = false,
        val problem: String? = null,
        val section: ReadingSection = ReadingSection.BODY,
        internal val blocks: Map<ReadingSection, List<ArticleBlock>> = emptyMap(),
        internal val rows: Map<ReadingSection, List<Row>> = emptyMap(),
        internal val outlines: Map<ReadingSection, List<Heading>> = emptyMap(),
        internal val paragraphs: Map<ReadingSection, List<String>> = emptyMap(),
        val pictures: Pictures = Pictures.NONE,
        val files: Map<String, ByteArray> = emptyMap(),
        /** Choices, highlights and thoughts of this phone. */
        val record: ReadingRecord = ReadingRecord(),
        /** Where the highlights stand in the text. One that is missing here was not found again. */
        val spots: Map<String, Spot> = emptyMap(),
        val jump: Jump? = null,
        /** The page or the video this text was made from, if it says so. */
        val original: String? = null,
        /** Who wrote it and when, as the text says. */
        val facts: ArticleFacts = ArticleFacts(),
        /** A search led to the thoughts or to a note that is not in the text any more. The screen opens the notes once. */
        val asksNotes: Boolean = false,
        /** A search led to this part of the transcript. */
        val asksWords: Int? = null,
    ) {
        /** The drafts that have text, in reading order. */
        val sections get() = ReadingSection.entries.filter { !blocks[it].isNullOrEmpty() }
        val current get() = blocks[section].orEmpty()
        val lines get() = rows[section].orEmpty()
        val outline get() = outlines[section].orEmpty()

        /** The highlights inside one text on the screen. */
        fun marks(path: List<Int>): List<Marked> = record.highlights.mapNotNull { highlight ->
            spots[highlight.id]?.takeIf { highlight.section == section && it.path == path }?.let { Marked(highlight, it) }
        }

        /** The same inside one part of a paragraph, counted from its beginning. */
        fun marks(path: List<Int>, part: Part): List<Marked> {
            // The end of the line where the paragraph was cut counts and is not shown.
            val size = part.text.text.codePointCount(0, part.text.text.length)
            return marks(path).map { Marked(it.highlight, it.spot.copy(start = maxOf(it.spot.start - part.start, 0), end = minOf(it.spot.end - part.start, size))) }
                .filter { it.spot.start < it.spot.end }
        }

        internal fun row(section: ReadingSection, block: Int, offset: Int = 0): Int {
            val rows = rows[section].orEmpty()
            return rows.indexOfFirst { it.block == block && (it.part == null || offset < it.part.end || it.part.isLast) }.takeIf { it >= 0 } ?: rows.indexOfFirst { it.block >= block }
        }

        /** In the order of the text. What was not found again comes last. */
        val highlights: List<Highlight> get() = record.highlights.sortedWith { one, other ->
            fun order(highlight: Highlight): List<Int> {
                val spot = spots[highlight.id] ?: return listOf(2)
                return listOf(highlight.section.ordinal) + spot.path + spot.start
            }
            val first = order(one)
            val second = order(other)
            first.zip(second).firstOrNull { it.first != it.second }?.let { it.first.compareTo(it.second) } ?: first.size.compareTo(second.size)
        }

        fun footnote(label: String): String? = current.firstNotNullOfOrNull { (it.kind as? ArticleBlock.Kind.Footnote)?.takeIf { note -> note.label == label }?.text }

        /** All notes of this article as Markdown, to copy or to give to another app. Empty when there are none. */
        val notesText: String get() {
            val parts = mutableListOf<String>()
            if (record.reflection.isNotEmpty()) parts += record.reflection
            for (highlight in highlights) {
                (spots[highlight.id]?.quote ?: highlight.quote)?.let { parts += "> " + it.replace("\n", "\n> ") }
                if (highlight.note.isNotEmpty()) parts += highlight.note
            }
            if (parts.isEmpty()) return ""
            return (listOf("# " + document?.title.orEmpty()) + parts + listOfNotNull(original?.let { "原网页：$it" })).joinToString("\n\n") + "\n"
        }

        internal fun copy(
            document: ReaderDocument? = this.document, loading: Boolean = this.loading, problem: String? = this.problem,
            section: ReadingSection = this.section, pictures: Pictures = this.pictures, files: Map<String, ByteArray> = this.files,
            record: ReadingRecord = this.record, spots: Map<String, Spot> = this.spots, jump: Jump? = this.jump, asksNotes: Boolean = this.asksNotes, asksWords: Int? = this.asksWords,
        ) = State(document, loading, problem, section, blocks, rows, outlines, paragraphs, pictures, files, record, spots, jump, original, facts, asksNotes, asksWords)
    }

    private val store get() = connection.store
    private val _state = MutableStateFlow(State(record = connection.store.record(item.key)))
    val state: StateFlow<State> = _state.asStateFlow()
    /** The first visible row of each draft. */
    private val places = mutableMapOf<ReadingSection, Int>()
    /** The last paragraph that was recognized, because a long one takes a while. */
    private var sealed: Pair<String, PassageSeal>? = null
    /** Whether the person may mark this text and write about it here. */
    val canNote get() = connection.isLocal
    /** Set while notes cannot be read or stored. */
    val notesProblem get() = store.problem

    fun place(section: ReadingSection): Int? = places[section]

    fun keepPlace(section: ReadingSection, row: Int) {
        val now = state.value
        if (now.document == null || places[section] == row) return
        places[section] = row
        val line = now.rows[section]?.getOrNull(row) ?: return
        val paragraph = now.blocks.getValue(section)[line.block].paragraph
        val text = now.paragraphs[section]?.getOrNull(paragraph) ?: return
        val seal = sealed?.takeIf { it.first === text }?.second ?: PassageSeal.of(text).also { sealed = text to it }
        store.change(item.key, shows = false) {
            it.copy(places = it.places + (section to ReadingPlace(paragraph, seal, line.part?.start ?: 0)), section = section, moved = connection.session.now())
        }
    }

    fun show(section: ReadingSection) {
        if (section in state.value.sections) _state.update { it.copy(section = section) }
    }

    fun go(section: ReadingSection, block: Int, offset: Int = 0) {
        if (state.value.blocks[section]?.indices?.contains(block) != true) return
        val row = state.value.row(section, block, offset)
        places[section] = row
        _state.update { it.copy(section = section, jump = Jump(section, row)) }
    }

    /** The screen went there. Coming back to the page must not lead there again. */
    fun followed(jump: Jump) = _state.update { if (it.jump === jump) it.copy(jump = null) else it }

    private var sought: Pair<SearchWords, ShelfHit?>? = null

    /** Opens where the words of a search stand, also when the page was open before. */
    suspend fun seek(words: String, hit: ShelfHit?) {
        sought = SearchWords(words) to hit
        if (state.value.document != null) followSought()
    }

    fun openedNotes() = _state.update { it.copy(asksNotes = false) }
    fun openedWords() = _state.update { it.copy(asksWords = null) }

    private suspend fun followSought() {
        val (words, hit) = sought ?: return
        sought = null
        if (words.isEmpty) return
        val now = state.value
        when (hit?.place) {
            ShelfHit.Place.REFLECTION -> _state.update { it.copy(asksNotes = true) }
            ShelfHit.Place.TRANSCRIPT -> _state.update { it.copy(asksWords = hit.part) }
            ShelfHit.Place.NOTE, ShelfHit.Place.QUOTE -> {
                val highlight = now.record.highlights.firstOrNull { it.id == hit.mark }
                val spot = now.spots[hit.mark]
                if (highlight == null || spot == null) _state.update { it.copy(asksNotes = true) } else go(highlight.section, spot.path[0], spot.start)
            }
            // Only the title may have them, and then the article opens where it was left. To know that, all of it is read.
            ShelfHit.Place.BODY, null -> {
                val (section, block, offset) = withContext(connection.session.background) {
                    now.sections.firstNotNullOfOrNull { section ->
                        val blocks = now.blocks.getValue(section)
                        blocks.indexOfFirst { it.holds(words) }.takeIf { it >= 0 }?.let { Triple(section, it, offset(blocks[it], words)) }
                    }
                } ?: return
                // The person went elsewhere meanwhile, or the text is another one.
                val then = state.value
                if (then.document === now.document && then.section == now.section && then.jump === now.jump) go(section, block, offset)
            }
        }
    }

    private fun offset(block: ArticleBlock, words: SearchWords): Int {
        val text = ArticleText.plain((block.kind as? ArticleBlock.Kind.Paragraph)?.text ?: return 0)
        return words.ranges(text).firstOrNull()?.let { text.codePointCount(0, it.first) } ?: 0
    }

    /** Also asks again for a page that was read before, because its owner may have changed or withdrawn it. */
    suspend fun open() {
        if (connection.ended || state.value.loading) return
        _state.update { it.copy(loading = true, problem = null) }
        try {
            val new = connection.client.reader(item.key)
            val old = state.value.document
            if (new == old) return
            val record = store.record(item.key)
            val next = withContext(connection.session.background) { parsed(new, record) }
            if (connection.ended) return
            val changed = old != null && old.rev != new.rev
            val now = state.value
            // Where the person is in the earlier text, or was the last time.
            val kept = if (changed || old == null) store.record(item.key) else null
            if (changed) places.clear()
            kept?.places?.forEach { (section, place) -> block(place, next.paragraphs[section], next.blocks[section])?.let { places[section] = next.row(section, it, place.offset) } }
            // Without a place of this phone, start where another device stopped.
            val wanted = if (old != null) now.section else record.section ?: new.section
            val section = if (wanted in next.sections) wanted else next.sections.firstOrNull() ?: ReadingSection.BODY
            if (old == null && record.places.isEmpty() && new.paragraph > 0 && section == new.section) {
                val block = next.blocks.getValue(section).indexOfFirst { it.paragraph >= new.paragraph }
                if (block >= 0) places[section] = next.row(section, block)
            }
            _state.value = next.copy(section = section, loading = true, pictures = if (changed) Pictures.NONE else now.pictures,
                                     files = if (changed) emptyMap() else now.files, jump = places[section]?.takeIf { changed }?.let { Jump(section, it) })
            // Something may have been marked while the new text was read.
            refresh()
            followSought()
        } catch (problem: ReadingProblem) {
            failed(problem)
        } finally {
            _state.update { it.copy(loading = false) }
        }
    }

    private fun parsed(new: ReaderDocument, record: ReadingRecord): State {
        val texts = mapOf(ReadingSection.SUMMARY to new.summary, ReadingSection.BODY to new.body)
        val blocks = texts.mapValues { ArticleBlock.parse(it.value, new.title) }
        return State(new, blocks = blocks, rows = blocks.mapValues { rows(it.value) }, outlines = blocks.mapValues { headings(it.value) }, paragraphs = texts.mapValues { SparkText.paragraphs(it.value) },
                     record = record, spots = located(record.highlights, blocks), original = original(new.body), facts = ArticleFacts.of(new.body).let { ArticleFacts(new.author ?: it.author, new.published ?: it.published, new.seconds ?: it.seconds) })
    }

    private fun located(highlights: List<Highlight>, blocks: Map<ReadingSection, List<ArticleBlock>>) =
        highlights.groupBy { it.section }.flatMap { (section, group) -> Highlight.locate(group, blocks[section].orEmpty()).entries }.associate { it.toPair() }

    /** Takes over what was changed in the reading state. */
    internal fun refresh() {
        val now = state.value
        val record = store.record(item.key)
        if (record.highlights == now.record.highlights) return _state.update { it.copy(record = record) }
        val known = record.highlights.filter { it.id in now.spots }.associate { it.id to now.spots.getValue(it.id) }
        val fresh = record.highlights.filter { one -> now.record.highlights.none { it.id == one.id } && one.id !in known }
        _state.update { it.copy(record = record, spots = known + located(fresh, now.blocks)) }
    }

    private suspend fun failed(problem: ReadingProblem) {
        val words = MobileSession.message(problem)
        if (problem.hidesContent) {
            // Nothing of it may stay readable.
            places.clear()
            _state.value = State(problem = words)
            connection.forget(item.key)
        } else {
            _state.update { it.copy(problem = words) }
        }
        connection.session.check(problem, connection)
    }

    // Highlights, notes and choices

    /** Marks characters of one text on the screen. The same ones again give the highlight that is there. */
    fun highlight(path: List<Int>, start: Int, end: Int): String? {
        val now = state.value
        now.marks(path).firstOrNull { it.spot.start == start && it.spot.end == end }?.let { return it.highlight.id }
        val passage = Passage.all(now.current).firstOrNull { it.path == path } ?: return null
        val text = ArticleText.plain(passage.source).points()
        if (!canNote || start < 0 || start >= end || end > text.size) return null
        val quote = text.text(start, end)
        if (!SparkText.hasVisibleText(quote)) return null
        val time = connection.session.now()
        val new = Highlight(section = now.section, paragraph = passage.paragraph, leaf = passage.leaf, start = start, seal = PassageSeal.of(text, start, end),
                            quote = quote, created = time, updated = time)
        if (!store.change(item.key) { it.copy(highlights = it.highlights + new) }) return null
        _state.update { it.copy(record = store.record(item.key), spots = it.spots + (new.id to Spot(path, start, end, quote))) }
        return new.id
    }

    fun setNote(id: String, text: String) = change { record ->
        val note = text.firstPoints(Highlight.NOTE_LIMIT)
        record.copy(highlights = record.highlights.map { if (it.id == id && it.note != note) it.copy(note = note, updated = connection.session.now()) else it })
    }

    /** Returns what was taken away, so that the person can put it back. */
    fun removeHighlight(id: String): Highlight? {
        val old = store.record(item.key).highlights.firstOrNull { it.id == id } ?: return null
        return old.takeIf { change { record -> record.copy(highlights = record.highlights.filter { it.id != id }) } }
    }

    fun putBack(highlight: Highlight) = change { record ->
        if (record.highlights.any { it.id == highlight.id }) record else record.copy(highlights = record.highlights + highlight)
    }

    fun setReflection(text: String) = change { it.copy(reflection = text.firstPoints(ReadingRecord.REFLECTION_LIMIT)) }

    private fun change(edit: (ReadingRecord) -> ReadingRecord): Boolean {
        if (!canNote) return false
        return store.change(item.key, edit = edit).also { refresh() }
    }

    /** The end of a draft came on the screen. The end of a summary says nothing about the text it sums up. */
    fun reachedEnd() {
        val now = state.value
        if (canNote && now.document != null && now.section == now.sections.lastOrNull() && store.record(item.key).read == null) connection.set(ReadingFlag.READ, true, item.key)
    }

    // Pictures

    /** Attachments come with the whole document, up to about 14 MB, so only an article with pictures asks for them. */
    suspend fun loadPictures() {
        val before = state.value
        val document = before.document ?: return
        if (connection.ended || before.pictures !in listOf(Pictures.NONE, Pictures.FAILED) || !hasPicture { ArticleBlock.attachment(it) != null }) return
        _state.update { it.copy(pictures = Pictures.LOADING) }
        try {
            val found = connection.client.attachments(document.id, document.rev)
            if (connection.ended || state.value.document?.rev != document.rev) return
            _state.update { it.copy(pictures = Pictures.READY, files = found) }
        } catch (stopped: CancellationException) {
            _state.update { it.copy(pictures = Pictures.FAILED) }
            throw stopped
        } catch (problem: ReadingProblem) {
            _state.update { it.copy(pictures = Pictures.FAILED) }
            when {
                problem.status == 409 -> open()
                problem.hidesContent -> failed(problem)
                else -> connection.session.check(problem, connection)
            }
        }
    }

    /** Whether the text names pictures that lie on the web. */
    val hasWebPictures get() = hasPicture { ArticleBlock.webAddress(it) != null }

    private fun hasPicture(fits: (String) -> Boolean): Boolean {
        fun has(blocks: List<ArticleBlock>): Boolean = blocks.any {
            when (val kind = it.kind) {
                is ArticleBlock.Kind.Image -> fits(kind.source)
                is ArticleBlock.Kind.Quote -> has(kind.blocks)
                else -> false
            }
        }
        return item.kind == ResourceKind.DOC && state.value.blocks.values.any(::has)
    }

    internal companion object {
        /** The block of a place that may have been kept for an earlier text. */
        fun block(place: ReadingPlace, paragraphs: List<String>?, blocks: List<ArticleBlock>?): Int? {
            if (paragraphs == null || blocks.isNullOrEmpty()) return null
            fun isSame(index: Int) = SparkText.nfc(paragraphs[index]).points().let { it.size == place.seal.length && place.seal.matches(it, 0) }
            val paragraph = if (place.paragraph in paragraphs.indices && isSame(place.paragraph)) place.paragraph
                else paragraphs.indices.filter(::isSame).minByOrNull { kotlin.math.abs(it - place.paragraph) } ?: place.paragraph
            // A heading may stand right above the long text, in the same paragraph.
            if (place.offset > 0) blocks.indexOfFirst { it.paragraph == paragraph && long(it) != null }.let { if (it >= 0) return it }
            return blocks.indexOfFirst { it.paragraph >= paragraph }.let { if (it < 0) blocks.lastIndex else it }
        }

        private const val PART = 1500

        private fun long(block: ArticleBlock) = (block.kind as? ArticleBlock.Kind.Paragraph)?.text?.takeIf { it.length > 2 * PART }

        private fun rows(blocks: List<ArticleBlock>): List<Row> = blocks.flatMapIndexed { index, block ->
            val source = long(block) ?: return@flatMapIndexed listOf(Row(index))
            parts(ArticleText.inline(source)).map { Row(index, it) }
        }

        /** Cuts at the end of a line, or else of a sentence. */
        internal fun parts(whole: ArticleText): List<Part> {
            val text = whole.text
            val parts = mutableListOf<Part>()
            var start = 0
            var points = 0
            while (start < text.length || parts.isEmpty()) {
                var end = text.length
                if (end - start > 2 * PART) {
                    val range = start + 2 * PART downTo start + PART / 2
                    val near = range.firstOrNull { text[it] == '\n' } ?: range.firstOrNull { text[it] in "。！？.!?" }
                    end = if (near != null) near + 1 else start + PART + if (text[start + PART].isLowSurrogate()) 1 else 0
                }
                val shown = if (end < text.length && text[end - 1] == '\n') end - 1 else end
                val count = text.codePointCount(start, end)
                val spans = whole.spans.filter { it.start < shown && it.end > start }.map { it.copy(start = maxOf(it.start, start) - start, end = minOf(it.end, shown) - start) }
                parts += Part(ArticleText(text.substring(start, shown), spans), points, points + count, end == text.length)
                points += count
                start = end
            }
            return parts
        }

        private val BOLD_LINE = Regex("""\s*\*\*([^*\n]+)\*\*\s*""")

        fun headings(blocks: List<ArticleBlock>): List<Heading> = blocks.mapIndexedNotNull { index, block ->
            when (val kind = block.kind) {
                is ArticleBlock.Kind.Heading -> Heading(index, kind.level, ArticleText.plain(kind.text))
                is ArticleBlock.Kind.Paragraph -> subheading(kind.text)?.let { Heading(index, 3, it) }
                else -> null
            }
        }

        /** A short bold line that stands alone, as many writers mark their sections. One that ends in a colon names who speaks. */
        fun subheading(text: String): String? {
            if (text.length > 48) return null
            val title = ArticleText.plain(BOLD_LINE.matchEntire(text)?.groupValues?.get(1) ?: return null).trim()
            return title.removeSuffix("。").takeIf { it.isNotEmpty() && !it.endsWith("：") && !it.endsWith(":") }
        }

        private val HEADER = Regex("""(?:链接|原文链接|url|source_url|link)[:：]\s*["']?(https?://[^\s"'<>]+)["']?\s*""", RegexOption.IGNORE_CASE)
        private val MAC = Regex("""(?:- 原文链接[：:]\s*<?|\[(?:原文|阅读原文)\]\(<?)(https://[^\s>)]+)>?\)?\s*""")

        /** The address in the header or in the first line, or in the line that a phone writes below a clip, or in the forms of the Mac. */
        fun original(body: String): String? {
            var lines = body.lineSequence().filter { it.isNotEmpty() }.toList()
            var first = emptyList<String>()
            if (lines.firstOrNull() == "---") {
                val end = lines.drop(1).indexOf("---")
                if (end >= 0) {
                    first = lines.subList(1, end + 1)
                    lines = lines.drop(end + 2)
                }
            }
            val found = (first + lines.take(1)).firstNotNullOfOrNull { HEADER.matchEntire(it)?.groupValues?.get(1) }
                ?: lines.firstOrNull { it.startsWith("原网页：") }?.removePrefix("原网页：")
                ?: lines.firstNotNullOfOrNull { MAC.matchEntire(it)?.groupValues?.get(1) }
            return found?.trim()?.let(ArticleBlock::webAddress)
        }
    }
}
