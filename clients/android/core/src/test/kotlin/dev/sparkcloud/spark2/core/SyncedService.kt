package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** A service that keeps the articles and the personal state of one member by the rules of `workspace.py`, `continuity.py` and `exact_marks.py`. */
class SyncedService : Transport {
    /** An older service does not say in its lists which version the notes have. */
    var tellsVersions = true
    /** The service cannot say whether an article is a report. */
    var reportsFail = false
    /** What an episode says besides its text. */
    var summary = ""

    class Article(var title: String, var body: String, var rev: Int = 1, var archived: Boolean = false, var shared: Boolean = false, var category: String = "", var source: String = "",
                  var files: List<Map<String, String>> = emptyList(), starred: Boolean = false, remark: String = "",
                  var owner: String = "owner", var link: String? = null, var updated: Long = 100, var summary: String = "", var textRev: Int? = null,
                  /** "job" is an episode that the service wrote. */ var kind: String = "doc", var video: String? = null, var track: String? = null, var size: Long? = null) {
        var version = 0
        val fields = mutableMapOf<String, JsonElement>()
        var marks = mapOf<String, Map<String, JsonElement>>()
        /** The place and the notes of whole paragraphs. */
        var readingVersion = 0
        var paragraph = 0
        var notes = emptyList<JsonElement>()

        init {
            if (starred) fields["starred"] = JsonPrimitive(true)
            if (remark.isNotEmpty()) fields["remark"] = JsonPrimitive(remark)
            if (fields.isNotEmpty()) version = 1
        }

        var remark
            get() = fields["remark"]?.jsonPrimitive?.content.orEmpty()
            set(value) { fields["remark"] = JsonPrimitive(value); version += 1 }
        var starred
            get() = on("starred")
            set(value) { fields["starred"] = JsonPrimitive(value); version += 1 }
        fun on(name: String) = fields[name]?.jsonPrimitive?.content == "true"
        var tags: List<String>
            get() = fields["tags"]?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()
            set(value) { fields["tags"] = JsonArray(value.map(::JsonPrimitive)); version += 1 }
        val markNotes get() = marks.values.map { it.getValue("note").jsonPrimitive.content }

        fun rewrite(body: String, rev: Int = this.rev + 1) { this.body = body; this.rev = rev }
    }

    val base = FakeService().also {
        it.state = "allowed"
        it.abilities = mapOf("library" to mapOf("version" to 1, "labels" to true, "filters" to true, "lists" to true, "brief" to false),
                             "continuity" to mapOf("version" to 1, "personal" to true, "exactMarks" to true))
    }
    val articles = mutableMapOf<String, Article>()
    var away = false
    var expired = false
    var refusesPut: Int? = null
    var isFull = false
    /** Changes when the service was set back to a backup. */
    var restored: String? = null
    /** Reading these fails. */
    var corrupt = setOf<String>()
    /** Replies of these operations get lost once. */
    var earlier = emptyList<Map<String, Any>>()
    val losing = mutableSetOf<String>()
    /** After such a loss nothing answers any more. */
    var breaksOff = false
    /** Another member of the workspace has these. */
    var taken = setOf<String>()
    /** Texts do not get through, and everything small does. */
    var isWeak = false
    var uploads = 0
    /** These are too long for the network. */
    var endless = setOf<String>()
    val reports = mutableSetOf<String>()
    var refusedQuotes = setOf<String>()
    var most = 500
    /** Answers about the notes, and replies to their saves, take this long. */
    var slow = 0L
    var slowSaves = 0L
    /** Another device writes these just before the next save arrives. */
    var rival: String? = null
    val operations = mutableListOf<String>()
    /** When this device came before, as `visit` answers. */
    var visited: Long? = null
    private val receipts = mutableMapOf<String, Int>()

    fun put(id: String, article: Article) { articles[id] = article }
    fun did(vararg names: String) = operations.any { it in names }

    override suspend fun send(message: Transport.Message): Transport.Reply {
        if (away) throw ReadingProblem(Kind.UNREACHABLE)
        val operation = message.url.substringAfterLast('/')
        val input = json.parseToJsonElement(message.body).jsonObject
        operations += operation
        fun reply(value: Any?, status: Int = 200): Transport.Reply {
            if (losing.remove(operation)) { away = breaksOff; throw ReadingProblem(Kind.LOST) }
            return Transport.Reply(status, jsonOf(value).toString())
        }
        fun refusal(status: Int, reason: String) = reply(mapOf("error" to reason), status)
        fun conflict() = refusal(409, "revision_conflict")
        fun number(name: String) = input.getValue(name).jsonPrimitive.int
        fun text(name: String) = input[name]?.takeIf { it !is JsonNull }?.jsonPrimitive?.content
        if (expired) return reply(mapOf("error" to "access_denied", "expired" to true), 403)
        val id = text("id") ?: input["target"]?.jsonObject?.getValue("id")?.jsonPrimitive?.content ?: ""
        val article = articles[id]
        return when (operation) {
            "shelf" -> reply(mapOf("items" to articles.filter { !it.value.archived && (text("query").isNullOrEmpty() || text("query")!! in it.value.body) && (text("owned") != "mine" || it.value.owner == (base.abilities["member"] ?: "owner")) }.toSortedMap().map { (id, one) ->
                mapOf("kind" to one.kind, "id" to id, "title" to one.title, "rev" to one.rev, "updated" to one.updated, "size" to one.size, "track" to one.track, "owner" to one.owner, "link" to one.link, "textRev" to one.textRev, "shared" to one.shared, "category" to one.category,
                      "source" to one.source, "summary" to one.summary, "read" to one.on("read"), "starred" to one.starred, "later" to one.on("later"), "notes" to one.marks.size) + if (tellsVersions) mapOf("personal" to one.version) else emptyMap()
            }, "next" to null))
            "visit" -> reply(mapOf("since" to visited, "count" to 0))
            "versions" -> reply(input.getValue("ids").jsonArray.map { it.jsonPrimitive.content }.filter { articles[it]?.archived == false }.associateWith { articles.getValue(it).rev })
            "pull" -> reply(mapOf("items" to articles.toSortedMap().map { (id, one) -> mapOf("id" to id, "title" to one.title, "rev" to one.rev, "owner" to "owner", "archived" to one.archived) }, "next" to null))
            "report_get" -> if (reportsFail) refusal(500, "unavailable") else if (id in reports) reply(mapOf("id" to id)) else refusal(404, "not_found")
            "read" -> when {
                article == null -> refusal(404, "not_found")
                id in endless -> throw ReadingProblem(Kind.LOST)
                id in corrupt -> refusal(500, "attachment_corrupt")
                else -> reply(mapOf("id" to id, "title" to article.title, "rev" to article.rev, "owner" to "owner", "archived" to article.archived, "shared" to article.shared,
                                    "body" to article.body, "attachments" to article.files))
            }
            "reader" -> if (article == null || article.archived) refusal(404, "not_found") else
                reply(mapOf("kind" to article.kind, "id" to id, "title" to article.title, "rev" to article.rev, "updated" to article.updated, "video" to article.video, "body" to article.body, "summary" to summary, "section" to "body",
                            "paragraph" to article.paragraph, "marks" to article.notes, "version" to article.readingVersion, "owner" to article.owner, "shared" to article.shared))
            "reading_earlier" -> reply(mapOf("items" to earlier, "rev" to article!!.rev, "version" to article.readingVersion, "more" to false))
            "reading_save" -> {
                val settled = input["settled"]?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()
                if (number("version") != article!!.readingVersion || number("rev") != article.rev) return conflict()
                earlier = earlier.filterNot { it["id"] in settled }
                article.readingVersion += 1
                article.paragraph = number("paragraph")
                article.notes = input.getValue("marks").jsonArray
                reply(mapOf("version" to article.readingVersion))
            }
            "put" -> {
                val refused = refusesPut
                when {
                    isFull -> return refusal(413, "storage_limit")
                    refused != null -> return refusal(refused, "too_large")
                    isWeak -> { uploads += 1; throw ReadingProblem(Kind.LOST) }
                    id in taken -> return refusal(403, "not_owner")
                    number("base") != (article?.rev ?: 0) || article?.archived == true -> return conflict()
                }
                val new = article ?: Article("", "", 0).also { articles[id] = it }
                new.title = text("title")!!
                new.rewrite(text("body")!!)
                new.shared = false
                text("category")?.let { new.category = it }
                text("source")?.let { new.source = it }
                input["attachments"]?.let { files -> new.files = files.jsonArray.map { file -> file.jsonObject.mapValues { it.value.jsonPrimitive.content } } }
                reply(mapOf("id" to id, "rev" to new.rev))
            }
            "archive", "restore" -> {
                if (article == null || number("rev") != article.rev || article.archived != (operation == "restore")) return conflict()
                article.archived = !article.archived
                article.rev += 1
                article.shared = false
                reply(mapOf("id" to id, "rev" to article.rev, "archived" to article.archived))
            }
            "personal_get" -> {
                if (article == null) return refusal(404, "not_found")
                val state = mapOf("version" to article.version, "sourceRev" to 1, "rev" to article.rev, "fields" to article.fields + ("marksByID" to article.marks)) +
                    if (restored == null) emptyMap() else mapOf("restored" to restored)
                val answer = reply(state)
                delay(slow)
                answer
            }
            "personal_patch" -> {
                receipts[text("request")]?.let { return reply(mapOf("version" to it, "confirmedAt" to 9)) }
                if (article == null) return refusal(404, "not_found")
                rival?.let { words ->
                    rival = null
                    article.remark = words
                    article.marks = article.marks.mapValues { it.value + ("note" to JsonPrimitive(words)) }
                }
                if (number("baseVersion") != article.version || number("sourceRev") != article.rev) return conflict()
                val marks = article.marks.toMutableMap()
                val fields = article.fields.toMutableMap()
                for ((name, value) in input["set"]?.jsonObject.orEmpty()) {
                    // One bad tag refuses the whole patch.
                    if (name == "tags") value.jsonArray.map { it.jsonPrimitive.content }.let { tags ->
                        if (tags.isEmpty() || tags.size > 50 || tags.toSet().size < tags.size || tags.any { it.isBlank() || it.codePointCount(0, it.length) > 64 }) return refusal(400, "invalid_request")
                    }
                    if (name != "marksByID") { fields[name] = value; continue }
                    for ((mark, change) in value.jsonObject.mapValues { it.value.jsonObject }) {
                        if (change.size == 1) { marks[mark] = (marks[mark] ?: return conflict()) + change; continue }
                        fun place(key: String) = change.getValue(key).jsonPrimitive.int
                        val quote = change.getValue("quote").jsonPrimitive.content
                        val words = SparkText.paragraphs(article.body).getOrNull(place("paragraph"))?.points()?.takeIf { place("end") <= it.size }?.text(place("start"), place("end"))
                        if (words != quote || quote in refusedQuotes) return refusal(400, "invalid_request")
                        marks[mark] = change + mapOf("state" to JsonPrimitive("current"), "updatedAt" to JsonPrimitive(5))
                    }
                }
                for (path in input["remove"]?.jsonArray.orEmpty().map { it.jsonPrimitive.content }) if (path.startsWith("marksByID.")) marks -= path.removePrefix("marksByID.") else fields -= path
                if (isFull) return refusal(413, "storage_limit")
                if (marks.size > most) return refusal(413, "too_large")
                article.marks = marks
                article.fields.clear()
                article.fields += fields
                article.version += 1
                receipts[text("request")!!] = article.version
                val answer = reply(mapOf("version" to article.version, "confirmedAt" to 9))
                delay(slowSaves)
                answer
            }
            else -> base.send(message)
        }
    }

    companion object {
        fun file(name: String, data: ByteArray) = mapOf("name" to name, "data" to Base64.getEncoder().encodeToString(data), "sha256" to fingerprint(data))
    }
}
