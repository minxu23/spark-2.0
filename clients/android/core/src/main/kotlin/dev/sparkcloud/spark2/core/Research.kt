package dev.sparkcloud.spark2.core

import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.intOrNull

/** One research project as the lists of the service show it. */
@Serializable
data class ResearchProject(val id: String, val kind: String, val state: String, val lead: String, val rev: Int, val seq: Int, val updated: Long, val data: JsonObject, val access: String, val readonly: Boolean = false) {
    val name get() = data.text("name")
    val topic get() = data.text("topic").ifEmpty { ResearchWords.kinds[kind] ?: "研究项目" }
    /** Whether this person may change it now. The service decides again. */
    val isOpen get() = state == "active" && !readonly && access != "read"
    val hasDiary get() = kind != "enterprise"
    /** What an entry in the diary can end in. */
    val actions get() = if (kind == "competition") listOf("track", "adjust", "respond") else listOf("follow", "hold", "buy", "add", "reduce", "sell")
}

/** The latest version of one record. [data] is null once it was deleted. */
@Serializable
data class ResearchRecord(val type: String, val id: String, val rev: Int, val seq: Int, val at: Long, val author: String, val data: JsonObject? = null) {
    internal val key get() = "$type:$id"
    fun text(name: String) = data.text(name)
    /** The time that a figure stands for. */
    val period get() = ResearchWords.period(data?.get("period") as? JsonObject)

    /** Without the content of those that the phone only counts. Some hold a copy of the whole project. */
    internal fun slim() = if (data == null || type in SHOWN) this else copy(data = JsonObject(emptyMap()))

    private companion object { val SHOWN = setOf("thesis", "evidence", "link", "task", "metric", "observation", "decision", "event", "report") }
}

@Serializable
data class ResearchMaterial(val id: String, val owner: String, val kind: String = "", val resource: String = "", val digest: String = "", val title: String = "", val origin: String = "", val published: String = "",
                            val readable: Boolean = false, /** What stays of a withdrawn text, by the evidence that quotes it. */ val excerpts: Map<String, String> = emptyMap())

/** Something that waits for a person since [date]. */
@Serializable
data class ResearchDue(val key: String, val date: String, val type: String, val id: String, val label: String = "")

/** What the projects ask for today. */
@Serializable
data class ResearchAgenda(val id: String, val name: String, val due: List<ResearchDue> = emptyList(), val upcoming: List<ResearchDue> = emptyList()) {
    val reviews get() = due.filter { it.type == "thesis" }
}

internal fun JsonObject?.text(name: String): String = (this?.get(name) as? JsonPrimitive)?.contentOrNull.orEmpty()

/** The words for what the records keep. They are those of `InvestmentLabel.swift`. */
object ResearchWords {
    val kinds = linkedMapOf("security" to "个人研究", "competition" to "竞争与行业分析", "enterprise" to "方案建议")
    val statuses = linkedMapOf("pending" to "待验证", "partial" to "部分支持", "supported" to "获得支持", "challenged" to "受到挑战", "refuted" to "已证伪", "retired" to "不再适用")
    val relations = linkedMapOf("supports" to "支持", "opposes" to "反驳", "context" to "背景")
    val actions = mapOf("follow" to "关注", "buy" to "投入", "add" to "追加投入", "reduce" to "减少投入", "sell" to "退出", "hold" to "维持不变", "track" to "继续跟踪", "adjust" to "调整判断", "respond" to "建议应对")
    val periods = linkedMapOf("year" to "年", "half" to "半年", "quarter" to "季度", "month" to "月")
    private val missing = mapOf("undisclosed" to "未披露", "incomparable" to "不可比", "absent" to "缺失")
    private val events = mapOf("expected" to "预计", "confirmed" to "已确认", "postponed" to "已推迟", "cancelled" to "已取消", "occurred" to "已发生")
    val types = mapOf("thesis" to "判断", "condition" to "条件", "metric" to "指标", "observation" to "数值", "evidence" to "证据", "option" to "方案", "task" to "待办", "event" to "事件", "decision" to "日记与决议", "report" to "报告",
                      "preview" to "预期", "promise" to "承诺", "variance" to "偏差说明", "calculation" to "测算", "investigation" to "调查", "round" to "评审", "memo" to "决策材料", "outlook" to "设想", "tranche" to "投入计划")

    fun status(value: String) = statuses[value] ?: value
    fun event(value: String) = events[value] ?: value
    internal fun missing(value: String) = missing[value] ?: value

    /** 「2026年第 3 季度」 */
    internal fun period(value: JsonObject?): String {
        val year = value.text("year")
        val number = value.text("n")
        return when (value.text("type")) {
            "year" -> "${year}年"
            "half" -> "${year}年" + if (number == "1") "上半年" else "下半年"
            "quarter" -> "${year}年第${number}季度"
            "month" -> "${year}年${number}月"
            else -> ""
        }
    }
}

/** A span of time that a figure stands for. */
data class ResearchPeriod(val type: String, val year: Int, val number: Int) {
    internal val field: JsonObject get() {
        val month = when (type) { "year" -> 12; "half" -> number * 6; "quarter" -> number * 3; else -> number }
        return JsonObject(mapOf("type" to JsonPrimitive(type), "year" to JsonPrimitive(year), "n" to JsonPrimitive(number), "end" to JsonPrimitive(YearMonth.of(year, month).atEndOfMonth().toString())))
    }
    val title get() = ResearchWords.period(field)
    fun stepped(by: Int): ResearchPeriod {
        val count = COUNTS.getValue(type)
        val index = year * count + number - 1 + by
        return ResearchPeriod(type, Math.floorDiv(index, count), Math.floorMod(index, count) + 1)
    }

    companion object {
        private val COUNTS = mapOf("year" to 1, "half" to 2, "quarter" to 4, "month" to 12)

        /** The last one that is over. */
        fun last(type: String, day: LocalDate): ResearchPeriod {
            val count = COUNTS.getValue(type)
            return ResearchPeriod(type, day.year, (day.monthValue - 1) * count / 12 + 1).stepped(-1)
        }
    }
}

/** Where a quotation stands in a stored text. */
class ResearchPlace internal constructor(internal val field: JsonObject?) {
    /** 「正文第3段」 */
    val title get() = ResearchPlaces.title(field)
}

/** Finds quoted places in a stored text, the same way as `investment_rules.py`. */
internal object ResearchPlaces {
    private const val SEPARATOR = '\u001e'

    fun clean(text: String) = SparkText.normalizeLineEndings(text).filter { it != SEPARATOR && it != '\u0000' }

    fun digest(body: String, summary: String): String {
        val brief = clean(summary)
        return fingerprint((clean(body) + if (brief.isEmpty()) "" else SEPARATOR + brief).toByteArray())
    }

    /** The parts that a place can name: pages, or paragraphs. */
    fun parts(text: ResearchText, position: JsonObject?): List<String> = when {
        position?.get("page") != null -> text.body.split('\u000c')
        else -> SparkText.paragraphs(if (position.text("section") == "summary") text.summary else text.body)
    }

    /** The first and last part that a place names, or null when it is not in the text. */
    fun range(parts: List<String>, position: JsonObject?): IntRange? {
        val first = (position?.get("page") as? JsonPrimitive)?.intOrNull?.minus(1) ?: (position?.get("paragraph") as? JsonPrimitive)?.intOrNull ?: return null
        val last = (position?.get("through") as? JsonPrimitive)?.intOrNull ?: first
        return (first..last).takeIf { first in parts.indices && last in first..parts.lastIndex }
    }

    /** The words of one place. Never a similar passage instead. */
    fun quote(text: ResearchText, position: JsonObject?): String? {
        val parts = parts(text, position)
        val range = range(parts, position) ?: return null
        val start = (position?.get("start") as? JsonPrimitive)?.intOrNull ?: return parts.slice(range).joinToString("\n\n")
        val end = (position["end"] as? JsonPrimitive)?.intOrNull ?: return null
        val points = parts[range.first].points()
        return if (start in 0 until end && end <= points.size) points.text(start, end) else null
    }

    /** 「正文第3段」 */
    fun title(position: JsonObject?): String {
        (position?.get("page") as? JsonPrimitive)?.intOrNull?.let { return "第${it}页" }
        val ms = (position?.get("ms") as? JsonPrimitive)?.intOrNull?.let { "%d:%02d".format(it / 60_000, it / 1000 % 60) }
        val first = (position?.get("paragraph") as? JsonPrimitive)?.intOrNull ?: return ms.orEmpty()
        val last = (position["through"] as? JsonPrimitive)?.intOrNull
        return listOfNotNull(ms, (if (position.text("section") == "summary") "摘要" else "正文") + "第${first + 1}" + (if (last == null || last == first) "" else "至${last + 1}") + "段").joinToString("，")
    }

    private fun plain(text: String) = SparkText.nfc(ArticleText.plain(text)).split(Regex("\\s+")).joinToString(" ").trim()

    /**
     * The place of words that the person selected in [passages], the sources of the paragraphs that hold them, in the copy of the service.
     * It is as narrow as it can be told for certain. Null when the copy does not have them, or has them more than once.
     */
    fun find(document: ReaderDocument, section: ReadingSection, passages: List<String>, words: String): JsonObject? {
        val wanted = passages.map(::plain)
        if (wanted.all { it.isEmpty() }) return null
        val sections = listOf(section) + ReadingSection.entries.filter { it != section }
        for (one in sections) {
            val parts = SparkText.paragraphs(clean(if (one == ReadingSection.SUMMARY) document.summary else document.body))
            val clear = parts.map(::plain)
            val places = clear.indices.filter { at -> wanted.indices.all { clear.getOrNull(at + it) == wanted[it] } }
            if (places.size > 1) return null
            val at = places.firstOrNull() ?: continue
            val field = mutableMapOf<String, JsonElement>("section" to JsonPrimitive(if (one == ReadingSection.SUMMARY) "summary" else "body"), "paragraph" to JsonPrimitive(at))
            if (wanted.size > 1) field["through"] = JsonPrimitive(at + wanted.lastIndex)
            else {
                // Signs of the format may stand inside the words, and then the whole paragraph is quoted.
                val text = parts[at]
                val from = text.indexOf(words)
                if (words.isNotEmpty() && from >= 0 && text.indexOf(words, from + 1) < 0) {
                    val start = text.codePointCount(0, from)
                    field["start"] = JsonPrimitive(start)
                    field["end"] = JsonPrimitive(start + words.codePointCount(0, words.length))
                }
            }
            return JsonObject(field)
        }
        return null
    }
}

/** The text of a material as it was when it was put into the project. */
@Serializable
class ResearchText(val id: String, val title: String, val origin: String = "", val body: String, val summary: String = "") {
    fun insights(): String {
        val lines = body.lines()
        val start = lines.indexOfFirst { it.trim().trimStart('#').trim() in setOf("洞见", "主要洞见", "关键洞见") }
        return if (start < 0) "" else lines.drop(start + 1).takeWhile { !it.startsWith("#") }.joinToString("\n").trim()
    }

    /** The parts of the text that [place] belongs to, or of the whole when it is null. */
    fun parts(place: ResearchPlace?): List<String> = ResearchPlaces.parts(this, place?.field)
    /** Which of the parts are quoted. */
    fun quoted(place: ResearchPlace?): IntRange? = place?.let { ResearchPlaces.range(parts(it), it.field) }
}

/** One answer to `investment_get`. */
@Serializable
internal class ResearchPage(val project: ResearchProject, val records: List<ResearchRecord>, val next: Int? = null, val view: String = "", val reset: Boolean = false,
                            val members: List<Member> = emptyList(), val materials: List<ResearchMaterial> = emptyList(), val today: String = "", val due: List<ResearchDue> = emptyList(),
                            /** Figures whose material this person may not see. */ val locked: List<String> = emptyList(),
                            /** Records that the phone and the Mac each changed. Only a project of this phone has any. */
                            val conflicts: List<List<ResearchRecord>> = emptyList(), val overtaken: List<ResearchOvertaken> = emptyList()) {
    @Serializable
    class Member(val member: String, val name: String = "", val active: Boolean = true)
}

@Serializable
internal class ResearchReceipt(val id: String, val rev: Int, val material: String? = null)

/** A change of one record. [base] is the version that it was made from, or 0 for a new one. */
internal class ResearchChange(val type: String, val id: String, val base: Int, /** Null deletes, which only the phone's own projects are asked for. */ val data: Map<String, JsonElement>?) {
    val key get() = "$type:$id"
    val field get() = JsonObject(mapOf("type" to JsonPrimitive(type), "id" to JsonPrimitive(id), "base" to JsonPrimitive(base), "data" to (data?.let(::JsonObject) ?: JsonNull)))
}

/** A change that the phone or the Mac made to a record while the other made later ones, so that it no longer shows. */
@Serializable
data class ResearchOvertaken(val lost: ResearchRecord, val current: ResearchRecord, val lostOnMac: Boolean)

/**
 * The research projects that live on this phone, and those of the connected service with the rights that the person has there.
 *
 * The rules are in `contracts/api/投资研究.md`. Those of the phone are stored by [PhoneResearch], which answers in the way of a service.
 * Nothing of a service project is written to this phone, and all of it is gone once the connection ends.
 */
class Research internal constructor(internal val session: MobileSession) {
    data class State(val projects: List<ResearchProject>? = null, val agenda: List<ResearchAgenda> = emptyList(), val loading: Boolean = false, val problem: String? = null) {
        /** One line for each project, the one that has waited longest. */
        val tasks get() = agenda.flatMap { project ->
            (project.due + project.upcoming).filter { it.type == "task" }.map { project to it }
        }.sortedBy { it.second.date }
        val reviews get() = agenda.mapNotNull { project -> project.reviews.minByOrNull { it.date }?.let { project to it } }.sortedBy { it.second.date }
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val open = mutableMapOf<String, ResearchFile>()
    private var round = 0
    /** The places whose list has come. */
    private val heard = mutableSetOf<Connection>()
    // Several may read the phone at a time. One that began earlier does not write over a later one.
    private var asked = 0
    private var shown = 0

    /** The library of this phone. */
    internal val phone: Connection? get() = session.openLibrary()
    /** The connected service, where it opens its projects to phones. */
    internal val service: Connection? get() = session.connection.value?.takeIf { !it.ended && it.info.investment.phone }
    /** Where the project with this id is asked for. Null once a connection has ended. */
    internal fun live(id: String): Connection? = if (isOnPhone(id)) phone else service
    /** Who the person is in that project. */
    internal fun me(id: String) = if (isOnPhone(id)) PhoneResearch.MEMBER else service?.info?.member.orEmpty()
    /** Whether a new project can be kept on this phone or on a service, so that the person has to say where. */
    val hasTwoPlaces get() = phone != null && service != null
    /** Whether every place has been asked. */
    val isRead get() = listOfNotNull(phone, service).all { it in heard }

    /** Reads the list of projects and what they ask for today. */
    suspend fun load() {
        // The phone first: it answers at once, and its projects show whatever the service does.
        val sources = listOfNotNull(phone, service)
        if (sources.isEmpty()) return
        round += 1
        var mine = round
        _state.update { it.copy(loading = true, problem = null) }
        try {
            for (connection in sources) try {
                if (connection.isLocal) readPhone(connection) else {
                    val (projects, agenda) = ask(connection)
                    if (mine != round || connection.ended) return
                    publish(projects, agenda, connection)
                }
                if (mine != round) return
            } catch (problem: ReadingProblem) {
                if (mine != round || connection.ended) return
                if (!connection.isLocal && problem.hidesContent) {
                    // Nothing of the service may stay. What the phone itself has was read before.
                    dropService()
                    mine = round
                }
                _state.update { it.copy(problem = message(problem)) }
                session.check(problem, connection)
            }
        } finally {
            if (mine == round) _state.update { it.copy(loading = false) }
        }
    }

    private suspend fun ask(connection: Connection) = connection.client.researchProjects() to connection.client.researchToday()

    /** Reads the projects of the phone alone, so that what was just written there does not wait for a service. */
    internal suspend fun loadPhone() {
        val connection = phone ?: return
        try { readPhone(connection) } catch (problem: ReadingProblem) { _state.update { it.copy(problem = message(problem)) } }
    }

    private suspend fun readPhone(connection: Connection) {
        asked += 1
        val mine = asked
        val (projects, agenda) = ask(connection)
        if (mine < shown) return
        shown = mine
        publish(projects, agenda, connection)
    }

    /** Puts what one of the two places has in the stead of what it had. */
    private fun publish(projects: List<ResearchProject>, agenda: List<ResearchAgenda>, connection: Connection) {
        val isPhone = connection.isLocal
        heard += connection
        // A service that names a project like one of this phone would be asked for the wrong one.
        val own = projects.filter { isOnPhone(it.id) == isPhone }
        // The person takes part in the others no more, or they were closed.
        open.values.filter { file -> isOnPhone(file.id) == isPhone && own.none { it.id == file.id } }.forEach { it.close(isGone = true) }
        _state.update { old ->
            old.copy(projects = (old.projects.orEmpty().filter { isOnPhone(it.id) != isPhone } + own).sortedByDescending { it.updated },
                     agenda = old.agenda.filter { isOnPhone(it.id) != isPhone } + agenda.filter { isOnPhone(it.id) == isPhone })
        }
    }

    fun file(id: String): ResearchFile = open.getOrPut(id) { ResearchFile(this, id) }

    class Made(val id: String? = null, val problem: String? = null)

    // A new project whose answer was lost, so that trying again makes no second one.
    private var lost: Pair<String, String>? = null

    /** Starts a project, on this phone unless the service was chosen. */
    suspend fun create(name: String, kind: String, onService: Boolean = false): Made {
        val title = name.trim()
        if (!Square.isLine(title, 120, false)) return Made(problem = "请填写名称，最多120字。")
        val connection = (if (onService) service else phone ?: service) ?: return Made(problem = GONE)
        val what = "${connection.isLocal} $kind $title"
        val request = lost?.takeIf { it.first == what }?.second ?: UUID.randomUUID().toString()
        lost = what to request
        return try {
            val made = connection.whole { connection.writer.createResearch(request, kind, title, zone()) }
            lost = null
            if (connection.isLocal) loadPhone() else load()
            Made(made)
        } catch (problem: ReadingProblem) {
            if (!isUncertain(problem)) lost = null
            session.check(problem, connection)
            Made(problem = message(problem))
        }
    }

    /** What a project takes from an article on the screen. */
    class Source internal constructor(internal val key: ShelfItem.Key, /** The text on the screen, when it is not one of the library of this phone. */ internal val own: ReaderDocument? = null)

    /** Null when the article cannot go into this project. One of the phone takes an article of the phone, or an own one of the service. One of the service takes only what the service has. */
    fun source(page: ReaderPage, project: String): Source? {
        if (!isOnPhone(project)) return service?.copy(page)?.let { Source(it) }
        // Not the words of somebody else that the lists of the phone show from a service.
        if (page.host.isLocal) return if (page.item.away == ShelfItem.Away.SHARED) null else Source(page.key)
        return page.state.value.document?.takeIf { !page.host.ended && it.owner == page.host.info.member }?.let { Source(page.key.there, it) }
    }

    /** The sync with the Mac wrote into the projects of this phone. */
    internal suspend fun phoneChanged() {
        loadPhone()
        open.values.filter { isOnPhone(it.id) && it.state.value.loaded }.toList().forEach { it.load() }
    }

    /** Takes away all that came from a service. The pages still hold the files, so these stay and are empty. */
    internal fun dropService() {
        round += 1
        open.values.filter { !isOnPhone(it.id) }.forEach { it.close() }
        heard.removeAll { !it.isLocal }
        lost = null
        _state.update { old -> State(old.projects?.filter { isOnPhone(it.id) }?.takeIf { heard.isNotEmpty() }, old.agenda.filter { isOnPhone(it.id) }) }
    }

    // Onto a service

    /** The service that projects of this phone can be put on. An older one takes no texts. */
    private val target: Connection? get() = service?.takeIf { it.info.investment.upload }
    /** 「Team」 or 「Cloud」, when a project of this phone can be put there. */
    val targetName: String? get() = target?.let { if (it.service == ServiceMode.TEAM) "Team" else "Cloud" }

    /** When this project was put on the connected service, in Unix seconds. */
    suspend fun uploaded(id: String): Long? = target?.let { session.library?.studies?.uploaded(id, it.store.identity.file) }

    private val uploads = Mutex()

    /** Puts a project of this phone on the service. It stays on the phone as well, and the two go their own ways. Returns what went wrong. */
    suspend fun upload(id: String): String? = uploads.withLock {
        val store = session.library?.studies ?: return GONE
        val connection = target ?: return GONE
        // By account, so that another account of the same service starts over.
        val place = connection.store.identity.file
        try {
            var upload = store.upload(id, place)
            if (upload.finished != null) return null
            val project = upload.project ?: connection.whole {
                connection.writer.createResearch(upload.request, upload.kind, upload.name, upload.zone).also { upload = upload.copy(project = it); store.keep(upload, id, place) }
            }
            for (write in upload.writes.drop(upload.sent)) {
                if (connection.ended) return GONE
                // The person of the phone is known to the service under another name.
                val changes = write.changes.map { ResearchChange(it.type, it.id, it.base, if (it.data.text("owner") == PhoneResearch.MEMBER) it.data + ("owner" to JsonPrimitive(connection.info.member)) else it.data) }
                val material = write.material?.let { JsonObject(it + (store.words(id, write.digest.orEmpty()) ?: return "项目引用的一份原文读不出来，没有传完。")) }
                connection.whole {
                    connection.writer.writeResearch(project, write.request, changes, material)
                    upload = upload.copy(sent = upload.sent + 1)
                    store.keep(upload, id, place)
                }
            }
            store.keep(upload.copy(writes = emptyList(), sent = 0, finished = session.now()), id, place)
        } catch (problem: ReadingProblem) {
            session.check(problem, connection)
            return message(problem)
        } catch (_: java.io.IOException) {
            return STORAGE
        } catch (refused: ResearchRefusal) {
            return message(ReadingProblem(ReadingProblem.Kind.REFUSED, refused.status, refused.reason))
        }
        load()
        null
    }

    companion object {
        internal const val GONE = "与服务的连接已结束。"
        private const val STORAGE = "没有存进这部手机，请检查剩余空间后重试。"

        fun isOnPhone(id: String) = id.startsWith(PhoneResearch.PREFIX)

        /** The service may have stored it. */
        internal fun isUncertain(problem: ReadingProblem) = problem.isLost || problem.isRefusal(500, 502, 503, 504)

        /** The service knows zones by the names of the IANA list only. */
        internal fun zone(): String = ZoneId.systemDefault().id.takeIf { "/" in it && !it.startsWith("Etc/") } ?: "Asia/Shanghai"

        internal fun message(problem: ReadingProblem): String = when (problem.reason) {
            "storage_failed" -> STORAGE
            PhoneResearch.UNREADABLE -> "这部手机上的研究项目读不出来，文件没有改动。"
            "newer_version" -> "这个项目由更新版本的 Spark 写入，请更新后再打开。"
            "revision_conflict" -> "这项内容刚在别处改过。已读取最新内容，请核对后再保存。"
            "not_responsible" -> "只有项目负责人或这一项的责任人可以修改。"
            "read_only" -> "你在这个项目里只能查看。"
            "project_readonly" -> "项目目前没有负责人，只能查看。"
            "archived" -> "项目已归档，只能查看。"
            "duplicate_observation" -> "这一期已有数值，请重新打开后更正。"
            "duplicate_link" -> "这条证据已经加入过。"
            "blocking_open" -> "还有阻断待办没有关闭。"
            "project_limit", "storage_full" -> "项目或服务的存储空间已满。"
            "primary_only" -> "这个服务不允许在手机上进行这项操作。"
            "not_owner" -> "只能加入自己的文章。"
            else -> when {
                problem.isRefusal(404) -> "这个项目不可用，它可能已被删除，或你已不再参与。"
                problem.isRefusal(403) -> "这个身份不能使用研究项目。"
                problem.isRefusal(400) -> "服务没有接受这些内容，请检查后重试。"
                else -> MobileSession.message(problem)
            }
        }
    }
}

/** One project that is open. */
class ResearchFile internal constructor(private val research: Research, val id: String) {
    /** Versions of one record that the person has to choose from. [overtaken] is set when one side changed it more often. */
    class Clash(val versions: List<ResearchRecord>, val overtaken: ResearchOvertaken? = null) {
        val key get() = versions[0].key
    }

    class Proof(val link: ResearchRecord, val evidence: ResearchRecord, /** Null when the person may not see it. */ val material: ResearchMaterial?) {
        val relation get() = link.text("relation")
        internal val position get() = evidence.data?.get("position") as? JsonObject
        val place get() = ResearchPlace(position)
    }
    class Figure(val metric: ResearchRecord, /** The latest ones first. */ val values: List<ResearchRecord>)
    /** Something with a day. */
    class Day(val date: String, val title: String, val kind: String, val record: ResearchRecord, val isDue: Boolean)

    data class State(val project: ResearchProject? = null, private val records: Map<String, ResearchRecord> = emptyMap(), val materials: List<ResearchMaterial> = emptyList(), val people: Map<String, String> = emptyMap(),
                     val today: String = "", val due: List<ResearchDue> = emptyList(), private val locked: Set<String> = emptySet(), val loaded: Boolean = false, val loading: Boolean = false,
                     val problem: String? = null, /** It is not there for this person any more. */ val isGone: Boolean = false,
                     /** Those that the person can settle here. */ val clashes: List<Clash> = emptyList()) {
        internal val all get() = records

        /** What a version says, for the person who chooses between two. */
        fun words(version: ResearchRecord): List<String> {
            if (version.data == null) return listOf("删掉了这一条")
            return when (version.type) {
                "thesis" -> listOf(version.text("statement"), ResearchWords.status(version.text("status")), version.text("nextReview").ifEmpty { null }?.let { "下次复核$it" }.orEmpty(), version.text("reason"))
                "task" -> listOf(version.text("question"), if (version.text("state") == "closed") "已完成" else "未完成", version.text("due"), version.text("closing"))
                "observation" -> listOf(value(version), version.period)
                "metric" -> listOf(version.text("name"), version.text("unit"))
                "link" -> listOf(ResearchWords.relations[version.text("relation")] ?: version.text("relation"))
                else -> listOf(ResearchPlaces.title(version.data["position"] as? JsonObject))
            }.filter { it.isNotEmpty() }
        }
        fun current(type: String) = records.values.filter { it.type == type && it.data != null }
        fun record(type: String, id: String) = records["$type:$id"]?.takeIf { it.data != null }

        /** Those that wait for a review first, then the ones changed last. */
        val judgements by lazy { current("thesis").sortedWith(compareBy<ResearchRecord> { if (isActive(it)) 0 else 1 }.thenBy { if (isDue(it)) 0 else 1 }.thenByDescending { it.seq }) }
        fun isActive(thesis: ResearchRecord) = thesis.text("status") !in listOf("refuted", "retired")
        fun reviewDay() = runCatching { LocalDate.parse(today) }.getOrElse { LocalDate.now() }
        fun isDue(thesis: ResearchRecord) = isActive(thesis) && thesis.text("nextReview").let { it.isNotEmpty() && it <= today }
        /** The judgement that somebody reviewed last. The first version says only that it was written. */
        val confirmed by lazy { current("thesis").filter { it.rev > 1 }.maxByOrNull { it.seq } }
        val tasks by lazy { current("task").filter { it.text("state") == "open" }.sortedWith(compareBy({ it.text("due").ifEmpty { "9999" } }, { it.seq })) }
        val diary by lazy { current("decision").filter { it.text("kind") == "diary" }.sortedByDescending { it.seq } }
        val reports by lazy { current("report").sortedByDescending { it.text("asOf") } }
        val figures by lazy {
            val values = current("observation").filter { it.text("kind") == "actual" }.groupBy { it.text("metric") }
            current("metric").map { metric -> Figure(metric, values[metric.id].orEmpty().sortedWith(compareByDescending<ResearchRecord> { (it.data?.get("period") as? JsonObject).text("end") }.thenByDescending { it.seq })) }
        }
        val days by lazy {
            val late = due.mapTo(HashSet()) { "${it.type}:${it.id}" }
            fun day(record: ResearchRecord, date: String, title: String, kind: String) = date.takeIf { it.isNotEmpty() }?.let { Day(it, title, kind, record, "${record.type}:${record.id}" in late) }
            (current("event").filter { it.text("status") !in listOf("cancelled", "occurred") }.map { day(it, it.text("date"), it.text("title"), "事件，" + ResearchWords.event(it.text("status"))) } +
                current("thesis").filter(::isActive).map { day(it, it.text("nextReview"), it.text("statement"), "复核判断") } + tasks.map { day(it, it.text("due"), it.text("question"), "待办") }).filterNotNull().sortedBy { it.date }
        }
        /**
         * What a short list of projects says of this one: the active judgement that is reviewed next, not counting [except].
         * [day] is its next review, and [fresh] the evidence that came since the last confirmed judgement.
         */
        class Glance(val statement: String?, val isDue: Boolean, val fresh: Int, val day: String, val judgements: Int, val evidence: Int)

        fun glance(except: String?): Glance {
            val order = compareBy<ResearchRecord> { it.text("nextReview").ifEmpty { "9999" } }.thenByDescending { it.seq }
            val others = judgements.filter { isActive(it) && it.id != except }
            val due = others.filter(::isDue).minWithOrNull(order)
            val shown = due ?: others.minWithOrNull(order)
            val fresh = confirmed?.let { one -> current("evidence").count { it.seq > one.seq } } ?: 0
            return Glance(shown?.text("statement"), due != null, fresh, shown?.text("nextReview").orEmpty(), judgements.size, judgements.sumOf { proofs("thesis", it.id).size })
        }

        /** What came or changed since the last confirmed judgement. */
        val news by lazy {
            val since = confirmed?.seq ?: return@lazy emptyList()
            records.values.filter { it.seq > since && it.data != null && it.type in ResearchWords.types }.groupingBy { it.type }.eachCount().map { (type, count) -> "${count}项${ResearchWords.types[type]}" }
        }

        private fun links(type: String, id: String) = current("link").filter { link -> (link.data?.get("target") as? JsonObject).let { it.text("type") == type && it.text("id") == id } }.sortedByDescending { it.seq }
        fun referencesAvailable(thesis: String): Boolean {
            val found = proofs("thesis", thesis)
            return found.size == links("thesis", thesis).size && found.all { it.material?.readable == true }
        }

        fun proofs(type: String, id: String): List<Proof> = links(type, id)
            .mapNotNull { link -> record("evidence", link.text("evidence"))?.let { evidence -> Proof(link, evidence, materials.firstOrNull { it.id == evidence.text("material") }) } }

        fun isLocked(figure: ResearchRecord) = figure.id in locked
        /** The value as it may be shown. */
        fun value(figure: ResearchRecord): String {
            if (isLocked(figure)) return "依据的材料你无权查看"
            figure.text("missing").ifEmpty { null }?.let { return ResearchWords.missing(it) }
            val unit = record("metric", figure.text("metric"))?.text("unit").orEmpty()
            val value = figure.text("value")
            return if (unit == "%" || unit.isEmpty()) value + unit else SparkText.spaced(value, unit)
        }

        fun name(member: String) = people[member].orEmpty().ifEmpty { "已离开的参与人" }
        val others get() = people.size > 1
        /** The project lives on this phone and not on a service. */
        val isOnPhone get() = project?.let { Research.isOnPhone(it.id) } == true
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val turns = Mutex()
    // Which request was lost is known for one at a time.
    private val writes = Mutex()
    private val readings = Mutex()
    private var round = 0
    private var view = ""
    private var seen = 0
    private val texts = object : LinkedHashMap<String, ResearchText>(8, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ResearchText>?) = size > 6
    }

    /** Only the lead and whoever is responsible may review a judgement or close a task that blocks. */
    fun mayReview(record: ResearchRecord): Boolean {
        val now = state.value
        val project = now.project ?: return false
        return project.isOpen && (project.lead == research.me(id) || record.text("owner") == research.me(id)) &&
            (record.type != "thesis" || now.referencesAvailable(record.id))
    }

    /** Reads what came since the last time. One after the other, so whoever waited has the latest. */
    suspend fun load() = turns.withLock { read() }

    private suspend fun read() {
        val connection = research.live(id) ?: return
        val mine = round
        _state.update { it.copy(loading = true, problem = null) }
        try {
            var records = state.value.all
            var since = seen
            var shown = view
            var after: Int? = null
            var last: ResearchPage
            var tries = 0
            while (true) {
                last = connection.client.research(id, since, after, shown.takeIf { since > 0 })
                if (mine != round || connection.ended) return
                if (last.project.id != id) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                if (after != null && (last.reset || last.view != shown)) {
                    // What this person may see changed in the middle.
                    tries += 1
                    if (tries > 3) throw ReadingProblem(ReadingProblem.Kind.LOST)
                    records = emptyMap(); since = 0; after = null
                    continue
                }
                if (last.reset) { records = emptyMap(); since = 0 }
                shown = last.view
                val old = records
                val new = last.records
                records = withContext(session.background) { old + new.associate { "${it.type}:${it.id}" to it.slim() } }
                if (mine != round || connection.ended) return
                val next = last.next ?: break
                if (next <= (after ?: since)) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                after = next
            }
            view = shown
            seen = records.values.maxOfOrNull { it.seq } ?: 0
            val previous = state.value.materials.associate { it.id to it.digest }
            texts.keys.retainAll(last.materials.filter { it.readable && previous[it.id] == it.digest }.mapTo(HashSet()) { it.id })
            val clashes = last.conflicts.filter { it.isNotEmpty() }.map { Clash(it) } + last.overtaken.map { Clash(listOf(it.lost, it.current), it) }
            _state.value = State(last.project, records, last.materials, last.members.filter { it.active }.associate { it.member to it.name }, last.today, last.due, last.locked.toSet(), loaded = true, clashes = clashes)
        } catch (stopped: CancellationException) {
            if (mine == round) _state.update { it.copy(loading = false) }
            throw stopped
        } catch (problem: ReadingProblem) {
            if (mine != round || connection.ended) return
            failed(problem, connection)
        }
    }

    private val session get() = research.session

    private suspend fun failed(problem: ReadingProblem, connection: Connection) {
        if (problem.hidesContent) close()
        _state.update { it.copy(loading = false, problem = Research.message(problem), isGone = problem.isRefusal(404)) }
        session.check(problem, connection)
    }

    internal fun close(isGone: Boolean = false) {
        round += 1
        seen = 0
        view = ""
        texts.clear()
        lost = null
        _state.value = if (isGone) State(problem = "这个项目不可用，它可能已归档，或你已不再参与。", isGone = true) else State()
    }

    /** The frozen text of a material. */
    suspend fun text(material: String): Result = readings.withLock { fetch(material) }

    private suspend fun fetch(material: String): Result {
        val connection = research.live(id) ?: return Result(problem = Research.GONE)
        val allowed = state.value.materials.firstOrNull { it.id == material && it.readable }
            ?: return Result(problem = "这份材料不可用，或你无权查看。")
        texts[material]?.let { return Result(it) }
        val mine = round
        return try {
            val text = connection.client.researchText(id, material)
            if (connection.ended || text.id != material) return Result(problem = Research.GONE)
            if (mine != round || state.value.materials.none { it.id == material && it.readable && it.digest == allowed.digest })
                return Result(problem = Research.GONE)
            texts[material] = text
            Result(text)
        } catch (problem: ReadingProblem) {
            session.check(problem, connection)
            Result(problem = if (problem.reason == "material_withdrawn") "原文已撤回。" else if (problem.isRefusal(404)) "这份材料不可用，或你无权查看。" else Research.message(problem))
        }
    }
    class Result(val text: ResearchText? = null, val problem: String? = null)

    /** The words that a proof stands for, read from the material. */
    suspend fun quote(proof: Proof): String? {
        val material = proof.material ?: return null
        if (!material.readable) return null
        return text(material.id).text?.let { ResearchPlaces.quote(it, proof.position) }
    }

    data class Match(val link: String, val words: String)

    /** Literal local retrieval, ranked by shared words. Never fall through to service material. */
    suspend fun matchQuotes(thesis: String, query: String, scope: String, opposing: Boolean): List<Match> {
        if (!Research.isOnPhone(id) || query.isBlank()) return emptyList()
        val words = Regex("[一-龥]+|[A-Za-z0-9]+").findAll(query.take(240).lowercase()).flatMap {
            val token = it.value
            if (token.first() in '一'..'龥' && token.length > 1) token.windowed(2).asSequence() else sequenceOf(token)
        }.distinct().toList()
        if (words.isEmpty()) return emptyList()
        val matches = mutableListOf<Pair<Int, Match>>()
        val snapshot = state.value.proofs("thesis", thesis)
        for (proof in snapshot) {
            val source = proof.material?.takeIf { it.readable } ?: continue
            if (opposing && proof.relation != "opposes") continue
            if (!(source.title + " " + source.origin).contains(scope.trim(), true)) continue
            val quote = quote(proof) ?: continue
            val score = withContext(session.background) {
                val content = (source.title + " " + quote).lowercase()
                words.count { it in content }
            }
            if (score > 0) matches.add(score to Match(proof.link.id, quote))
        }
        val current = state.value.proofs("thesis", thesis).associateBy { it.link.id }
        val live = snapshot.filter { old ->
            val latest = current[old.link.id]
            latest != null && old.link == latest.link && old.evidence == latest.evidence &&
                old.material == latest.material && latest.material?.readable == true
        }.mapTo(hashSetOf()) { it.link.id }
        return matches.sortedByDescending { it.first }.map { it.second }.filter { it.link in live }.take(10)
    }

    // Changes

    private class Sending(val what: String, val request: String, val changes: List<ResearchChange>, val material: JsonObject?)

    // Sent without an answer. The same content goes out again as it was, and the service stores it once.
    private var lost: Sending? = null

    /** Returns what went wrong. [what] tells one wish from another. */
    private suspend fun write(what: String, material: JsonObject? = null, changes: () -> List<ResearchChange>): String? = writes.withLock { send(what, material, changes) }

    private suspend fun send(what: String, material: JsonObject?, changes: () -> List<ResearchChange>): String? {
        val connection = research.live(id) ?: return Research.GONE
        val sending = lost?.takeIf { it.what == what } ?: Sending(what, UUID.randomUUID().toString(), changes(), material)
        lost = sending
        try {
            connection.whole { connection.writer.writeResearch(id, sending.request, sending.changes, sending.material) }
            lost = null
        } catch (problem: ReadingProblem) {
            if (!Research.isUncertain(problem)) lost = null
            session.check(problem, connection)
            // Whether the project is still open to this person, the service says again.
            if (problem.isRefusal(409) || problem.hidesContent && problem.reason !in listOf("not_responsible", "read_only", "not_owner")) load()
            return Research.message(problem)
        }
        load()
        // The lists name what is due.
        if (Research.isOnPhone(id)) research.loadPhone() else research.load()
        return null
    }

    private fun new(type: String, vararg data: Pair<String, JsonElement?>) = ResearchChange(type, UUID.randomUUID().toString(), 0, tidy(*data))
    private fun tidy(vararg data: Pair<String, JsonElement?>): Map<String, JsonElement> = data.mapNotNull { (name, value) -> value?.let { name to it } }.toMap()
    private fun words(text: String) = text.trim().takeIf(SparkText::hasVisibleText)?.let(::JsonPrimitive)
    private fun isTooLong(text: String, limit: Int) = text.trim().let { it.codePointCount(0, it.length) > limit }

    /** Keeps this version of a record that the phone and the Mac each changed. */
    suspend fun settle(version: ResearchRecord, clash: Clash): String? {
        val over = clash.overtaken ?: return keep(version, version.rev)
        // What shows now stays, and nothing has to be written.
        if (version != over.current) keep(version, over.current.rev)?.let { return it }
        val store = session.library?.studies ?: return Research.GONE
        try { store.settled(id, clash.key) } catch (_: java.io.IOException) { return Research.message(ReadingProblem(ReadingProblem.Kind.REFUSED, 500, "storage_failed")) }
        load()
        return null
    }

    private suspend fun keep(version: ResearchRecord, base: Int): String? {
        val note = JsonPrimitive("手机和Mac都改过，对照后保留这一版。")
        var data: Map<String, JsonElement>? = version.data?.minus("snapshot")
        if (version.type == "thesis") data = data?.plus("reason" to note)
        if (version.type == "observation") data = data?.plus("correction" to note)
        // Both versions say the same number. Which one was chosen tells them apart.
        return write(listOf("settle", version.key, version.data.toString()).joinToString("\u0000")) { listOf(ResearchChange(version.type, version.id, base, data)) }
    }

    /** Keeps the status, the next day and the reason of a review together. Everything else stays as the latest version has it. */
    suspend fun judgementHistory(thesis: String): List<ResearchRecord>? {
        if (!Research.isOnPhone(id)) return null
        return withContext(session.background) { session.library?.studies?.judgementHistory(id, thesis) }
    }

    /** Change just the review date. A reschedule must preserve reasons, signals and ownership. */
    suspend fun reschedule(thesis: ResearchRecord, date: LocalDate?): String? {
        val now = state.value
        if (!Research.isOnPhone(id) || !mayReview(thesis) || !now.isActive(thesis) ||
            now.record("thesis", thesis.id)?.rev != thesis.rev) return "判断已变化，请重新打开。"
        if (date != null && date.toString() <= now.today) return "请选以后的日期。"
        val data = thesis.data ?: return "判断已删除。"
        if (thesis.text("nextReview") == date?.toString().orEmpty()) return null
        // PhoneResearch requires a reason on every update, including an initial date-only edit.
        val kept = if ("reason" in data) data else data + ("reason" to JsonPrimitive("调整复核日期"))
        return write("reschedule\u0000${thesis.id}\u0000${thesis.rev}\u0000$date") {
            listOf(ResearchChange("thesis", thesis.id, thesis.rev, if (date == null) kept - "nextReview" else kept + ("nextReview" to JsonPrimitive(date.toString()))))
        }
    }

    suspend fun keepJudgement(thesis: ResearchRecord, reason: String): String? {
        val now = state.value
        if (!Research.isOnPhone(id) || !mayReview(thesis) || now.record("thesis", thesis.id)?.rev != thesis.rev ||
            now.project?.hasDiary != true) return "当前判断无法记录日记，请重新打开。"
        if (reason.isBlank() || isTooLong(reason, 2000)) return "请写1至2000字的理由。"
        return addDiary("保留判断 · ${thesis.text("statement")}\n${reason.trim()}", now.project.actions.first())
    }

    suspend fun review(thesis: ResearchRecord, status: String, next: LocalDate?, reason: String, statement: String? = null): String? {
        if (!mayReview(thesis)) return "当前判断或引用已经不可用。"
        if (statement != null) {
            if (!Research.isOnPhone(id) || !mayReview(thesis)) return "这条判断暂时不能修订。"
            if (words(statement) == null || isTooLong(statement, 2000)) return "请填写1至2000字的判断。"
        }
        val why = words(reason) ?: return "请写下理由。"
        if (isTooLong(reason, 2000)) return "理由最多2000字。"
        val data = thesis.data ?: return "判断已被删除。"
        return write(listOf("review", thesis.id, thesis.rev, status, next, reason.trim(), statement?.trim()).joinToString("\u0000")) {
            val revised = if (statement == null) data else data + ("statement" to JsonPrimitive(statement.trim()))
            val rest = revised - setOf("signal", "nextReview")
            listOf(ResearchChange("thesis", thesis.id, thesis.rev, rest + tidy("status" to JsonPrimitive(status), "reason" to why, "nextReview" to next?.let { JsonPrimitive(it.toString()) })))
        }
    }

    suspend fun addJudgement(statement: String, next: LocalDate?): String? {
        val text = words(statement) ?: return "请写下判断。"
        if (isTooLong(statement, 2000)) return "判断最多2000字。"
        return write("thesis\u0000$next\u0000${statement.trim()}") { listOf(new("thesis", "statement" to text, "status" to JsonPrimitive("pending"), "owner" to JsonPrimitive(research.me(id)), "nextReview" to next?.let { JsonPrimitive(it.toString()) })) }
    }

    suspend fun addTask(question: String, due: LocalDate?): String? {
        val text = words(question) ?: return "请写下待办。"
        if (isTooLong(question, 2000)) return "待办最多2000字。"
        return write("task\u0000$due\u0000${question.trim()}") { listOf(new("task", "question" to text, "owner" to JsonPrimitive(research.me(id)), "blocking" to JsonPrimitive(false), "state" to JsonPrimitive("open"), "due" to due?.let { JsonPrimitive(it.toString()) })) }
    }

    suspend fun closeTask(task: ResearchRecord, result: String): String? {
        val text = words(result) ?: return "请写下处理结果。"
        if (isTooLong(result, 2000)) return "处理结果最多2000字。"
        val data = task.data ?: return "待办已被删除。"
        return write(listOf("close", task.id, task.rev, result.trim()).joinToString("\u0000")) { listOf(ResearchChange("task", task.id, task.rev, data + mapOf("state" to JsonPrimitive("closed"), "closing" to text))) }
    }

    suspend fun addDiary(reason: String, action: String): String? {
        val text = words(reason) ?: return "请写下内容。"
        if (isTooLong(reason, 8000)) return "日记最多8000字。"
        return write("diary\u0000$action\u0000${reason.trim()}") { listOf(new("decision", "kind" to JsonPrimitive("diary"), "action" to JsonPrimitive(action), "reason" to text)) }
    }

    /** The figure that a project has for this period already. A new one would be refused, so it is corrected. */
    fun figure(metric: ResearchRecord, period: ResearchPeriod): ResearchRecord? = state.value.current("observation").firstOrNull {
        val time = it.data?.get("period") as? JsonObject
        it.text("metric") == metric.id && it.text("kind") == "actual" && time.text("type") == period.type && time.text("year") == "${period.year}" && time.text("n") == "${period.number}" &&
            it.text("scope").ifEmpty { metric.text("scope") } == metric.text("scope") && it.text("span").ifEmpty { metric.text("span") } == metric.text("span")
    }

    /** Stores a figure, together with its metric when that is new. */
    suspend fun addFigure(metric: ResearchRecord?, name: String, unit: String, value: String, period: ResearchPeriod, isChecked: Boolean, correction: String): String? {
        val number = value.filter { !it.isWhitespace() && it != ',' && it != '，' }.replace('−', '-').let { if (it.startsWith("+")) it.drop(1) else it }
        if (metric == null) {
            if (!Square.isLine(name.trim(), 120, false)) return "请填写指标名称，最多120字。"
            if (!Square.isLine(unit.trim(), 40, false)) return "请填写单位，例如 % 或 亿元。"
            if (state.value.current("metric").any { it.text("name") == name.trim() }) return "已有同名的指标，请直接选择它。"
        }
        if (!NUMBER.matches(number)) return "数值只填数字，单位写在单位一栏。"
        val old = metric?.let { figure(it, period) }
        if (old != null && state.value.isLocked(old)) return "依据的材料你无权查看，不能更正这个数值。"
        if (old != null && words(correction) == null) return "这一期已有数值，请写下更正原因。"
        if (isTooLong(correction, 2000)) return "更正原因最多2000字。"
        return write(listOf("figure", metric?.id, name.trim(), unit.trim(), number, period, isChecked, correction.trim(), old?.rev).joinToString("\u0000")) {
            val made = if (metric == null) new("metric", "name" to JsonPrimitive(name.trim()), "unit" to JsonPrimitive(unit.trim()), "scope" to JsonPrimitive("consolidated"), "span" to JsonPrimitive("single")) else null
            val fields = tidy("metric" to JsonPrimitive(metric?.id ?: made!!.id), "period" to ((old?.data?.get("period")) ?: period.field), "kind" to JsonPrimitive("actual"), "value" to JsonPrimitive(number), "confirmed" to JsonPrimitive(isChecked))
            listOfNotNull(made, if (old == null) new("observation", *fields.toList().toTypedArray())
                                else ResearchChange("observation", old.id, old.rev, old.data.orEmpty() - setOf("missing", "feed") + fields + mapOf("correction" to words(correction)!!)))
        }
    }

    /**
     * Quotes a passage of an own article for or against a judgement. The service copies the article into the project itself,
     * so all who take part can read it from then on. A project of this phone keeps the text itself.
     */
    suspend fun addEvidence(source: Research.Source, section: ReadingSection, passages: List<String>, words: String, thesis: ResearchRecord, relation: String): String? {
        val what = listOf("evidence", source.key, section, passages, words, thesis.id, relation).joinToString("\u0000")
        if (lost?.what == what) return write(what) { emptyList() }
        // Without the latest state the same article would be put in again.
        load()
        val now = state.value
        if (now.problem != null) return now.problem
        val connection = research.live(id) ?: return Research.GONE
        val document = source.own ?: try { connection.client.reader(source.key) } catch (problem: ReadingProblem) {
            session.check(problem, connection)
            return MobileSession.message(problem)
        }
        if (connection.ended) return Research.GONE
        val place = ResearchPlaces.find(document, section, passages, words) ?: return if (Research.isOnPhone(id)) "文章里找不到这一段，或这一段出现了不止一次。请重新选择。" else "服务上的这一篇和手机上的不一样，找不到这一段。请等同步完成后再试。"
        val digest = withContext(session.background) { ResearchPlaces.digest(document.body, document.summary) }
        val known = now.materials.firstOrNull { it.readable && it.digest == digest }
        val material = known?.id ?: UUID.randomUUID().toString()
        val twin = if (known == null) null else now.proofs("thesis", thesis.id).firstOrNull { it.evidence.text("material") == known.id && it.position == place }
        if (twin != null) return if (twin.relation == relation) "这一处已经加入过。" else "这一处已作为「${ResearchWords.relations[twin.relation]}」加入过。"
        // A service copies the article itself. The phone is handed the text.
        val content = if (Research.isOnPhone(id)) mapOf("title" to JsonPrimitive(document.title), "text" to JsonPrimitive(document.body), "summary" to JsonPrimitive(document.summary), "resource" to JsonPrimitive("${source.key.kind.key}:${source.key.id}"), "rev" to JsonPrimitive(document.rev))
                      else mapOf("source" to JsonObject(mapOf("kind" to JsonPrimitive(source.key.kind.key), "id" to JsonPrimitive(source.key.id), "rev" to JsonPrimitive(document.rev))))
        return write(what, if (known != null) null else JsonObject(content + ("id" to JsonPrimitive(material)))) {
            // The kind of source is not asked for on the phone. An article is somebody else's account.
            val evidence = new("evidence", "material" to JsonPrimitive(material), "position" to place, "nature" to JsonPrimitive("third"))
            listOf(evidence, new("link", "evidence" to JsonPrimitive(evidence.id), "target" to JsonObject(mapOf("type" to JsonPrimitive("thesis"), "id" to JsonPrimitive(thesis.id))), "relation" to JsonPrimitive(relation)))
        }
    }

    private companion object { val NUMBER = Regex("-?(0|[1-9][0-9]{0,23})(\\.[0-9]{1,12})?") }
}
