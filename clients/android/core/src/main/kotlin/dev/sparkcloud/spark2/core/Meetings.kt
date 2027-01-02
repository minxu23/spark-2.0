package dev.sparkcloud.spark2.core

import java.time.Instant
import java.time.ZoneId

/** What a page about a meeting or a programme is. A talk or an episode has none of these. */
enum class MeetingRole {
    /** 「大会总结」 or 「节目总结」. */
    OVERVIEW,
    /** The list of all talks, and other pages about the whole. */
    INDEX,
    /** What several talks or episodes say about one theme. */
    THEME;

    /** As the Mac and the iPhone write it. */
    val word get() = name.lowercase()

    companion object {
        fun of(word: String?) = entries.firstOrNull { it.word == word }
    }
}

/** One talk of a meeting or one episode of a programme, as the pages 「会议」 and 「播客」 show it. */
data class Talk(
    val item: ShelfItem,
    /** Without the name of the meeting at the end. */
    val title: String,
    /** Who presents it, where the title says so. */
    val by: String = "",
    val track: String? = null, val number: Int? = null, val role: MeetingRole? = null,
    /** 0 where nobody says. */
    val seconds: Int = 0,
    /** When it was published, or came. */
    val moment: Long, val updated: Long, val isShort: Boolean = false,
) {
    val key get() = item.key
}

/** All talks of one meeting, or all episodes of one programme. As `Gathering` in `Meetings.swift`. */
data class Gathering(
    /** Empty for what names no meeting. */
    val name: String,
    /** A meeting by the number in its list, then by date. A programme the newest first. */
    val talks: List<Talk>,
    /** Short videos, which a programme keeps apart. */
    val shorts: List<Talk> = emptyList(),
    /** The summary of a meeting or a programme, which is none of its talks. */
    val overview: Talk? = null,
    /** The first sentence of what a meeting was about, from its summary. */
    val about: String = "",
    /** Other pages about it. */
    val pages: List<Talk> = emptyList(),
    /** What several episodes of a programme say about one theme, which is no episode of it. */
    val roundups: List<Talk> = emptyList(),
    val introduction: Introduction = Introduction(),
    val aliases: Set<String> = emptySet(),
    val media: MediaSource = MediaSource(name),
) {
    val heldOrder = introduction.order(name)
    val whenAndWhere get() = listOf(introduction.date(name), introduction.place).filter(String::isNotBlank).joinToString(" · ")
    val title get() = if (name == "${media.series} ${media.year}") media.title else name.ifEmpty { "未归类" }
    val all get() = talks + shorts + roundups + pages + listOfNotNull(overview)
    val first get() = talks.ifEmpty { all }.minOfOrNull { it.moment } ?: 0
    val last get() = talks.ifEmpty { all }.maxOfOrNull { it.moment } ?: 0
    val updated get() = all.maxOfOrNull { it.updated } ?: 0

    /** The episode that the card shows. */
    val latest get() = talks.firstOrNull()

    /** The tracks, the ones with the most talks first. */
    val tracks: List<Pair<String, List<Talk>>>
        get() = talks.filter { it.track != null }.groupBy { it.track!! }.toList().sortedWith(compareByDescending<Pair<String, List<Talk>>> { it.second.size }.thenBy { it.first })

    fun editionsIn(meetings: List<Gathering>): List<Gathering> {
        if (media.year.isBlank() || name.isBlank() || media.series.isBlank()) return emptyList()
        return meetings.filter { it.media.series == media.series && it.media.year.isNotBlank() }
            .sortedByDescending { it.media.year }
    }

    fun episodeMaterials(query: String): List<Talk> =
        (talks + shorts + roundups).filter { it.item.canBeMaterial && it.title.contains(query.trim(), ignoreCase = true) }
            .distinctBy { it.item.id }.sortedWith(MediaArchive.newestFirst)

    fun materials(query: String): List<Talk> =
        (if (query.isBlank()) talks else found(query)).filter { it.item.canBeMaterial }.distinctBy { it.item.id }

    /** What a search in a meeting finds. */
    fun found(words: String): List<Talk> = words.trim().let { wanted ->
        if (wanted.isEmpty()) emptyList() else talks.filter { talk -> listOf(talk.title, talk.by, talk.track.orEmpty()).any { it.contains(wanted, ignoreCase = true) } }
    }

    /** Pages about the whole meeting, among them those of a track that no talk has. */
    val previousOverviews get() = pages.filter { it.role == MeetingRole.OVERVIEW && it.track == null }
    val general: List<Talk> get() = talks.mapNotNullTo(HashSet()) { it.track }.let { used -> pages.filter { (it.track == null && it.role != MeetingRole.OVERVIEW) || (it.track != null && it.track !in used) } }

    private fun date(moment: Long, zone: ZoneId) = Instant.ofEpochSecond(moment).atZone(zone).toLocalDate()

    /** What stands under the name of a programme: when the latest issue came. Short videos do not count. */
    fun showWords(now: Long, zone: ZoneId = ZoneId.systemDefault()): String = latest?.let { talk ->
        val day = date(talk.moment, zone)
        val year = if (day.year == date(now, zone).year) "" else "${day.year}年"
        "$year${day.monthValue}月${day.dayOfMonth}日更新。"
    }.orEmpty()

    /** How many talks a meeting has and what it was about, the longer paragraph first. The card takes the first that stands in two lines. */
    fun meetingWords(): List<String> {
        val count = "收录${talks.size}个议题。"
        val date = introduction.date(name).let { if (it.isBlank()) "" else "$it。" }
        val lead = introduction.about.let { if (it.isBlank()) "" else "$it，" }
        val focus = if (talks.size > 1) introduction.focus.ifBlank { about } else ""
        return listOf(lead + count + focus + date, lead + count + date, count + date).distinct()
    }

    fun showDescriptions(now: Long): List<String> {
        val date = showWords(now)
        val lead = introduction.about
        return listOf(lead + introduction.topics + date, lead + date, date).filter(String::isNotBlank).distinct()
    }
}

object Gatherings {
    /** What one article brings. */
    internal data class Piece(
        val item: ShelfItem, val link: String?, val seconds: Int, val published: Long?, val updated: Long, val track: String?, val number: Int?,
        /** The summary of a meeting or a programme. */ val isSummary: Boolean,
        /** What Spark 1.0 wrote about one theme of several episodes. */ val isRoundup: Boolean = false,
        val about: String = "",
        /** What the Mac says it is. Nil for what it says nothing about. */ val role: MeetingRole? = null,
    )

    // Collapse cross-source copies in the presentation only. Every annotated copy stays reachable.
    private fun mergeCopies(group: List<Piece>, name: String): List<Piece> {
        if (group.map { it.item.source }.distinct().size < 2) return group
        return group.groupBy { said(it.item.title).first }.values.flatMap { copies ->
            // Multiple talks under one name make the cross-source match ambiguous.
            if (copies.size < 2 || copies.map { it.item.source }.distinct().size != copies.size) return@flatMap copies
            val ordered = copies.sortedWith(compareByDescending<Piece> { it.item.notes ?: 0 }
                .thenBy { it.item.source != name }.thenBy { it.item.id })
            val first = ordered.first()
            val row = first.item.copy(read = copies.any { it.item.read == true },
                starred = copies.any { it.item.starred == true }, later = copies.any { it.item.later == true })
            listOf(first.copy(item = row)) + ordered.drop(1).filter { (it.item.notes ?: 0) > 0 }
        }
    }

    internal fun make(pieces: List<Piece>, category: String, written: Introductions = Introductions()): List<Gathering> {
        val meetings = category == "会议"
        val merged = if (meetings) written.merged else emptyMap()
        val aliases = merged.keys.groupBy { merged.getValue(it) }
        val introductions = if (meetings) written.meetings else written.shows
        return pieces.groupBy { piece ->
            val raw = piece.item.source.orEmpty()
            val alias = merged[raw]
            MediaSource.of(alias ?: raw, meetings, if (alias != null || raw in aliases) "" else piece.item.id)
        }.map { (media, original) ->
            val names = original.map { it.item.source.orEmpty().let { source -> merged[source] ?: source } }.distinct().sorted()
            val name = names.singleOrNull()?.takeIf { it.isNotEmpty() && '/' !in it && MediaSource.of(it, meetings) == media } ?: listOf(media.series, media.year).filter(String::isNotEmpty).joinToString(" ")
            val otherNames = (names + names.flatMap { aliases[it].orEmpty() }).filter(String::isNotBlank).toSet() - name
            val group = if (names.any { it in aliases }) mergeCopies(original, name) else original
            val talks = mutableListOf<Talk>()
            val shorts = mutableListOf<Talk>()
            val pages = mutableListOf<Talk>()
            val roundups = mutableListOf<Talk>()
            val overviews = mutableListOf<Pair<Talk, String>>()
            for (piece in group) {
                val role = when {
                    meetings && piece.role != null -> piece.role
                    piece.isSummary || meetings && piece.item.title.startsWith("大会总结") -> MeetingRole.OVERVIEW
                    !meetings && (piece.role == MeetingRole.THEME || piece.isRoundup) -> MeetingRole.THEME
                    else -> null
                }
                val (title, by) = if (meetings && role == null) said(piece.item.title) else piece.item.title to ""
                val talk = Talk(piece.item, title, by, piece.track?.ifEmpty { null }, piece.number, role, maxOf(0, piece.seconds), piece.published ?: piece.updated, piece.updated,
                                isShort = !meetings && name.isNotEmpty() && isShort(piece.link, piece.seconds))
                when {
                    role == MeetingRole.OVERVIEW && talk.track == null -> overviews += talk to piece.about
                    role == MeetingRole.THEME && !meetings -> roundups += talk
                    role != null -> pages += talk
                    talk.isShort -> shorts += talk
                    else -> talks += talk
                }
            }
            val newest = compareByDescending<Talk> { it.moment }.thenBy { it.item.id }
            val listed = compareBy<Talk>({ it.number ?: Int.MAX_VALUE }, { it.moment }, { it.title }, { it.item.id })
            val summaries = overviews.sortedWith { one, other -> newest.compare(one.first, other.first) }
            // A second overview is one more page about the meeting.
            pages += summaries.drop(1).map { it.first }
            Gathering(name, talks.sortedWith(if (meetings) listed else newest), shorts.sortedWith(newest), summaries.firstOrNull()?.first,
                      summaries.firstOrNull()?.second.orEmpty(), pages.sortedWith(listed), roundups.sortedWith(newest),
                      introductions[name] ?: names.firstNotNullOfOrNull { introductions[it] } ?: Introduction(), otherNames, media)
        }
            // What names none stands at the end.
            .sortedWith(compareBy<Gathering> { it.name.isEmpty() }.thenByDescending { if (meetings) it.heldOrder else 0 }
                .thenByDescending { if (meetings && it.heldOrder != 0) 0L else it.last }.thenBy { it.name })
    }

    /** The rule of the web: a YouTube Short, or a video of three minutes at most. */
    internal fun isShort(link: String?, seconds: Int) = link != null && WebAddress.video(link) != null && (link.contains("youtube.com/shorts/") || seconds in 1..180)

    private val EVENT = Regex("""\s*[|｜]\s*[^|｜]*\b(Summit|Symposium|Davos|School|Ascent)\b[^|｜]*$""", RegexOption.IGNORE_CASE)
    private val PRESENTER = Regex("""^(.*?)\s+(presented by .+)$""", RegexOption.IGNORE_CASE)

    /** The title without the name of the event at its end, and apart from it who presents it. */
    internal fun said(title: String): Pair<String, String> {
        var result = title.replace(EVENT, "")
        if (result.isBlank()) result = title
        // Spark 1.0 cut long titles. One that lost the name of its event is whole.
        if (result == title && title.length >= 100 && title.last() !in ".?!。？！)）") result += "…"
        return PRESENTER.find(result)?.let { it.groupValues[1] to it.groupValues[2] } ?: (result to "")
    }

    /** Ignore front matter and stop at the next section. */
    internal fun focus(body: String): String {
        val lines = body.lineSequence().map { it.trim() }.filter { it.isNotEmpty() }.toList()
        for (section in listOf("大会概览", "主题综述", "会议概览", "大会简介", "会议介绍", "大会介绍", "会议简介", "overview", "conference overview", "大会总结")) {
            val start = lines.indexOfFirst { heading(it)?.lowercase() == section }
            if (start < 0) continue
            for (line in lines.drop(start + 1)) {
                if (line.startsWith("#")) break
                if (line.startsWith("<!--") || line.startsWith(">") || line.startsWith("- ")) continue
                val words = plain(line)
                if (words.isNotBlank()) return Regex("""[。！？]|[.!?](?=\s|$)""").find(words)?.let { words.take(it.range.last + 1) } ?: words
            }
        }
        return ""
    }

    internal fun heading(line: String): String? = if (line.startsWith("#")) line.trimStart('#').trim() else null

    private val LINK = Regex("""\[([^\]]*)]\([^)]*\)""")
    private val MARKS = Regex("""\*\*|__|`|^>\s*|^[-*]\s+""")

    private fun plain(line: String) = line.replace(LINK) { it.groupValues[1] }.replace(MARKS, "")

    /** 「9月3日」. */
    fun day(moment: Long, zone: ZoneId = ZoneId.systemDefault()) = Instant.ofEpochSecond(moment).atZone(zone).let { "${it.monthValue}月${it.dayOfMonth}日" }
    /** 「2026年9月」. */
    fun month(moment: Long, zone: ZoneId = ZoneId.systemDefault()) = Instant.ofEpochSecond(moment).atZone(zone).let { "${it.year}年${it.monthValue}月" }
    fun year(moment: Long, zone: ZoneId = ZoneId.systemDefault()) = Instant.ofEpochSecond(moment).atZone(zone).year

    /** Nothing where nobody says how long it is. */
    fun length(seconds: Int) = when {
        seconds <= 0 -> ""
        seconds < 60 -> "${seconds}秒"
        else -> "${(seconds + 30) / 60}分钟"
    }

    /**
     * Which of the twelve patterns a meeting or a programme has, by what it is about: first by its name, then by the titles
     * under it, where the same kind is in three at least and in 12 of 100. Else one that the name alone decides.
     */
    fun pattern(name: String, titles: List<String>, count: Int = 12): Int {
        KINDS.firstOrNull { it.second.containsMatchIn(name) }?.let { return it.first }
        var most = 2
        var found = -1
        for ((pattern, words) in KINDS) {
            val matches = titles.count { words.containsMatchIn(it) }
            if (matches > most && matches * 100 >= titles.size * 12) { most = matches; found = pattern }
        }
        if (found >= 0) return found
        return (name.codePoints().toArray().fold(0) { sum, one -> sum * 31 + one }.toUInt() % count.toUInt()).toInt()
    }

    private val KINDS = listOf(
        9 to "芯片|算力|硬件|半导体|晶圆|服务器|机柜|加速器|chip|silicon|hardware|semiconductor|gpu|accelerator|server|rack|OCP|open compute",
        11 to "液冷|散热|冷却|cooling|thermal|liquid",
        2 to "电网|能源|电力|供电|储能|核能|power|energy|grid|electric|nuclear",
        // A Chinese letter beside 「AI」 does not make it a part of another word.
        10 to "人工智能|大模型|模型|智能体|网络|互联|neur|machine learning|(?<![A-Za-z0-9_])AI(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])LLM|agent|model|network|interconnect|optic",
        6 to "数据|存储|内存|记忆体|data|storage|memory|database",
        1 to "投资|商业|经济|市场|创业|金融|财经|invest|business|market|econom|startup|capital|finance|venture|all-in",
        7 to "设计|产品|体验|design|product",
        4 to "城市|建筑|历史|人文|艺术|city|urban|history|culture",
        5 to "开源|社区|生态|open source|community|developer",
        0 to "访谈|对话|聊|interview|conversation|talk show|podcast",
        8 to "周记|周报|新闻|阅读|写作|读书|news|weekly|daily|digest|book",
        3 to "电台|广播|之声|radio|FM(?![A-Za-z0-9_])",
    ).map { (pattern, words) -> pattern to Regex(words, RegexOption.IGNORE_CASE) }
}

/** The meetings or the programmes of one category, with those of a service. Null where only a service has the list, which cannot say all of it at once. */
suspend fun Connection.gathered(category: String): List<Gathering>? {
    val library = library ?: return null
    return try { library.gathered(category, store.freshStates(), guests?.snapshot()) } catch (_: LocalLibrary.Problem) { null }
}

val ShelfItem.canBeMaterial: Boolean get() = kind == ResourceKind.DOC && !key.isAway && away == null
