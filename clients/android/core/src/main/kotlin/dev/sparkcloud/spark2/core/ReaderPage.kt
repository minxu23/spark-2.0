package dev.sparkcloud.spark2.core

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** One open article or episode draft. */
class ReaderPage internal constructor(val item: ShelfItem, internal val connection: Connection) {
    /** Where the text lies: the library of this phone or the service. */
    val host: Connection get() = connection
    /** The article as the lists of this phone name it. */
    val listed: ShelfItem get() = if (connection.isLocal || connection.session.library == null) item
        else item.copy(away = if (item.owner == connection.info.member) ShelfItem.Away.OWN else ShelfItem.Away.SHARED)
    val key get() = listed.key

    enum class Pictures { NONE, LOADING, FAILED, READY }

    data class Heading(val block: Int, val level: Int, val title: String)
    /** The screen follows each of them once. */
    class Jump(val section: ReadingSection, val row: Int, /** Somebody wants to see just this, and not only the text again. */ val isAsked: Boolean = false)

    /** What the screen shows as one: a block, or a part of a very long paragraph, which would be slow in one piece. */
    class Row(val block: Int, val part: Part? = null)
    /** [start] counts the characters of the paragraph before it. */
    class Part(val text: ArticleText, val start: Int, val end: Int, val isLast: Boolean)
    class Marked(val highlight: Highlight, val spot: Spot)
    /** Words of one text, counted in characters. */
    data class Range(val path: List<Int>, val start: Int, val end: Int)

    /** What the person marked in one go. Each paragraph has its own highlight, and those that follow each other read as one. */
    class Joined internal constructor(val parts: List<Highlight>, /** The words as they stand now, or as they were kept. */ val quote: String?) {
        /** The last one carries the note. */
        val last get() = parts.last()
        val note get() = last.note
        val ids get() = parts.map { it.id }
    }

    /** What is found out about the blocks only when it is asked for, and holds as long as the text does. */
    internal class Known(private val blocks: Map<ReadingSection, List<ArticleBlock>>) {
        private val passages = mutableMapOf<ReadingSection, List<Passage>>()
        private val places = mutableMapOf<ReadingSection, Map<List<Int>, Int>>()

        fun passages(section: ReadingSection) = passages.getOrPut(section) { Passage.all(blocks[section].orEmpty()) }
        fun place(section: ReadingSection, path: List<Int>) = places.getOrPut(section) { passages(section).withIndex().associate { it.value.path to it.index } }[path]
    }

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
        /** The list of source and days at the start of the text, which stands below the title instead. */
        val origin: OriginLines? = null,
        /** A search led to the thoughts or to a note that is not in the text any more. The screen opens the notes once. */
        val asksNotes: Boolean = false,
        /** A search led to this part of the transcript. */
        val asksWords: Int? = null,
        /** Highlights whose words stand somewhere else since an edit. The person confirms the new place. */
        val moved: Set<String> = emptySet(),
        /** Highlights that cannot be named in the Markdown, or that the service did not take. They stay on this phone. */
        val stuck: Set<String> = emptySet(),
        internal val bilinguals: Map<ReadingSection, Bilingual> = emptyMap(),
        /** The summary that stands folded in front of the text. */
        val digest: Digest? = null,
        /** Blocks of the text that the page leaves out, because it says the same elsewhere. */
        private val said: Set<Int> = emptySet(),
        /** What was just read from the web. It is kept nowhere, so nothing can be marked in it. */
        val isGlance: Boolean = false,
        private val known: Known = Known(blocks),
    ) {
        /** The drafts that have text, in reading order. */
        val sections get() = ReadingSection.entries.filter { !blocks[it].isNullOrEmpty() }
        val current get() = blocks[section].orEmpty()
        val lines get() = rows[section].orEmpty()
        val outline get() = outlines[section].orEmpty()
        /** Null when the text has no translations below its paragraphs. */
        val bilingual get() = bilinguals[section]

        /** The draft that is read as the text. The summary in front of it is no draft of its own on the screen. */
        val text: State get() = if (blocks[ReadingSection.BODY].isNullOrEmpty()) this else at(ReadingSection.BODY)
        /** The same with the summary as the draft in question. */
        val front: State? get() = digest?.let { at(it.section) }

        /** The PDF that this text was taken from. It stands right in front of it, below what the person wrote and what is known of the paper. */
        val paper: String? by lazy {
            val body = blocks[ReadingSection.BODY].orEmpty()
            val place = body.indexOfFirst { it.kind is ArticleBlock.Kind.Image }
            (body.getOrNull(place)?.kind as? ArticleBlock.Kind.Image)?.source?.let(ArticleBlock::attachment)
                ?.takeIf { it.endsWith(".pdf", ignoreCase = true) && place < body.lastIndex && body.take(place).none { block -> block.kind is ArticleBlock.Kind.Heading && digest == null } }
        }

        private fun at(section: ReadingSection) = if (section == this.section) this else copy(section = section)

        /** Whether this block belongs to the summary in front. */
        fun isDigest(block: Int) = digest?.let { it.section == section && block in it.blocks } == true

        /** Whether this block of the draft stands on the page, in its text or in the summary. */
        private fun stands(block: Int, inDigest: Boolean) = if (inDigest) isDigest(block) else !isDigest(block) && (section != ReadingSection.BODY || block !in said)

        /**
         * What stands on the screen of the text, or of the summary in front of it. [start] is a line that begins a row,
         * and [isApart] gives every paragraph a view of its own.
         */
        fun shown(language: Bilingual.Language, start: Int?, isApart: Boolean, inDigest: Boolean = false, hidden: Set<Int> = emptySet()): List<ReadingRow> {
            val both = bilingual
            return ReadingRow.rows(lines, current, start, isApart, { it !in hidden && stands(it, inDigest) && both?.shows(it, language) != false }) { if (language == Bilingual.Language.CHINESE) both?.body(it) else null }
        }

        /** The headings of the text that this choice shows, in its words. Those of the summary are left out. */
        fun outline(language: Bilingual.Language): List<Heading> {
            val outline = outline.filter { stands(it.block, inDigest = false) }
            val both = bilingual ?: return outline
            return outline.mapNotNull { heading ->
                if (both.shows(heading.block, language)) return@mapNotNull heading
                val block = both.visible(heading.block, language)
                val text = both.body(block)?.firstNotNullOfOrNull { inner -> inner.kind.let { (it as? ArticleBlock.Kind.Heading)?.text ?: (it as? ArticleBlock.Kind.Paragraph)?.text } }
                text?.let { Heading(block, heading.level, ArticleText.plain(it)) }
            }
        }

        /** The line to go to when this one is hidden by the choice of the language. */
        fun visible(line: Int, language: Bilingual.Language): Int {
            val block = lines.getOrNull(line)?.block ?: return line
            return bilingual?.visible(block, language)?.takeIf { it != block }?.let { row(section, it) } ?: line
        }

        /** The highlights inside one text on the screen. */
        fun marks(path: List<Int>): List<Marked> = record.highlights.mapNotNull { highlight ->
            spots[highlight.id]?.takeIf { highlight.section == section }?.all?.firstOrNull { it.path == path }?.let { Marked(highlight, it) }
        }

        /** The contiguous meeting facts at the start remain available in the original text. */
        fun meetingDetails(): Map<Int, String> {
            val field = Regex("""(视频链接|链接|时长|播出时间|发言人|演讲者|说明)[：:]\s*(.+)""")
            val details = linkedMapOf<Int, String>()
            for ((index, block) in current.take(10).withIndex()) {
                val kind = block.kind
                if (index == 0 && kind is ArticleBlock.Kind.Heading && kind.text == "整理") continue
                if (kind !is ArticleBlock.Kind.Item || kind.depth != 0) break
                val match = field.matchEntire(ArticleText.plain(kind.text)) ?: break
                if (match.groupValues[1] in listOf("发言人", "演讲者", "时长")) {
                    details[index] = match.groupValues[2]
                }
            }
            // Keep dates, links and other original facts visible. Only these repeated facts collapse.
            return details.takeIf { it.isNotEmpty() && it.size < current.size } ?: emptyMap()
        }

        fun containsMarks(block: Int): Boolean = record.highlights.any { mark ->
            mark.section == section && spots[mark.id]?.all?.any { it.path.firstOrNull() == block } == true
        }

        /** A table can offer a chapter map without changing its underlying block paths. */
        fun reportChapters(path: List<Int>, table: ArticleBlock.Kind.Table): List<Int?> {
            if (path.size != 1 || table.header != listOf("章", "主题", "核心张力") ||
                table.rows.size !in 1..40 || table.rows.any { it.size != 3 } ||
                table.rows.indices.any { row -> (0..2).any { column -> marks(path + row + column).isNotEmpty() } }
            ) return emptyList()

            val chapter = Regex("""第\s*(\d+)\s*章""")
            val visible = lines.mapTo(HashSet()) { it.block }
            val headings = current.mapIndexedNotNull { index, block ->
                val heading = block.kind as? ArticleBlock.Kind.Heading
                if (heading?.level != 2 || index !in visible) null
                else chapter.find(ArticleText.plain(heading.text))?.takeIf { it.range.first == 0 }
                    ?.groupValues?.get(1)?.let { it to index }
            }.groupBy({ it.first }, { it.second })

            val numbers = table.rows.map { chapter.matchEntire(ArticleText.plain(it[0]).trim())?.groupValues?.get(1) }
            val counts = numbers.groupingBy { it }.eachCount()
            return numbers.map { number ->
                if (number != null && counts[number] == 1) headings[number]?.singleOrNull() else null
            }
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

        /** The highlights in the order of the text, joined where one goes on in the next paragraph. */
        val joined: List<Joined> by lazy(LazyThreadSafetyMode.NONE) {
            val groups = mutableListOf<MutableList<Highlight>>()
            for (highlight in highlights) {
                // An older one may lie inside of the last paragraph, and does not end what goes on past it.
                val path = groups.lastOrNull()?.let { spots[it.last().id]?.all?.last()?.path }
                var place = groups.lastIndex
                while (place >= 0 && !goesOn(groups[place].last(), highlight)) place = if (path != null && spots[groups[place][0].id]?.path == path) place - 1 else -1
                if (place >= 0) groups[place] += highlight else groups += mutableListOf(highlight)
            }
            groups.map(::join)
        }

        private fun join(parts: List<Highlight>) = Joined(parts, parts.mapNotNull { spots[it.id]?.quote ?: it.quote }.takeIf { it.isNotEmpty() }?.joinToString("\n"))

        private fun goesOn(one: Highlight, next: Highlight): Boolean {
            // A note ends what was marked in one go. What waits for an answer of the person stays alone.
            if (one.section != next.section || one.note.isNotEmpty() || listOf(one, next).any { it.id in moved || it.doubled }) return false
            val from = spots[one.id]?.all?.last() ?: return false
            val to = spots[next.id]?.takeIf { it.start == 0 } ?: return false
            val blocks = blocks[one.section].orEmpty()
            val all = known.passages(one.section)
            val start = known.place(one.section, from.path) ?: return false
            val end = known.place(one.section, to.path)?.takeIf { it > start } ?: return false
            val low = from.path[0]
            val high = to.path[0]
            // A selection ends at a heading and at a table, so nothing goes on from there.
            if (!ReadingRow.isText(blocks[low]) || !ReadingRow.isText(blocks[high])) return false
            if (from.end != ArticleText.plain(all[start].source).let { it.codePointCount(0, it.length) }) return false
            val between = all.subList(start + 1, end).filter { SparkText.hasVisibleText(ArticleText.plain(it.source)) }.map { it.path[0] }
            if (low in between || high in between) return false
            // Between two paragraphs may stand their translations, between two translations the originals, and an empty paragraph.
            val gap = (low + 1 until high).filter { it in between || !ReadingRow.isText(blocks[it]) }
            val both = bilinguals[one.section]
            return gap.isEmpty() || both != null && listOf(Bilingual.Language.ORIGINAL, Bilingual.Language.CHINESE).any { language -> gap.none { both.shows(it, language) } }
        }

        fun joined(id: String): Joined? = joined.firstOrNull { id in it.ids }

        /** The one that ends here. While its note is not written yet, one that was marked behind it earlier looks like a part of it. */
        fun joinedUpTo(id: String): Joined? = joined(id)?.parts?.let { parts -> join(parts.subList(0, parts.indexOfFirst { it.id == id } + 1)) }

        /** The words that a note on a whole paragraph belongs to. */
        fun quote(mark: ReadingMark): String? = paragraphs[mark.section]?.getOrNull(mark.paragraph)?.let(ArticleText::plain)

        fun footnote(label: String): String? = current.firstNotNullOfOrNull { (it.kind as? ArticleBlock.Kind.Footnote)?.takeIf { note -> note.label == label }?.text }

        /** All notes of this article as Markdown, to copy or to give to another app. Empty when there are none. */
        val notesText: String get() {
            val parts = mutableListOf<String>()
            if (record.reflection.isNotEmpty()) parts += record.reflection
            document?.marks?.forEach { mark -> quote(mark)?.let { parts += "> " + it.replace("\n", "\n> ") }; parts += mark.note }
            for (one in joined) {
                one.quote?.let { parts += "> " + it.replace("\n", "\n> ") }
                if (one.note.isNotEmpty()) parts += one.note
            }
            if (parts.isEmpty()) return ""
            return (listOf("# " + document?.title.orEmpty()) + parts + listOfNotNull(original?.let { "原网页：$it" })).joinToString("\n\n") + "\n"
        }

        internal fun copy(
            document: ReaderDocument? = this.document, loading: Boolean = this.loading, problem: String? = this.problem,
            section: ReadingSection = this.section, pictures: Pictures = this.pictures, files: Map<String, ByteArray> = this.files,
            record: ReadingRecord = this.record, spots: Map<String, Spot> = this.spots, jump: Jump? = this.jump, asksNotes: Boolean = this.asksNotes, asksWords: Int? = this.asksWords,
            moved: Set<String> = this.moved, stuck: Set<String> = this.stuck,
        ) = State(document, loading, problem, section, blocks, rows, outlines, paragraphs, pictures, files, record, spots, jump, original, facts, origin, asksNotes, asksWords, moved, stuck, bilinguals, digest, said, isGlance, known)
    }

    internal val store get() = connection.store
    private val _state = MutableStateFlow(State(record = connection.store.record(item.key)))
    val canCapture get() = connection.isLocal && item.category == "剪藏" && connection.clipper != null

    /** Keep edits, marks and reading coordinates on the original, even for a partial capture. */
    suspend fun saveVersion(address: String, revision: Int, snapshot: PageReader.Page, current: () -> Boolean): String {
        val clipper = connection.clipper
        if (!canCapture || clipper == null) throw LocalLibrary.Problem(LocalLibrary.Problem.Kind.CLOSED)
        return clipper.version(LocalLibrary.Original(item.id, revision, address), snapshot, current)
    }

    val state: StateFlow<State> = _state.asStateFlow()
    /** The first visible row of each draft. */
    private val places = mutableMapOf<ReadingSection, Int>()
    /** The reading state that the service has now. Saving a place does not touch the document on the screen. */
    internal var saved: ReaderDocument? = null
    /** The digest of the text, without its title. */
    internal var digest = ""
        private set
    internal var reporting: Job? = null
    internal var isReporting = false
    val paragraphNotes = ParagraphNotes(this, connection)
    internal fun savedMarks(new: ReaderDocument) {
        saved = null
        _state.update { it.copy(document = new) }
        store.change(item.key, shows = false) { it.of(digest).copy(seen = new.version) }
    }
    internal fun clearReading() {
        reporting?.cancel()
        places.clear()
        gone.clear()
        confirming.clear()
        _state.update { it.copy(record = store.record(item.key), spots = emptyMap(), moved = emptySet(), stuck = emptySet()) }
    }
    /** Whether it is on the screen. */
    var isOpen = false
    /** How many screens show words of this article that somebody may be writing. */
    var writing = 0
        set(count) {
            field = count
            // The notes of the other side waited for that.
            if (count == 0) connection.session.librarySync.value?.soon()
        }
    /** New places that the person confirmed and the service does not know yet. */
    internal val confirming = mutableSetOf<String>()
    /** Why the last reading did not work. */
    internal var failure: ReadingProblem? = null
        private set
    /** Null until the service said it. What others wrote stands in a report too. */
    private var isReport: Boolean? = null
    var history = Remote(connection) { it.history(item.id) }
        private set
    /** Highlights that another device took away while this page was open. Somebody may be writing on one of them. */
    private val gone = mutableMapOf<String, Highlight>()
    /** The last paragraph that was recognized, because a long one takes a while. */
    private var sealed: Pair<String, PassageSeal>? = null
    /** Whether the person may mark this text and write about it here. */
    val canNote get() = !connection.ended && (connection.isLocal || connection.sync.isPossible)
    /** Nothing of it may be shown any more. */
    val hasEnded get() = connection.ended
    internal fun end() { _state.value = State() }
    /** The paragraph at the top of the screen. */
    internal val place: Int? get() = state.value.let { now -> places[now.section]?.let { now.lines.getOrNull(it) }?.let { now.current[it.block].paragraph } }
    /** Set while notes cannot be read or stored. */
    val notesProblem get() = store.problem

    fun place(section: ReadingSection): Int? = places[section]

    /** Another device read on in drafts that are not on the screen. */
    internal fun goesOn(taken: Map<ReadingSection, ReadingPlace>) {
        val now = state.value
        for ((section, place) in taken) block(place, now.paragraphs[section], now.blocks[section])?.let { places[section] = now.row(section, it, place.offset) }
    }

    // A whole table is one paragraph. Only this live reader remembers how far into it we got.
    var tableFraction: Float = 0f
        private set

    fun keepPlace(section: ReadingSection, row: Int, fraction: Float = 0f) {
        tableFraction = fraction.coerceIn(0f, 1f)
        val now = state.value
        if (now.document == null || places[section] == row) return
        places[section] = row
        if (now.section != section) _state.update { it.copy(section = section) }
        val line = now.rows[section]?.getOrNull(row) ?: return
        val paragraph = now.blocks.getValue(section)[line.block].paragraph
        val text = now.paragraphs[section]?.getOrNull(paragraph) ?: return
        val seal = sealed?.takeIf { it.first === text }?.second ?: PassageSeal.of(text).also { sealed = text to it }
        store.change(item.key, shows = false) {
            val new = it.copy(places = it.places + (section to ReadingPlace(paragraph, seal, line.part?.start ?: 0)), section = section, moved = connection.session.now(),
                              part = row.toFloat() / now.rows.getValue(section).size)
            if (connection.isLocal) new.read(if (section == ReadingSection.BODY) ends(now).getOrElse(line.block) { 1.0 } else 0.0) else new.of(digest).copy(seen = (saved ?: now.document).version, unsent = connection.sync.isOn)
        }
        if (!connection.isLocal) reportSoon()
    }

    /** For the person's other devices. The later one counts there, so this is always later than what came from them. */
    private fun ReadingRecord.read(fraction: Double): ReadingRecord {
        val now = connection.session.now()
        val prior = personalReading?.takeIf { it.isValid(now) }?.updated ?: 0
        return copy(personalReading = MacShare.Reading(fraction, maxOf(now * 1000, prior + 1)), pendingReading = true)
    }

    private var measured: Pair<List<ArticleBlock>, List<Double>>? = null

    /** How much of the text has been read at the end of each block, as the Mac and the iPhone count it: by the characters of the original. */
    private fun ends(now: State): List<Double> {
        val blocks = now.blocks[ReadingSection.BODY].orEmpty()
        measured?.let { (of, ends) -> if (of === blocks) return ends }
        fun words(block: ArticleBlock): String = when (val kind = block.kind) {
            is ArticleBlock.Kind.Heading -> ArticleText.plain(kind.text)
            is ArticleBlock.Kind.Paragraph -> ArticleText.plain(kind.text)
            is ArticleBlock.Kind.Item -> ArticleText.plain(kind.text)
            is ArticleBlock.Kind.Footnote -> ArticleText.plain(kind.text)
            is ArticleBlock.Kind.Code -> kind.text
            is ArticleBlock.Kind.Formula -> kind.text
            is ArticleBlock.Kind.Quote -> kind.blocks.joinToString("\n", transform = ::words)
            is ArticleBlock.Kind.Table -> (kind.header + kind.rows.flatten()).joinToString("", transform = ArticleText::plain)
            is ArticleBlock.Kind.Image, ArticleBlock.Kind.Rule -> ""
        }
        var total = 0
        val sums = blocks.mapIndexed { index, block ->
            if (now.bilinguals[ReadingSection.BODY]?.shows(index, Bilingual.Language.ORIGINAL) != false) total += maxOf(24, words(block).trimSpaces().length)
            total
        }
        return sums.map { it.toDouble() / maxOf(1, total) }.also { measured = blocks to it }
    }

    /** Another device of the person read on. Its place is known by how much lies above it only. */
    private var restored: MacShare.Reading? = null

    private fun restore(now: State, record: ReadingRecord): Int? {
        val reading = record.personalReading?.takeIf { connection.isLocal && record.section == null && it.isValid(connection.session.now()) && it != restored } ?: return null
        val ends = ends(now)
        if (ends.isEmpty()) return null
        restored = reading
        return now.row(ReadingSection.BODY, ends.indexOfFirst { it >= reading.fraction }.takeIf { it >= 0 } ?: ends.lastIndex).also { places[ReadingSection.BODY] = it }
    }

    fun show(section: ReadingSection) {
        if (section in state.value.sections) _state.update { it.copy(section = section) }
    }

    data class ReportReturn(val section: ReadingSection, val table: Int, val chapter: Int)
    private val _reportReturn = MutableStateFlow<ReportReturn?>(null)
    val reportReturn = _reportReturn.asStateFlow()

    private val _openedReport = MutableStateFlow<Pair<ReadingSection, Int>?>(null)
    val openedReport = _openedReport.asStateFlow()

    fun reopenReport(target: ReportReturn) {
        go(target.section, target.table)
        _openedReport.value = target.section to target.table
    }

    fun showReport(section: ReadingSection, block: Int, show: Boolean) {
        _openedReport.value = if (show) section to block else null
    }

    fun goFromReport(section: ReadingSection, table: Int, chapter: Int) {
        go(section, chapter)
        _reportReturn.value = ReportReturn(section, table, chapter)
    }

    fun go(section: ReadingSection, block: Int, offset: Int = 0) {
        if (state.value.blocks[section]?.indices?.contains(block) != true) return
        _reportReturn.value = null
        _openedReport.value = null
        val row = state.value.row(section, block, offset)
        places[section] = row
        _state.update { it.copy(section = section, jump = Jump(section, row, isAsked = true)) }
    }

    /** Goes to the paragraph with these words, which another copy of the article may count differently. False when it is not here. */
    fun goTo(words: String): Boolean {
        val now = state.value
        val paragraph = now.paragraphs[ReadingSection.BODY].orEmpty().indexOfFirst { ArticleText.plain(it) == words }
        val block = now.blocks[ReadingSection.BODY].orEmpty().indexOfFirst { it.paragraph == paragraph }
        if (paragraph < 0 || block < 0) return false
        go(ReadingSection.BODY, block)
        return true
    }

    /** The source of the paragraph that holds a highlight. Only the text itself can be shared with others. */
    fun paragraph(highlight: Highlight): String? =
        if (highlight.section != ReadingSection.BODY || highlight.id !in state.value.spots) null else state.value.paragraphs[ReadingSection.BODY]?.getOrNull(highlight.paragraph)

    /** The screen went there. Coming back to the page must not lead there again. */
    fun followed(jump: Jump) {
        if (state.value.jump === jump) tableFraction = 0f
        _state.update { if (it.jump === jump) it.copy(jump = null) else it }
    }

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
        // A highlight is found by itself, without any words.
        if (words.isEmpty && hit?.mark == null) return
        val now = state.value
        when (hit?.place) {
            ShelfHit.Place.REFLECTION -> _state.update { it.copy(asksNotes = true) }
            ShelfHit.Place.TRANSCRIPT -> _state.update { it.copy(asksWords = hit.part) }
            // The article opens where it was left.
            ShelfHit.Place.TAG -> Unit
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
        read()
        val document = state.value.document ?: return
        if (connection.isLocal || state.value.problem != null) return
        if ((isReport == null || connection.session.offline.on.value) && item.kind == ResourceKind.DOC && document.owner == connection.info.member) isReport = try {
            connection.info.reports.version == 1 && connection.client.isReport(item.id)
        } catch (_: ReadingProblem) { null }
        // Some of its words may belong to others, who can take them back.
        if (isReport == true) {
            store.dropQuotes(item.key)
            history.load()
        }
        if (!connection.ended && state.value.document === document && item.kind == ResourceKind.DOC) {
            when {
                document.owner != connection.info.member || isReport == true -> connection.session.offline.remove(item.id)
                isReport == false -> connection.session.offline.keep(connection, document)
                // The service did not say. The copy that was allowed before stays as it is.
                else -> {}
            }
        }
        connection.session.opened(this, document, isReport == true)
        connection.sync.settle(item.key, this)
    }

    /** The article changed. An answer that is on its way may still have the earlier text. */
    internal suspend fun renew() {
        arriving?.join()
        open()
    }

    private var arriving: Job? = null

    /** Whoever comes while the text is on its way waits for the same one. */
    internal suspend fun read() {
        if (connection.ended) return
        (arriving?.takeIf { it.isActive } ?: connection.session.scope.launch { fetch() }.also { arriving = it }).join()
    }

    private suspend fun fetch() {
        _state.update { it.copy(loading = true, problem = null) }
        failure = null
        try {
            val snapshot = saved ?: state.value.document
            var offline = false
            val new = try { connection.client.reader(item.key) } catch (problem: ReadingProblem) {
                if (connection.isLocal || !(problem.kind == ReadingProblem.Kind.UNREACHABLE || problem.isLost)) throw problem
                val cached = connection.session.offline.read(connection, item.key) ?: throw problem
                // A failed cache refresh must never roll an already open document back.
                if (snapshot != null && snapshot.rev > cached.rev) {
                    _state.update { it.copy(problem = "网络不可用，保留当前正文。") }
                    return
                }
                offline = true
                cached
            }
            if (offline) _state.update { it.copy(problem = "正在阅读离线副本。") }
            if ((saved ?: state.value.document) !== snapshot) return
            val old = state.value.document
            if (new == (saved ?: old)) {
                restore(state.value, store.record(item.key))?.let { row ->
                    _state.update { it.copy(section = ReadingSection.BODY, jump = Jump(ReadingSection.BODY, row)) }
                }
                return
            }
            val record = store.record(item.key)
            val (next, digest) = withContext(connection.session.background) { parsed(new, record) to fingerprint((new.summary + "\u0000" + new.body).toByteArray()) }
            // The place of another device counts when it read later.
            val follows = !connection.isLocal && isLaterElsewhere(new, digest, record)
            if (connection.ended) return
            if ((saved ?: state.value.document) !== snapshot) return
            val changed = old != null && old.rev != new.rev
            val now = state.value
            // Where the person is in the earlier text, or was the last time.
            val kept = if (changed || old == null) store.record(item.key) else null
            if (changed) places.clear()
            kept?.places?.forEach { (section, place) -> block(place, next.paragraphs[section], next.blocks[section])?.let { places[section] = next.row(section, it, place.offset) } }
            // Without a place of this phone, start where another device stopped.
            val wanted = if (follows) new.section else if (old != null) now.section else record.section ?: new.section
            val section = if (wanted in next.sections) wanted else next.sections.firstOrNull() ?: ReadingSection.BODY
            if ((follows || old == null && record.places.isEmpty()) && section == new.section) {
                val block = next.blocks.getValue(section).indexOfFirst { it.paragraph >= new.paragraph }
                if (new.paragraph > 0 && block >= 0) places[section] = next.row(section, block) else if (follows) places.remove(section)
            }
            val elsewhere = restore(next, store.record(item.key))
            saved = null
            this.digest = digest
            if (changed) {
                confirming.clear()
                isReport = null
                history = Remote(connection) { it.history(item.id) }
            }
            _state.value = next.copy(section = if (elsewhere != null) ReadingSection.BODY else section, loading = true, pictures = if (changed) Pictures.NONE else now.pictures, files = if (changed) emptyMap() else now.files,
                                     jump = if (elsewhere != null && old != null) Jump(ReadingSection.BODY, elsewhere) else if (changed || follows && old != null) Jump(section, places[section] ?: 0).takeIf { follows || section in places } else null,
                                     // What the service said about a place holds as long as the text does.
                                     spots = if (changed || old == null) next.spots else next.spots + now.spots.filterKeys { id -> record.highlights.any { it.id == id && it.agreed != null } },
                                     moved = if (changed) emptySet() else now.moved, stuck = if (changed) emptySet() else now.stuck)
            // Something may have been marked while the new text was read.
            refresh()
            if (offline) _state.update { it.copy(problem = "正在阅读离线副本。") }
            followSought()
        } catch (problem: ReadingProblem) {
            failure = problem
            failed(problem)
        } finally {
            _state.update { it.copy(loading = false) }
        }
    }

    /** The number of the service tells that another device moved, but not whether this phone went on after that. */
    private suspend fun isLaterElsewhere(new: ReaderDocument, digest: String, record: ReadingRecord): Boolean {
        // Every text has its own count.
        val isSame = record.text == null || record.text == digest
        val shown = if (this.digest == digest) (saved ?: state.value.document)?.version ?: 0 else 0
        if (new.version <= maxOf(if (isSame) record.seen else 0, shown)) return false
        // The place that this phone reported itself, although the reply was lost.
        if (isSame && record.reported == SentPlace(new.section, new.paragraph)) return false
        val moved = record.moved ?: return true
        if (!connection.info.continuity.hasRecent) return true
        val recent = try { connection.client.recent() } catch (_: ReadingProblem) { return true }
        return recent.firstOrNull { it.target.kind == item.kind.key && it.target.id == item.id }?.let { it.confirmedAt > moved } ?: true
    }

    private fun parsed(new: ReaderDocument, record: ReadingRecord): State {
        val texts = mapOf(ReadingSection.SUMMARY to new.summary, ReadingSection.BODY to new.body)
        val blocks = texts.mapValues { ArticleBlock.parse(it.value, new.title) }
        val digest = Digest.of(blocks)
        val original = original(new.body)
        val facts = ArticleFacts.of(new.body).let { ArticleFacts(new.author ?: it.author, new.published ?: it.published, new.seconds ?: it.seconds) }
        val body = blocks[ReadingSection.BODY].orEmpty()
        val spots = located(record.highlights, blocks)
        val marked = record.highlights.filter { it.section == ReadingSection.BODY }.flatMapTo(HashSet()) { spots[it.id]?.all.orEmpty().map { spot -> spot.path.first() } }
        val said = Digest.said(body, digest, facts, original)
        // Never a page that is left without any words.
        val origin = OriginLines.of(body, marked)?.takeIf { said.size + it.hidden.size + (digest?.takeIf { one -> one.section == ReadingSection.BODY }?.blocks?.count() ?: 0) < body.size }
        return State(new, digest = digest, said = said + origin?.hidden.orEmpty(), origin = origin, blocks = blocks, rows = blocks.mapValues { rows(it.value) }, outlines = blocks.mapValues { headings(it.value) }, paragraphs = texts.mapValues { SparkText.paragraphs(it.value) },
                     bilinguals = blocks.mapNotNull { (section, all) -> Bilingual.of(all)?.let { section to it } }.toMap(),
                     record = record, spots = spots, original = original, facts = facts)
    }

    /** The text of the original page as it stands on the web now. */
    suspend fun glance(page: PageReader.Page): State = withContext(connection.session.background) {
        val blocks = mapOf(ReadingSection.BODY to ArticleBlock.parse(page.text, page.title))
        State(blocks = blocks, rows = blocks.mapValues { rows(it.value) }, outlines = blocks.mapValues { headings(it.value) }, facts = page.facts, files = page.files.associate { it.name to it.data }, pictures = Pictures.READY, isGlance = true)
    }

    internal fun located(highlights: List<Highlight>, blocks: Map<ReadingSection, List<ArticleBlock>>) =
        highlights.groupBy { it.section }.flatMap { (section, group) -> Highlight.locate(group, blocks[section].orEmpty()).entries }.associate { it.toPair() }

    /** Takes over what was changed in the reading state. */
    internal fun refresh() {
        val now = state.value
        val record = store.record(item.key)
        if (record.highlights == now.record.highlights) return _state.update { it.copy(record = record) }
        val known = record.highlights.filter { it.id in now.spots }.associate { it.id to now.spots.getValue(it.id) }
        // Only another device can have done that. What the person takes away here is forgotten in `removeHighlight`.
        now.record.highlights.filter { one -> record.highlights.none { it.id == one.id } }.forEach { gone[it.id] = it }
        val fresh = record.highlights.filter { one -> now.record.highlights.none { it.id == one.id } && one.id !in known }
        _state.update { it.copy(record = record, spots = known + located(fresh, now.blocks)) }
    }

    /** Shows where the service sees the marks. */
    internal fun placed(spots: Map<String, Spot>, moved: Set<String>) = _state.update { it.copy(record = store.record(item.key), spots = spots, moved = moved - confirming) }
    internal fun stuck(ids: Collection<String>) = _state.update { it.copy(stuck = it.stuck + ids) }
    internal fun confirmed(ids: Collection<String>) {
        confirming -= ids.toSet()
        _state.update { it.copy(moved = it.moved - ids.toSet()) }
    }

    /** Nothing of it stays readable, as the service does not list it any more. */
    internal fun hide() {
        history = Remote(connection) { it.history(item.id) }
        reporting?.cancel()
        places.clear()
        confirming.clear()
        gone.clear()
        saved = null
        isReport = null
        _state.value = State(problem = MobileSession.message(ReadingProblem(ReadingProblem.Kind.REFUSED, 404)), record = store.record(item.key))
    }

    internal suspend fun failed(problem: ReadingProblem) {
        // The next connection of the same account has the notes by now.
        if (connection.ended) return
        val words = MobileSession.message(problem)
        if (problem.hidesContent) {
            history = Remote(connection) { it.history(item.id) }
            // Nothing of it may stay readable.
            reporting?.cancel()
            places.clear()
            confirming.clear()
            gone.clear()
            saved = null
            isReport = null
            // Thirty days are over, but the access to the article is not.
            if (!connection.isLocal && item.kind == ResourceKind.DOC) connection.session.offline.remove(item.id)
            if (!connection.isLocal && !problem.isExpiry) store.dropQuotes(item.key)
            _state.value = State(problem = words, record = store.record(item.key))
            connection.forget(item.key)
        } else {
            _state.update { it.copy(problem = words) }
        }
        connection.session.check(problem, connection)
    }

    // Highlights, notes and choices

    /** Marks characters of one text on the screen. The same ones again give the highlight that is there. */
    fun highlight(path: List<Int>, start: Int, end: Int): String? = highlight(listOf(Range(path, start, end))).lastOrNull()

    /**
     * Marks words in several texts at once, one highlight for each of them, so other devices need to know nothing new.
     * Returns them in the order of the text. Empty when nothing was kept.
     */
    fun highlight(ranges: List<Range>, section: ReadingSection = state.value.section): List<String> {
        if (!canNote) return emptyList()
        val now = state.value.copy(section = section)
        val passages = Passage.all(now.current).associateBy { it.path }
        val time = connection.session.now()
        val ids = mutableListOf<String>()
        val new = mutableMapOf<Highlight, Spot>()
        for ((path, start, end) in ranges) {
            now.marks(path).firstOrNull { it.spot.start == start && it.spot.end == end }?.let { ids += it.highlight.id; continue }
            val passage = passages[path] ?: continue
            val text = ArticleText.plain(passage.source).points()
            if (start < 0 || start >= end || end > text.size) continue
            val quote = text.text(start, end)
            if (!SparkText.hasVisibleText(quote)) continue
            val made = Highlight(section = now.section, paragraph = passage.paragraph, leaf = passage.leaf, start = start, seal = PassageSeal.of(text, start, end),
                                 quote = quote.takeIf { keepsWords }, created = time, updated = time)
            new[made] = Spot(path, start, end, quote)
            ids += made.id
        }
        if (new.isEmpty()) return ids
        if (!store.change(item.key) { it.copy(highlights = it.highlights + new.keys) }) return emptyList()
        _state.update { it.copy(record = store.record(item.key), spots = it.spots + new.map { (made, spot) -> made.id to spot }) }
        return ids
    }

    /** Words that the person selected, with the sources of the paragraphs from the first to the last of them. */
    class Selected(val paragraphs: List<String>, val words: String, /** They lie in one paragraph and follow each other. */ val isOne: Boolean)

    fun selected(ranges: List<Range>, section: ReadingSection = state.value.section): Selected? {
        val now = state.value.copy(section = section)
        val passages = Passage.all(now.current).associateBy { it.path }
        val found = ranges.mapNotNull { (path, start, end) ->
            val passage = passages[path] ?: return@mapNotNull null
            val text = ArticleText.plain(passage.source).points()
            if (start < 0 || start >= end || end > text.size) null else passage.paragraph to text.text(start, end)
        }
        if (found.none { SparkText.hasVisibleText(it.second) }) return null
        val all = now.paragraphs[section] ?: return null
        val span = found.minOf { it.first }..found.maxOf { it.first }
        return if (span.last !in all.indices) null else Selected(all.slice(span), found.joinToString("\n") { it.second }, found.size == 1)
    }

    /** The words of other people never reach the disk. A report of this person may quote them. */
    val canEditServiceArticle: Boolean get() =
        !connection.isLocal && !connection.ended && connection.session.connection.value === connection &&
            connection.info.mayWrite && item.kind == ResourceKind.DOC &&
            state.value.document?.owner == connection.info.member &&
            (connection.info.reports.version != 1 || isReport == false)

    fun serviceEditor(): DocumentEditor? = connection.session.library?.takeIf { canEditServiceArticle }
        ?.let { DocumentEditor(item.id, connection, it, remote = true) }

    internal val keepsWords get() = connection.isLocal || state.value.document?.owner == connection.info.member && (item.kind != ResourceKind.DOC || connection.info.reports.version != 1 || isReport == false || isReport == null && item.key in connection.sync.own)

    fun setNote(id: String, text: String) = change { record ->
        val note = SparkText.fitting(text, (record.highlights.firstOrNull { it.id == id } ?: gone[id])?.note.orEmpty(), Highlight.NOTE_LIMIT)
        // Another device took it away while the person was writing. The words count.
        val lost = gone.remove(id)?.takeIf { old -> note.isNotEmpty() && note != old.note && record.highlights.none { it.id == id } }?.copy(note = note, updated = connection.session.now(), agreed = null, sent = null)
        // Whoever edits one of two copies has looked at them.
        record.copy(highlights = record.highlights.map { if (it.id == id && it.note != note) it.copy(note = note, updated = connection.session.now(), doubled = false) else it } + listOfNotNull(lost))
    }

    /** Returns what was taken away, so that the person can put it back. */
    fun removeHighlight(id: String): Highlight? {
        val old = store.record(item.key).highlights.firstOrNull { it.id == id } ?: return null
        val isDone = change { record ->
            val notes = listOfNotNull(old.agreed, old.sent)
            record.copy(highlights = record.highlights.filter { it.id != id }, removed = if (notes.isEmpty()) record.removed else record.removed + (old.key to notes))
        }
        gone.remove(id)
        return old.takeIf { isDone }
    }

    /** Takes away all that was marked in one go. */
    fun removeHighlights(ids: List<String>): List<Highlight> = ids.mapNotNull(::removeHighlight)

    fun putBack(highlight: Highlight) = change { record ->
        // The removal may have reached the service or be on its way, so this counts as a new one.
        if (record.highlights.any { it.id == highlight.id }) record else record.copy(highlights = record.highlights + highlight.copy(agreed = null, sent = null), removed = record.removed - highlight.key)
    }

    fun setReflection(text: String) = change {
        // What is written after that is the person's own.
        it.copy(reflection = SparkText.fitting(text, it.reflection, ReadingRecord.REFLECTION_LIMIT), reflectionOrigin = it.reflectionOrigin.takeIf { SparkText.hasVisibleText(text) })
    }

    private fun change(edit: (ReadingRecord) -> ReadingRecord): Boolean {
        if (!canNote) return false
        return store.change(item.key, edit = edit).also { refresh() }
    }

    /** It was in front of somebody for [ReadingRecord.STAY], which makes it one that was read, for a report on that. */
    fun stayed() { if (!connection.ended && state.value.document != null) store.change(item.key, shows = false) { it.copy(stayed = connection.session.now()) } }

    /** The end of the text came on the screen. */
    fun reachedEnd() {
        if (canNote && state.value.document != null && store.record(item.key).read == null && connection.merged(item).read != true) connection.set(ReadingFlag.READ, true, item.key)
    }

    // Pictures

    val canRemovePictures get() = connection.isLocal && item.kind == ResourceKind.DOC && state.value.document != null

    class PictureNotice internal constructor(internal val removed: LocalLibrary.RemovedPicture? = null, val problem: String? = null) {
        val canUndo get() = removed != null
    }
    private val _pictureNotice = MutableStateFlow<PictureNotice?>(null)
    val pictureNotice = _pictureNotice.asStateFlow()

    suspend fun removePicture(source: String) {
        if (!canRemovePictures) return
        val old = state.value
        val removed = try {
            connection.library!!.removePicture(item.id, source) ?: return
        } catch (_: LocalLibrary.Problem) {
            _pictureNotice.value = PictureNotice(pictureNotice.value?.removed, "图片没有删掉，请检查剩余空间后重试。")
            return
        }
        _pictureNotice.value = PictureNotice(removed)
        pictureChanged(old, removed.after)
    }

    suspend fun restorePicture() {
        val removed = pictureNotice.value?.removed ?: return
        val old = state.value
        val restored = try {
            connection.library!!.restorePicture(removed)
        } catch (_: LocalLibrary.Problem) {
            _pictureNotice.value = PictureNotice(removed, "没有撤销成功，请重试。")
            return
        }
        _pictureNotice.value = if (restored) null else PictureNotice(problem = "这篇之后又改过，不能撤销。")
        if (restored) pictureChanged(old, removed.before)
    }

    suspend fun forgetRemovedPicture() {
        if (pictureNotice.value == null) return
        _pictureNotice.value = null
        connection.library?.letGo(item.id)
    }

    private suspend fun pictureChanged(old: State, body: String) {
        // Local documents put the entire text in BODY. Pictures do not count as passages.
        if (old.spots.isNotEmpty()) {
            val moved = withContext(connection.session.background) {
                val before = Passage.all(old.blocks[ReadingSection.BODY].orEmpty())
                val after = Passage.all(ArticleBlock.parse(body, old.document!!.title))
                if (before.map { it.source } == after.map { it.source })
                    before.indices.associate { before[it].path to after[it] }
                else emptyMap()
            }
            store.change(item.key) { record ->
                record.copy(highlights = record.highlights.map { mark ->
                    val place = old.spots[mark.id]?.let { moved[it.path] }
                    if (place == null || mark.section != ReadingSection.BODY) mark
                    else mark.copy(paragraph = place.paragraph, leaf = place.leaf)
                })
            }
        }
        connection.changed(item.id)
    }

    /** Attachments come with the whole document, up to about 14 MB, so only an article with pictures asks for them. */
    suspend fun loadPictures() { if (hasPicture { ArticleBlock.attachment(it) != null }) loadFiles() }

    /** The digests of the files, which take a while for a large one. */
    private var sums = emptyMap<String, String>()

    fun page(name: String): Int = state.value.record.pages[sums[name]] ?: 0

    fun keepPage(name: String, page: Int) {
        val file = sums[name] ?: return
        if (state.value.record.pages[file] ?: 0 == page) return
        // The time of the last reading stays, which decides between the places of two devices.
        store.change(item.key, shows = false) { it.copy(pages = it.pages + (file to page)) }
        _state.update { it.copy(record = store.record(item.key)) }
    }

    /** All that came with the article, also what its text does not name. */
    suspend fun loadFiles() {
        val before = state.value
        val document = before.document ?: return
        if (connection.ended || item.kind != ResourceKind.DOC || before.pictures !in listOf(Pictures.NONE, Pictures.FAILED)) return
        _state.update { it.copy(pictures = Pictures.LOADING) }
        try {
            val found = connection.client.attachments(document.id, document.rev)
            val digests = withContext(connection.session.background) { found.filterKeys { it.endsWith(".pdf", ignoreCase = true) }.mapValues { fingerprint(it.value) } }
            if (connection.ended || state.value.document?.rev != document.rev) return
            sums = digests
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
