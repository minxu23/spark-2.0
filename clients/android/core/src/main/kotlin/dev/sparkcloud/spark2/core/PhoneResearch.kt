package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import java.util.UUID
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.intOrNull

/**
 * The research projects that live on this phone. No service is needed for them.
 *
 * It answers the requests about research as a service does, so the pages are the same. Each project is a folder with a log of commits and the
 * frozen texts it quotes, in the format of `PhoneResearch.swift` and of the Mac's library, so that the sync with the person's Mac only has to
 * hand lines and texts over. The rules of writing are those of `InvestmentProject.swift` for the records that a phone writes. Conditions are
 * set on a Mac, and their signals are kept up here as well.
 */
class PhoneResearch internal constructor(internal val root: File, private val now: () -> Long) {
    // The log

    @Serializable
    internal class Info(val kind: String, val state: String = "active", val lead: String, val seq: Int, val data: JsonObject)

    @Serializable
    internal class Material(val id: String, val owner: String, val kind: String, val resource: String, val sourceRev: Int = 0, val digest: String, val title: String, val origin: String = "", val published: String = "",
                            val added: Long, val model: String, val export: Boolean = false, val withdrawn: Long = 0, val seq: Int, val file: String? = null, val viewers: List<String>? = null,
                            val excerpts: Map<String, String>? = null, val category: String? = null) {
        val isAvailable get() = withdrawn == 0L
    }

    /** One line of the log. It is written whole or not at all, which makes a write atomic. */
    @Serializable
    internal class Commit(val version: Int, val id: String, val at: Long, val items: List<Item>) {
        /** Anything else that a Mac writes stays in its line. */
        @Serializable
        class Item(val project: Info? = null, val record: ResearchRecord? = null, val material: Material? = null)
    }

    /** What the lines of a log come to. */
    internal class Project(val id: String, private var _info: Info?) {
        val info get() = _info!!
        internal val history = mutableMapOf<String, List<ResearchRecord>>()
        private val clashes = mutableMapOf<String, MutableList<ResearchRecord>>()
        val materials = mutableMapOf<String, Material>()
        private val seen = mutableSetOf<String>()
        var seq = _info?.seq ?: 0
            private set
        /** The time of the latest commit. The next one is never earlier, whatever the clock says. */
        var latest = 0L
            private set

        fun apply(commit: Commit) {
            if (!seen.add(commit.id)) return
            latest = maxOf(latest, commit.at)
            for (item in commit.items) {
                item.project?.let { if (it.seq >= (_info?.seq ?: 0)) { _info = it; seq = maxOf(seq, it.seq) } }
                item.record?.let(::add)
                item.material?.let { new ->
                    val old = materials[new.id]
                    // A withdrawal holds in either order.
                    if (old == null || if (new.isAvailable == old.isAvailable) new.seq >= old.seq else !new.isAvailable) materials[new.id] = new
                    seq = maxOf(seq, new.seq)
                }
            }
        }

        fun add(record: ResearchRecord) {
            val versions = history[record.key].orEmpty()
            val same = versions.firstOrNull { it.rev == record.rev }
            if (same == null) history[record.key] = (versions + record).sortedBy { it.rev }
            // Two devices wrote the same version. Both are kept, and neither is picked silently.
            else if (record.type != "signal" && same.data != record.data) clashes.getOrPut(record.key) { mutableListOf(same) }.add(record)
            seq = maxOf(seq, record.seq)
        }

        fun copy() = Project(id, _info).also { new ->
            new.history += history
            clashes.forEach { (key, versions) -> new.clashes[key] = versions.toMutableList() }
            new.materials += materials
            new.seq = seq
            new.latest = latest
        }

        /** A later version settles a clash. Until then both versions are shown. */
        val conflicts: List<List<ResearchRecord>> get() = clashes.values.filter { rev(it[0].key) == it[0].rev }.sortedBy { it[0].key }.map { it.toList() }

        fun versions(key: String) = history[key].orEmpty()
        fun rev(key: String) = history[key]?.last()?.rev ?: 0
        fun record(key: String): ResearchRecord? = history[key]?.last()?.takeIf { it.data != null }
        val records get() = history.values.map { it.last() }.filter { it.data != null }.sortedBy { it.key }
        fun current(type: String) = records.filter { it.type == type }

        val name get() = info.data.text("name")
        val zone: ZoneId get() = try { ZoneId.of(info.data.text("timezone")) } catch (_: java.time.DateTimeException) { ZoneId.systemDefault() }
        val isArchived get() = info.state == "archived"

        /** What waits for the person on that day, the one that has waited longest first. */
        fun due(day: String): List<ResearchDue> {
            fun add(record: ResearchRecord, field: String) = record.text(field).takeIf { it.isNotEmpty() && it <= day }?.let { date ->
                ResearchDue("due:${record.key}:$date", date, record.type, record.id, listOf("statement", "question", "title").firstNotNullOfOrNull { name -> record.text(name).ifEmpty { null } }.orEmpty())
            }
            return (current("thesis").filter { it.text("status") !in listOf("refuted", "retired") }.map { add(it, "nextReview") } +
                current("task").filter { it.text("state") == "open" }.map { add(it, "due") } +
                current("event").filter { it.text("status") in listOf("expected", "confirmed", "postponed") }.map { add(it, "date") }).filterNotNull().sortedWith(compareBy({ it.date }, { it.key }))
        }
    }

    // Requests

    private val turns = Mutex()

    internal suspend fun judgementHistory(id: String, thesis: String): List<ResearchRecord>? = turns.withLock {
        try {
            val project = read(id).first
            val key = "thesis:$thesis"
            if (project.isArchived || project.record(key) == null) emptyList()
            else project.versions(key).asReversed().takeWhile { it.data != null }
        } catch (_: IOException) { null }
          catch (_: ResearchRefusal) { null }
          catch (_: SerializationException) { null }
    }

    /** Answers one request, with its fields. */
    internal suspend fun answer(operation: String, input: JsonObject): Transport.Reply = turns.withLock {
        try {
            Transport.Reply(200, value(operation, input).toString())
        } catch (refused: ResearchRefusal) {
            Transport.Reply(refused.status, jsonOf("error" to refused.reason).toString())
        } catch (_: IOException) {
            Transport.Reply(500, jsonOf("error" to if (operation in listOf("investment_create", "investment_write")) "storage_failed" else UNREADABLE).toString())
        } catch (_: SerializationException) {
            Transport.Reply(400, jsonOf("error" to "invalid_request").toString())
        }
    }

    private fun value(operation: String, input: JsonObject): JsonObject = when (operation) {
        "investment_list" -> JsonObject(mapOf("items" to JsonArray(all().filter { !it.isArchived }.map { format.encodeToJsonElement(shown(it)) }), "next" to JsonNull))
        "investment_today" -> JsonObject(mapOf("items" to JsonArray(all().filter { !it.isArchived }.mapNotNull { project ->
            val day = today(project)
            val due = project.due(day)
            val upcoming = project.due(java.time.LocalDate.parse(day).plusDays(7).toString()).filter { it.type == "task" && it.date > day }
            if (due.isEmpty() && upcoming.isEmpty()) null else JsonObject(mapOf("id" to JsonPrimitive(project.id), "name" to JsonPrimitive(project.name),
                "due" to format.encodeToJsonElement(due), "upcoming" to format.encodeToJsonElement(upcoming)))
        }), "next" to JsonNull))
        "investment_get" -> page(read(input.text("id")).first)
        "investment_material_read" -> {
            val project = read(input.text("id")).first
            val material = project.materials[input.text("material")] ?: throw ResearchRefusal(404, "not_found")
            val text = (if (project.isReadable(material.id)) frozen(project.id, material.digest) else null) ?: throw ResearchRefusal(404, "material_withdrawn")
            jsonOf("id" to material.id, "title" to material.title, "body" to text.substringBefore(SEPARATOR), "summary" to text.substringAfter(SEPARATOR, ""))
        }
        "investment_create" -> create(input)
        "investment_write" -> write(input)
        else -> throw ResearchRefusal(403, "primary_only")
    }

    private fun jsonOf(vararg fields: Pair<String, String>) = JsonObject(fields.associate { (name, value) -> name to JsonPrimitive(value) })
    private fun today(project: Project) = Instant.ofEpochSecond(now()).atZone(project.zone).toLocalDate().toString()

    private fun shown(project: Project) = project.info.let { ResearchProject(project.id, it.kind, it.state, it.lead, project.seq, it.seq, project.latest, it.data, "lead") }

    /** Always the whole project from the start, so that a record that is gone leaves the pages as well. */
    private fun page(project: Project): JsonObject {
        val materials = project.materials.values.map { ResearchMaterial(it.id, it.owner, it.kind, it.resource, it.digest, it.title, it.origin, it.published, project.isReadable(it.id), it.excerpts.orEmpty()) }
        val day = today(project)
        return format.encodeToJsonElement(ResearchPage(shown(project), project.records, reset = true, members = listOf(ResearchPage.Member(MEMBER, "我")), materials = materials, today = day, due = project.due(day),
                                                       conflicts = project.conflicts, overtaken = overtaken(project))) as JsonObject
    }

    // Changes

    private fun receipt(id: String, rev: Int) = JsonObject(mapOf("id" to JsonPrimitive(id), "rev" to JsonPrimitive(rev)))

    private fun create(input: JsonObject): JsonObject {
        val request = input.text("request").lowercase()
        val kind = input.text("kind")
        val data = input["data"] as? JsonObject
        if (request.isEmpty() || kind !in ResearchWords.kinds || data == null) throw ResearchRules.bad()
        // The same request again makes no second project.
        val id = PREFIX + fingerprint(request.toByteArray()).take(12)
        if (File(folder(id), LOG).exists()) return receipt(id, 1)
        ResearchRules.checkProject(data)
        val info = Info(kind, lead = MEMBER, seq = 1, data = data)
        val baseline = if (kind != "enterprise") null else ResearchRecord("option", "baseline", 1, 2, now(), MEMBER, JsonObject(mapOf("name" to JsonPrimitive("维持现状或暂缓"), "baseline" to JsonPrimitive(true))))
        folder(id).makeFolder()
        append(Commit(1, request, now(), listOfNotNull(Commit.Item(project = info), baseline?.let { Commit.Item(record = it) })), id)
        return receipt(id, 1)
    }

    private fun write(input: JsonObject): JsonObject {
        val id = input.text("id")
        val request = input.text("request").lowercase()
        val (project, commits) = read(id)
        // The same request is stored once, however often it is sent.
        if (request in commits) return receipt(id, project.seq)
        if (request.isEmpty()) throw ResearchRules.bad()
        if (project.isArchived) throw ResearchRefusal(409, "archived")
        val time = maxOf(now(), project.latest)
        val next = project.copy()
        val items = mutableListOf<Commit.Item>()
        // The same text of the same source is there already. The new records quote that one.
        var renamed: Pair<String, String>? = null
        (input["material"] as? JsonObject)?.let { material ->
            val (name, added) = add(material, project, time)
            if (added == null) renamed = material.text("id") to name else {
                items += Commit.Item(material = added)
                next.apply(Commit(1, request, time, items.toList()))
            }
        }
        val changes = (input["changes"] as? JsonArray).orEmpty().map { one ->
            val change = one as? JsonObject ?: throw ResearchRules.bad()
            val base = (change["base"] as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull ?: throw ResearchRules.bad()
            // No data deletes, which only comes up when the person keeps the side that had deleted.
            var data = if (change["data"] is JsonNull) null else change["data"] as? JsonObject ?: throw ResearchRules.bad()
            renamed?.let { (asked, known) -> data?.takeIf { it.text("material") == asked }?.let { data = JsonObject(it + ("material" to JsonPrimitive(known))) } }
            ResearchChange(change.text("type"), change.text("id"), base, data)
        }
        if (changes.isNotEmpty()) items += stage(changes, next, time).map { Commit.Item(record = it) }
        if (items.isEmpty()) return receipt(id, project.seq)
        append(Commit(1, request, time, items), id)
        return receipt(id, next.seq)
    }

    /** Checks the changes against [next], which holds them afterwards, and returns the records to store. */
    private fun stage(changes: List<ResearchChange>, next: Project, time: Long): List<ResearchRecord> {
        if (changes.size > MOST_CHANGES || changes.map { it.key }.toSet().size != changes.size) throw ResearchRules.bad()
        for (change in changes) {
            if (change.type !in ResearchRules.types) throw ResearchRefusal(403, "primary_only")
            if (!ResearchRules.isID(change.id) || change.base < 0) throw ResearchRules.bad()
            // An entry of the diary is kept as it was first written.
            if (change.type == "decision" && next.rev(change.key) > 0) throw ResearchRefusal(409, "append_only")
        }
        if (changes.any { it.base != next.rev(it.key) }) throw ResearchRefusal(409, "revision_conflict")
        val before = changes.associate { it.key to next.record(it.key) }
        val found = changes.mapNotNull { change ->
            val data = change.data?.let(::JsonObject)
            if (data == null) {
                if (change.type !in choosable || next.record(change.key) == null) throw ResearchRules.bad()
                next.add(ResearchRecord(change.type, change.id, change.base + 1, next.seq + 1, time, MEMBER, null))
                return@mapNotNull null
            }
            if (data.toString().toByteArray().size > RECORD_BYTES) throw ResearchRefusal(413, "project_limit")
            ResearchRules.check(change.type, data).also { next.add(ResearchRecord(change.type, change.id, change.base + 1, next.seq + 1, time, MEMBER, data)) }
        }
        for (one in found) {
            if (one.records.any { next.record(it) == null } || one.materials.any { next.materials[it]?.isAvailable != true }) throw ResearchRefusal(400, "missing_reference")
            if (one.members.any { it != MEMBER }) throw ResearchRules.bad()
        }
        val records = changes.map { next.versions(it.key).last() }
        for (record in records) if (record.data != null) verify(record, before[record.key]?.data, next) else if (isQuoted(record, next)) throw ResearchRefusal(409, "still_referenced")
        if (next.records.size > MOST_RECORDS) throw ResearchRefusal(413, "project_limit")
        val stored = records.map { if (it.type == "decision") it.copy(data = JsonObject(it.data!! + ("snapshot" to snapshot(next, it.key, time)))) else it }
        val settled = next.settleSignals(stored, time)
        return stored + settled + next.refreshSignals(time)
    }

    /** Whether another record names this one. Ids are too long to be met by chance. */
    private fun isQuoted(gone: ResearchRecord, project: Project): Boolean {
        fun names(value: JsonElement): Boolean = when (value) {
            is JsonObject -> value.any { (name, one) -> name != "snapshot" && names(one) }
            is JsonArray -> value.any(::names)
            is JsonPrimitive -> value.isString && value.content == gone.id
        }
        return project.records.any { it.type != "signal" && it.data?.let(::names) == true }
    }

    private fun verify(record: ResearchRecord, old: JsonObject?, project: Project) {
        val data = record.data!!
        when (record.type) {
            "thesis" -> if (old != null && "reason" !in data) throw ResearchRefusal(400, "reason_required")
            "metric" -> {
                if ("subject" in data && data["subject"] != old?.get("subject")) throw ResearchRules.bad()
                if (old != null && listOf("unit", "currency", "scope", "span").any { old[it] != data[it] } && project.current("observation").any { it.text("metric") == record.id }) throw ResearchRefusal(409, "metric_in_use")
            }
            "observation" -> {
                if (old != null && (old["confirmed"] as? JsonPrimitive)?.booleanOrNull == true && old.text("kind") == "actual" && VALUE_FIELDS.any { old[it] != data[it] } && "correction" !in data)
                    throw ResearchRefusal(400, "correction_required")
                // What a person changed is no longer what the source reported.
                if (old != null && "feed" in data && data["feed"] == old["feed"] && listOf("metric", "period", "value", "missing").any { old[it] != data[it] }) throw ResearchRules.bad()
                val identity = identity(data, project)
                if (project.current("observation").any { it.id != record.id && identity(it.data!!, project) == identity }) throw ResearchRefusal(409, "duplicate_observation")
            }
            "evidence" -> {
                val material = project.materials[data.text("material")]
                val text = material?.takeIf { project.isReadable(it.id) }?.let { frozen(project.id, it.digest) } ?: throw ResearchRefusal(400, "missing_reference")
                if (ResearchPlaces.quote(ResearchText(material.id, "", "", text.substringBefore(SEPARATOR), text.substringAfter(SEPARATOR, "")), data["position"] as? JsonObject) == null) throw ResearchRules.bad()
            }
            "link" -> if (project.current("link").any { it.id != record.id && it.text("evidence") == data.text("evidence") && it.data!!["target"] == data["target"] }) throw ResearchRefusal(409, "duplicate_link")
            "decision" -> if (project.info.kind == "enterprise" || (data.text("action") in listOf("track", "adjust", "respond")) != (project.info.kind == "competition")) throw ResearchRules.bad()
        }
    }

    /** Two figures with the same one stand for the same thing. */
    private fun identity(data: JsonObject, project: Project): List<String> {
        val metric = project.record("metric:" + data.text("metric"))?.data
        val period = data["period"] as? JsonObject
        return listOf(data.text("metric"), period.text("type"), period.text("year"), period.text("n"), data.text("kind"), data.text("scenario"), data.text("scope").ifEmpty { metric.text("scope") }, data.text("span").ifEmpty { metric.text("span") })
    }

    /** What was known when an entry was written. Pointers are enough: a stored version is never rewritten. */
    private fun snapshot(project: Project, except: String, time: Long): JsonObject {
        val records = project.records.filter { it.key != except && (it.type != "opinion" || isOpened(it, project, time)) }
        val fields = mutableMapOf<String, JsonElement>(
            "records" to JsonArray(records.map { JsonArray(listOf(JsonPrimitive(it.type), JsonPrimitive(it.id), JsonPrimitive(it.rev))) }),
            "materials" to JsonArray(project.materials.values.filter { it.isAvailable }.sortedBy { it.id }.map { JsonArray(listOf(JsonPrimitive(it.id), JsonPrimitive(it.digest))) }))
        // Subjects have no versions of their own, so what they were called is kept here.
        val named = (project.info.data["subjects"] as? JsonArray).orEmpty().mapNotNull { one -> (one as? JsonObject)?.takeIf { it.text("id").isNotEmpty() }?.let { it.text("id") to it.text("name") } }.sortedBy { it.first }
        if (named.isNotEmpty()) fields["subjects"] = JsonArray(named.map { (id, name) -> JsonArray(listOf(JsonPrimitive(id), JsonPrimitive(name))) })
        return JsonObject(fields)
    }

    /** A sealed opinion is in no entry of the diary. It opens once all have submitted or the day has passed. */
    private fun isOpened(opinion: ResearchRecord, project: Project, time: Long): Boolean {
        if (opinion.text("state") != "submitted") return false
        val round = project.record("round:" + opinion.text("round")) ?: return false
        if (round.data?.get("cancelled") != null) return false
        val zone = try { ZoneId.of(round.text("timezone")) } catch (_: java.time.DateTimeException) { project.zone }
        if (Instant.ofEpochSecond(time).atZone(zone).toLocalDate().toString() > round.text("due")) return true
        val submitted = project.current("opinion").count { it.text("round") == round.id && it.data?.get("to") == null && it.text("state") == "submitted" }
        return submitted >= ((round.data?.get("reviewers") as? JsonArray)?.size ?: Int.MAX_VALUE)
    }

    /** Freezes the text of an article. The second is null when the project has it already. */
    private fun add(input: JsonObject, project: Project, time: Long): Pair<String, Material?> {
        val id = input.text("id")
        val body = ResearchPlaces.clean(input.text("text"))
        val summary = ResearchPlaces.clean(input.text("summary"))
        if (!ResearchRules.isID(id) || !SparkText.hasVisibleText(body)) throw ResearchRules.bad()
        val data = (body + if (summary.isEmpty()) "" else SEPARATOR + summary).toByteArray()
        if (data.size > TEXT_BYTES) throw ResearchRefusal(413, "project_limit")
        val digest = fingerprint(data)
        val resource = input.text("resource").ifEmpty { "text:" + digest.take(32) }
        project.materials.values.firstOrNull { it.isAvailable && it.digest == digest && it.resource == resource }?.let { return it.id to null }
        if (id in project.materials) throw ResearchRefusal(409, "revision_conflict")
        val texts = File(folder(project.id), TEXTS)
        texts.makeFolder()
        // The limits of the Mac, so that a project that was filled here can go there.
        val held = (texts.listFiles() ?: throw IOException("unreadable")).sumOf { it.length() }
        if (held + data.size > ALL_TEXT_BYTES || project.materials.values.count { it.isAvailable } >= MOST_MATERIALS) throw ResearchRefusal(413, "project_limit")
        File(texts, "$digest.txt").replace(data)
        return id to Material(id, MEMBER, "document", resource, (input["rev"] as? JsonPrimitive)?.intOrNull ?: 0, digest, input.text("title").let { if (it.codePointCount(0, it.length) > 300) it.firstPoints(300) else it },
                              added = time, model = "external", seq = project.seq + 1)
    }

    // Files

    private fun folder(id: String) = File(root, id)

    /** The text with this digest. Null when it is missing or reads otherwise. */
    private fun frozen(id: String, digest: String): String? = File(File(folder(id), TEXTS), "$digest.txt").contents()?.takeIf { fingerprint(it) == digest }?.let { String(it) }

    /** Those that cannot be read are left out, and stay as they are on the disk. */
    private fun all(): List<Project> {
        if (!root.exists()) return emptyList()
        val names = names()
        var problem: Exception? = null
        val found = names.mapNotNull { try { read(it).first } catch (failure: IOException) { problem = failure; null } catch (failure: ResearchRefusal) { problem = failure; null } }
        // This must not look like having no project.
        if (found.isEmpty()) problem?.let { throw it }
        return found
    }

    // A folder without a log is what stays of a start that failed. It is no project.
    private fun names() = (root.list() ?: throw IOException("unreadable")).filter { isName(it) && File(folder(it), LOG).exists() }.sorted()

    private fun isName(id: String) = id.startsWith(PREFIX) && '/' !in id && id.length <= 200

    @Serializable
    private class Version(val version: Int)

    /** The commits in the order of their time. */
    private fun commits(id: String): List<Commit> {
        if (!isName(id)) throw ResearchRefusal(404, "not_found")
        val data = File(folder(id), LOG).contents() ?: throw ResearchRefusal(404, "not_found")
        return String(data).split('\n').filter { it.isNotBlank() }.mapNotNull { line ->
            val commit = decodeOrNull<Commit>(line)
            // A newer version may have changed what a line holds. Nothing may be written over it.
            if ((commit?.version ?: decodeOrNull<Version>(line)?.version ?: 1) != 1) throw ResearchRefusal(409, "newer_version")
            commit
        }.sortedBy { it.at }
    }

    private fun read(id: String): Pair<Project, Set<String>> {
        val commits = commits(id)
        if (commits.none { commit -> commit.items.any { it.project != null } }) throw ResearchRefusal(500, UNREADABLE)
        return Project(id, null).also { commits.forEach(it::apply) } to commits.mapTo(HashSet()) { it.id }
    }

    /** The whole log is written anew beside the old one, so a line is there completely or not at all. Every other line stays as it is. */
    private fun append(commit: Commit, id: String) {
        val file = File(folder(id), LOG)
        val old = file.contents() ?: ByteArray(0)
        val line = (sorted(format.encodeToJsonElement(commit)).toString() + "\n").toByteArray()
        val new = (if (old.isNotEmpty() && old.last() != '\n'.code.toByte()) old + '\n'.code.toByte() else old) + line
        if (new.size > LOG_BYTES) throw ResearchRefusal(413, "project_limit")
        file.replace(new)
    }

    private fun sorted(value: JsonElement): JsonElement = when (value) {
        is JsonObject -> JsonObject(value.toSortedMap().mapValues { sorted(it.value) })
        is JsonArray -> JsonArray(value.map(::sorted))
        else -> value
    }

    // With the person's own Mac

    /** What this phone holds of one project. */
    internal class Held(val lines: List<ResearchLog.Line>, /** The digests of its texts. */ val texts: Set<String>)

    /** Every project here by its id, with its lines in order and the digests of its texts. */
    internal suspend fun held(): Map<String, Held> = turns.withLock { if (!root.exists()) emptyMap() else names().associateWith(::holding) }

    internal suspend fun held(id: String): Held = turns.withLock { holding(id) }

    private fun holding(id: String): Held {
        val data = File(folder(id), LOG).contents() ?: ByteArray(0)
        val texts = File(folder(id), TEXTS).list().orEmpty().filter { it.endsWith(".txt") }
        return Held(ResearchLog.lines(data), texts.mapTo(HashSet()) { it.removeSuffix(".txt") })
    }

    internal suspend fun textData(id: String, digest: String): ByteArray? = turns.withLock { frozen(id, digest)?.toByteArray() }

    /**
     * Lines that the Mac has. It is the one that rewrites a line, so its words of a commit count. [onMac] names all the commits that
     * the Mac has.
     */
    internal suspend fun receive(id: String, lines: List<ByteArray>, onMac: Set<String>): Unit = turns.withLock {
        if (!isName(id)) return@withLock
        val file = File(folder(id), LOG)
        val old = file.contents() ?: ByteArray(0)
        val new = ResearchLog.merge(old, lines, replacing = true)?.takeIf { it.size <= LOG_BYTES } ?: return@withLock
        fun commits(all: List<ByteArray>) = all.mapNotNull { decodeOrNull<Commit>(it.decodeToString()) }
        if (commits(ResearchLog.lines(new).map { it.data }).none { commit -> commit.items.any { it.project != null } }) return@withLock
        folder(id).makeFolder()
        val had = ResearchLog.lines(old)
        val known = had.mapTo(HashSet()) { it.id }
        // Noted before the lines are written, which make the two sides look alike.
        note(id, commits(had.filter { it.id !in onMac }.map { it.data }), commits(lines.filter { line -> ResearchLog.id(line)?.let { it !in known } == true }))
        file.replace(new)
        discardUnused(id)
    }

    /** A text that the Mac has. It is kept only when a material of the project still quotes it. */
    internal suspend fun receive(id: String, text: ByteArray): Unit = turns.withLock {
        val project = try { read(id).first } catch (_: ResearchRefusal) { return@withLock }
        val digest = fingerprint(text)
        if (project.materials.values.none { it.isAvailable && it.digest == digest }) return@withLock
        val texts = File(folder(id), TEXTS)
        texts.makeFolder()
        File(texts, "$digest.txt").replace(text)
    }

    /** A withdrawn text goes as soon as no other material of the project has the same words. */
    private fun discardUnused(id: String) {
        val project = try { read(id).first } catch (_: ResearchRefusal) { return } catch (_: IOException) { return }
        val used = project.materials.values.filter { it.isAvailable }.mapTo(HashSet()) { it.digest }
        project.materials.values.map { it.digest }.filter { it !in used && ResearchRules.isID(it) }.forEach { File(File(folder(id), TEXTS), "$it.txt").delete() }
    }

    /** The projects that the library with this name has had. One of them that is gone there was taken away on the Mac. */
    internal suspend fun synced(library: String): Set<String> = turns.withLock { ledger()[library].orEmpty() }

    internal suspend fun remember(id: String, library: String): Unit = turns.withLock {
        val all = ledger()
        if (id in all[library].orEmpty()) return@withLock
        root.makeFolder()
        File(root, SYNCED).replace(format.encodeToString(all + (library to all[library].orEmpty() + id)).toByteArray())
    }

    private fun ledger(): Map<String, Set<String>> {
        val data = File(root, SYNCED).contents() ?: return emptyMap()
        // Starting over would bring back what was taken away on the Mac.
        return decodeOrNull<Map<String, Set<String>>>(String(data)) ?: throw IOException("unreadable")
    }

    /** A version that lost to later ones of the other side, kept until the person chooses. */
    @Serializable
    private class Kept(val lost: ResearchRecord, val lostOnMac: Boolean)

    private val choosable = setOf("thesis", "evidence", "link", "task", "metric", "observation")

    private fun kept(id: String): Map<String, Kept> {
        val data = File(folder(id), OVERTAKEN).contents() ?: return emptyMap()
        // A broken note must not stop the project from opening or syncing. The log still has every version.
        return decodeOrNull<Map<String, Kept>>(String(data)) ?: emptyMap()
    }

    private fun keep(all: Map<String, Kept>, id: String) = File(folder(id), OVERTAKEN).replace(format.encodeToString(all).toByteArray())

    /** The person has chosen. */
    internal suspend fun settled(id: String, key: String): Unit = turns.withLock {
        val all = kept(id)
        if (key in all) keep(all - key, id)
    }

    /**
     * Records that each side changed since they last met, one of them more often than the other. The log keeps both versions,
     * but the project shows only the later one, so the other is noted for the person.
     */
    private fun note(id: String, phone: List<Commit>, mac: List<Commit>) {
        fun last(commits: List<Commit>): Map<String, ResearchRecord> {
            val found = linkedMapOf<String, ResearchRecord>()
            for (record in commits.flatMap { it.items }.mapNotNull { it.record }) if (record.type in choosable && record.rev >= (found[record.key]?.rev ?: 0)) found[record.key] = record
            return found
        }
        val theirs = last(mac)
        val all = kept(id).toMutableMap()
        var changed = false
        for ((key, one) in last(phone)) {
            // With the same version number the project itself shows both.
            val other = theirs[key] ?: continue
            if (one.rev == other.rev || one.data == other.data) continue
            all[key] = Kept(if (one.rev < other.rev) one else other, one.rev > other.rev)
            changed = true
        }
        if (changed) keep(all, id)
    }

    private fun overtaken(project: Project): List<ResearchOvertaken> {
        val clashing = project.conflicts.mapTo(HashSet()) { it[0].key }
        return kept(project.id).toSortedMap().mapNotNull { (key, one) ->
            val current = project.versions(one.lost.key).lastOrNull()
            if (key in clashing || current == null || current.data == one.lost.data) null else ResearchOvertaken(one.lost, current, one.lostOnMac)
        }
    }

    // Onto a service

    /** One change as it goes to a service. */
    @Serializable
    internal class Sent(val type: String, val id: String, val base: Int, val data: JsonObject)

    /** [material] is without its text, which [digest] names. */
    @Serializable
    internal class Write(val request: String, val changes: List<Sent>, val material: JsonObject? = null, val digest: String? = null)

    /** One project on its way to one account of a service. The writes are laid down before the first is sent, so that a broken connection is followed by the same ones. */
    @Serializable
    internal data class Upload(val request: String, val kind: String, val name: String, val zone: String, val writes: List<Write>, val sent: Int = 0,
                               /** The id on the service, once it has started the project. */ val project: String? = null, /** When everything was there. */ val finished: Long? = null)

    private fun uploads(id: String): Map<String, Upload> {
        val data = File(folder(id), UPLOADS).contents() ?: return emptyMap()
        // Starting over would put the project there twice.
        return decodeOrNull<Map<String, Upload>>(String(data)) ?: throw IOException("unreadable")
    }

    internal suspend fun keep(upload: Upload, id: String, place: String) = turns.withLock { store(upload, id, place) }
    private fun store(upload: Upload, id: String, place: String) = File(folder(id), UPLOADS).replace(format.encodeToString(uploads(id) + (place to upload)).toByteArray())

    /** When the project was put on this service. Null when it was not, or not completely. */
    internal suspend fun uploaded(id: String, place: String): Long? = turns.withLock { try { uploads(id)[place]?.finished } catch (_: IOException) { null } }

    /** What is left to send. */
    internal suspend fun upload(id: String, place: String): Upload = turns.withLock {
        val known = uploads(id)[place]
        // As long as the service has not started the project, what was written meanwhile goes along.
        if (known != null && (known.finished != null || known.project != null)) return@withLock known
        plan(id, known?.request ?: UUID.randomUUID().toString()).also { store(it, id, place) }
    }

    /** The parts of a text that a service is given. */
    internal suspend fun words(id: String, digest: String): Map<String, JsonElement>? = turns.withLock {
        frozen(id, digest)?.let { mapOf("text" to JsonPrimitive(it.substringBefore(SEPARATOR)), "summary" to JsonPrimitive(it.substringAfter(SEPARATOR, ""))) }
    }

    /** Whether both ends of a link go along. */
    private fun holds(link: JsonObject, live: Set<String>) = "evidence:" + link.text("evidence") in live && (link["target"] as? JsonObject).let { it.text("type") + ":" + it.text("id") } in live

    /** The rules are those of `StudyUpload.swift`: what stands now goes along, with the versions that led there. What was deleted or withdrawn stays behind. */
    private fun plan(id: String, request: String): Upload {
        val project = read(id).first
        val live = project.records.filter { it.type in ResearchRules.types && (it.type != "decision" || it.text("kind") == "diary") }.mapTo(HashSet()) { it.key }
        val texts = sortedMapOf<String, Material>()
        for (record in project.current("evidence")) {
            val material = project.materials[record.text("material")]?.takeIf { it.isAvailable && frozen(id, it.digest) != null }
            if (material == null) live -= record.key else texts[material.id] = material
        }
        for (record in project.current("link")) if (!holds(record.data!!, live)) live -= record.key
        // The service keeps one material for one text, so the others point to it.
        val first = mutableMapOf<String, Material>()
        val same = texts.mapValues { (_, material) -> first.getOrPut(material.digest) { material } }

        val writes = mutableListOf<Write>()
        val versions = mutableMapOf<String, Pair<Int, Int>>()
        val brought = mutableSetOf<String>()
        val done = mutableSetOf<String>()
        for (commit in commits(id)) {
            if (!done.add(commit.id)) continue
            var changes = mutableListOf<Sent>()
            var material: Material? = null
            var part = 0
            fun close() {
                if (changes.isEmpty()) return
                writes += Write("$request-${commit.id}-$part", changes, material?.let(::described), material?.digest)
                changes = mutableListOf()
                material = null
                part += 1
            }
            for (record in commit.items.mapNotNull { it.record }) {
                val data = record.data ?: continue
                val (rev, count) = versions[record.key] ?: (0 to 0)
                // A second version with the same number lost to the first.
                if (record.key !in live || record.rev <= rev || record.type == "link" && !holds(data, live)) continue
                var fields: Map<String, JsonElement> = data - setOf("snapshot", "conditions", "signal", "memo") - if (record.type == "evidence") emptySet() else setOf("subject")
                (data["tasks"] as? JsonArray)?.let { all -> fields = fields + ("tasks" to JsonArray(all.filter { "task:" + (it as? JsonPrimitive)?.content in live })) }
                var new: Material? = null
                if (record.type == "evidence") {
                    val used = same[record.text("material")] ?: continue
                    fields = fields + ("material" to JsonPrimitive(used.id))
                    if (brought.add(used.id)) new = used
                }
                // A write takes one new material and twenty changes.
                if (new != null && material != null || changes.size == MOST_CHANGES) close()
                if (new != null) material = new
                changes += Sent(record.type, record.id, count, JsonObject(fields))
                versions[record.key] = record.rev to count + 1
            }
            close()
        }
        return Upload(request, project.info.kind, project.name, project.info.data.text("timezone").ifEmpty { "UTC" }, writes)
    }

    private fun described(material: Material) = JsonObject(mapOf(
        "id" to material.id, "kind" to if (material.kind in listOf("manual", "pdf", "transcript")) material.kind else "document",
        // The service takes no text without a name.
        "title" to if (SparkText.hasVisibleText(material.title)) material.title else "未命名", "origin" to material.origin, "published" to material.published).filterValues { it.isNotEmpty() }.mapValues { JsonPrimitive(it.value) })

    internal companion object {
        /** Ids of projects that were made on a phone start with this. Everything else belongs to a service. */
        const val PREFIX = "phone-"
        /** Who is meant by the person of this phone, as the Mac names the person of its own library. */
        const val MEMBER = "local"
        /** The folder in the library. This and the names below are the same on every client. */
        const val FOLDER = "研究项目"
        const val LOG = "项目.jsonl"
        const val TEXTS = "原文"
        private const val UPLOADS = "上传.json"
        private const val SYNCED = "synced.json"
        private const val OVERTAKEN = "两处改过.json"
        /** A project that came from a Mac, and so goes back only to a library that has had it. */
        private const val BROUGHT = "phone-mac-"

        /** The name of the folder on the Mac. A project made here keeps its name there. */
        fun macName(id: String) = id.removePrefix(BROUGHT)
        /** The id here of a project of the Mac. */
        fun nameOfMac(id: String) = if (id.startsWith(PREFIX) && !id.startsWith(BROUGHT)) id else BROUGHT + id
        fun isFromMac(id: String) = id.startsWith(BROUGHT)
        /** What is there cannot be read. It is another matter than a full disk. */
        const val UNREADABLE = "storage_unreadable"
        private const val SEPARATOR = '\u001e'

        private const val MOST_CHANGES = 20
        private const val MOST_RECORDS = 5000
        private const val MOST_MATERIALS = 200
        private const val RECORD_BYTES = 64 * 1024
        private const val TEXT_BYTES = 2 * 1024 * 1024
        private const val ALL_TEXT_BYTES = 64L * 1024 * 1024
        private const val LOG_BYTES = 128 * 1024 * 1024

        /** The other clients miss a field that is left out, and take none that is null. */
        private val format = Json { encodeDefaults = true; explicitNulls = false }

        fun isOperation(name: String) = name.startsWith("investment_")
    }
}
