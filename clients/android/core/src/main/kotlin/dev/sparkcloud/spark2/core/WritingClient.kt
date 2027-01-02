package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import java.util.UUID
import kotlin.coroutines.CoroutineContext
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement

/** What a phone may change on the service: what is synchronized while the person has that on, and what the person makes public there. */
internal class WritingClient(private val route: ServiceRoute, private val token: String, private val transport: Transport, private val background: CoroutineContext) {
    private enum class Operation(val key: String) {
        PREVIEW("preview"), SUBMIT("submit"), PAUSE("pause"), RESUME("resume"), CANCEL("cancel"), RETRY("retry"),
        PUT("put"), ARCHIVE("archive"), RESTORE("restore"), PERSONAL("personal_patch"), READING("reading_save"),
        FOLLOW("public_follow"), SUGGEST("public_suggest"), PUBLISH("publication_publish"), WITHDRAW("publication_withdraw"), COUNT("public_count"),
        BEGIN("research_start"), END("research_stop"),
        RESEARCH_NEW("investment_create"), RESEARCH("investment_write"), VISIT("visit")
    }

    @Serializable
    private class Written(val id: String, val rev: Int = 0)
    @Serializable
    private class Receipt(val version: Int)

    // Used from the main thread only, like the session that owns it.
    private var preferred = 0

    /** Moves on to the next address only when nothing was sent. After `LOST` nobody knows whether the service acted. */
    private suspend inline fun <reified T> call(operation: Operation, fields: Map<String, JsonElement>): T {
        var problem = ReadingProblem(Kind.UNREACHABLE)
        for (index in route.addresses.indices.map { (preferred + it) % route.addresses.size }) {
            try {
                val reply = transport.send(withContext(background) { ReadingClient.message(route, index, operation.key, token, fields, tried = false, once = true) })
                preferred = index
                return withContext(background) { ReadingClient.decode<T>(reply) }
            } catch (failure: ReadingProblem) {
                when (failure.kind) {
                    Kind.UNREACHABLE -> Unit
                    // Another computer has this address now. Nothing was sent to it.
                    Kind.CERTIFICATE -> problem = failure
                    else -> throw failure
                }
            }
        }
        throw problem
    }

    suspend fun startResearch(task: ResearchTask, model: CloudResearchCapability.Model?): ResearchProgress =
        call(Operation.BEGIN, buildMap {
            put("task", json.encodeToJsonElement(task))
            if (model != null) put("model", json.encodeToJsonElement(model))
        })

    suspend fun stopResearch(id: String): ResearchProgress = call(Operation.END, mapOf("id" to JsonPrimitive(id)))

    @Serializable
    private class Visit(val since: Long? = null)

    @Serializable private class JobReceipt(val id: String)
    suspend fun act(id: String, action: JobAction, model: String?) {
        val operation = when (action) {
            JobAction.PAUSE -> Operation.PAUSE
            JobAction.RESUME -> Operation.RESUME
            JobAction.CANCEL -> Operation.CANCEL
            JobAction.RETRY -> Operation.RETRY
        }
        val payload = mutableMapOf<String, JsonElement>("id" to JsonPrimitive(id))
        if (model != null && action == JobAction.RETRY) payload["model"] = JsonPrimitive(model)
        if (call<JobReceipt>(operation, payload).id != id) throw ReadingProblem(Kind.UNREADABLE)
    }

    suspend fun episodeOffer(video: String): Inbox.EpisodeOffer =
        call<Inbox.EpisodeOffer>(Operation.PREVIEW, mapOf("video" to JsonPrimitive(video), "allowAudio" to JsonPrimitive(false)))
            .also { if (it.video != video || it.allowAudio) throw ReadingProblem(Kind.UNREADABLE) }

    suspend fun submitEpisode(request: String, offer: Inbox.EpisodeOffer): String {
        val fields = mutableMapOf("request" to JsonPrimitive(request), "video" to JsonPrimitive(offer.video),
            "allowAudio" to JsonPrimitive(false))
        offer.ownModel?.let { fields["model"] = JsonPrimitive(it) }
        return call<JobReceipt>(Operation.SUBMIT, fields).id.takeIf(String::isNotBlank)
            ?: throw ReadingProblem(Kind.UNREADABLE)
    }

    /** Tells the service that the person looks now, and returns when this device came before. Null the first time. */
    suspend fun visit(): Long? = call<Visit>(Operation.VISIT, emptyMap()).since

    /** Stores a new private document. The same request with the same content is stored once, however often it is sent. */
    suspend fun create(id: String, title: String, body: String, category: String, source: String, files: List<NamedFile>, request: String = UUID.randomUUID().toString()) {
        val written = call<Written>(Operation.PUT, text(id, 0, title, body, request) + mapOf("category" to JsonPrimitive(category), "source" to JsonPrimitive(source)) +
            if (files.isEmpty()) emptyMap() else mapOf("attachments" to fields(files)))
        if (written.id != id || written.rev != 1) throw ReadingProblem(Kind.UNREADABLE)
    }

    /** Replaces the text of the person's own article and returns the new revision. The service stops sharing it. Attachments stay unless new ones are given. */
    suspend fun save(id: String, base: Int, title: String, body: String, files: List<NamedFile>?, request: String = UUID.randomUUID().toString()): Int {
        val written = call<Written>(Operation.PUT, text(id, base, title, body, request) + if (files == null) emptyMap() else mapOf("attachments" to fields(files)))
        if (written.id != id || written.rev <= base) throw ReadingProblem(Kind.UNREADABLE)
        return written.rev
    }

    private fun text(id: String, base: Int, title: String, body: String, request: String = UUID.randomUUID().toString()) = mapOf(
        "id" to JsonPrimitive(id), "base" to JsonPrimitive(base), "request" to JsonPrimitive(request), "title" to JsonPrimitive(title), "body" to JsonPrimitive(body))

    private suspend fun fields(files: List<NamedFile>) = withContext(background) {
        JsonArray(files.map { JsonObject(mapOf("name" to JsonPrimitive(it.name), "data" to JsonPrimitive(Base64.getEncoder().encodeToString(it.data)), "sha256" to JsonPrimitive(fingerprint(it.data)))) })
    }

    /** Starts a research project and returns its name on the service. The same request makes it once. */
    suspend fun createResearch(request: String, kind: String, name: String, zone: String): String =
        call<ResearchReceipt>(Operation.RESEARCH_NEW, mapOf("request" to JsonPrimitive(request), "kind" to JsonPrimitive(kind), "data" to JsonObject(mapOf("name" to JsonPrimitive(name), "timezone" to JsonPrimitive(zone))))).id

    /** Stores all of it or nothing, and each request once. */
    suspend fun writeResearch(project: String, request: String, changes: List<ResearchChange>, material: JsonObject?) {
        val written = call<ResearchReceipt>(Operation.RESEARCH, mapOf("id" to JsonPrimitive(project), "request" to JsonPrimitive(request), "changes" to JsonArray(changes.map { it.field })) + if (material == null) emptyMap() else mapOf("material" to material))
        if (written.id != project) throw ReadingProblem(Kind.UNREADABLE)
    }

    /** Moves the person's own article into the trash or back. Either one ends the sharing. */
    suspend fun setArchived(archived: Boolean, id: String, rev: Int) {
        val written = call<Written>(if (archived) Operation.ARCHIVE else Operation.RESTORE, mapOf("id" to JsonPrimitive(id), "rev" to JsonPrimitive(rev)))
        if (written.id != id) throw ReadingProblem(Kind.UNREADABLE)
    }

    /** One change of the personal state. It carries its own request, so the same patch can be sent again after a lost reply. */
    class Patch(
        val flags: Map<ReadingFlag, Boolean> = emptyMap(), /** Empty takes the remark away. */ val remark: String? = null, /** All tags of the article. */ val tags: List<String>? = null, val positions: Map<String, Position> = emptyMap(),
        val marks: Map<String, Mark> = emptyMap(), /** New words for marks whose place stays as it is. */ val notes: Map<String, String> = emptyMap(), val removed: List<String> = emptyList(),
    ) {
        class Mark(val section: ReadingSection, val source: MarkPlaces.Source, val note: String)

        private val request = UUID.randomUUID().toString()
        val isEmpty get() = flags.isEmpty() && remark == null && tags == null && positions.isEmpty() && marks.isEmpty() && notes.isEmpty() && removed.isEmpty()

        fun payload(item: ShelfItem.Key, rev: Int, version: Int): Map<String, JsonElement> {
            val set = mutableMapOf<String, JsonElement>()
            val remove = removed.sorted().map { "marksByID.$it" }.toMutableList()
            for ((flag, on) in flags) set[flag.key] = JsonPrimitive(on)
            if (remark != null) { if (remark.isEmpty()) remove += "remark" else set["remark"] = JsonPrimitive(remark) }
            if (tags != null) { if (tags.isEmpty()) remove += "tags" else set["tags"] = JsonArray(tags.map(::JsonPrimitive)) }
            if (positions.isNotEmpty()) set["positions"] = json.encodeToJsonElement(positions)
            val all = notes.mapValues { JsonObject(mapOf("note" to JsonPrimitive(it.value))) } + marks.mapValues { (_, mark) ->
                JsonObject(mapOf("section" to json.encodeToJsonElement(mark.section), "paragraph" to JsonPrimitive(mark.source.paragraph), "start" to JsonPrimitive(mark.source.start),
                                 "end" to JsonPrimitive(mark.source.end), "quote" to JsonPrimitive(mark.source.quote), "note" to JsonPrimitive(mark.note)))
            }
            if (all.isNotEmpty()) set["marksByID"] = JsonObject(all)
            return mapOf("target" to ReadingClient.target(item), "sourceRev" to JsonPrimitive(rev), "baseVersion" to JsonPrimitive(version), "request" to JsonPrimitive(request)) +
                (if (set.isEmpty()) emptyMap() else mapOf("set" to JsonObject(set))) + if (remove.isEmpty()) emptyMap() else mapOf("remove" to JsonArray(remove.map(::JsonPrimitive)))
        }
    }

    /** Returns the new version of the personal state. */
    suspend fun patch(patch: Patch, item: ShelfItem.Key, rev: Int, version: Int): Int {
        val payload = patch.payload(item, rev, version)
        return try { call<Receipt>(Operation.PERSONAL, payload) } catch (problem: ReadingProblem) {
            // The service answers the same request with the same receipt.
            if (problem.isLost) call(Operation.PERSONAL, payload) else throw problem
        }.version
    }

    // The public side of a Cloud

    @Serializable
    private class Followed(val id: String, val followed: Boolean)

    suspend fun follow(source: String, on: Boolean) {
        val done = call<Followed>(Operation.FOLLOW, mapOf("id" to JsonPrimitive(source), "follow" to JsonPrimitive(on)))
        if (done.id != source || done.followed != on) throw ReadingProblem(Kind.UNREADABLE)
    }

    @Serializable
    private class Suggested(val id: String? = null, val listed: String? = null)

    /** True when the directory has the address already. */
    suspend fun suggest(name: String, kind: String, address: String, note: String): Boolean {
        val done = call<Suggested>(Operation.SUGGEST, mapOf("name" to JsonPrimitive(name), "kind" to JsonPrimitive(kind), "url" to JsonPrimitive(address), "note" to JsonPrimitive(note), "confirm" to JsonPrimitive(true)))
        if (done.id == null && done.listed == null) throw ReadingProblem(Kind.UNREADABLE)
        return done.listed != null
    }

    @Serializable
    private class Published(val id: String, val withdrawn: Long)

    suspend fun publish(fields: Map<String, JsonElement>) {
        val done = call<Published>(Operation.PUBLISH, fields)
        if (done.id.isEmpty() || done.withdrawn != 0L) throw ReadingProblem(Kind.UNREADABLE)
    }

    suspend fun withdraw(id: String) {
        val done = call<Published>(Operation.WITHDRAW, mapOf("id" to JsonPrimitive(id), "confirm" to JsonPrimitive(true)))
        if (done.id != id || done.withdrawn <= 0) throw ReadingProblem(Kind.UNREADABLE)
    }

    /** Whether the highlights of this person in the article count for others. */
    suspend fun count(item: ShelfItem.Key, on: Boolean): PublicMarks =
        call<PublicMarks>(Operation.COUNT, mapOf("kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id), "count" to JsonPrimitive(on)))
            .also { if (it.counting != on) throw ReadingProblem(Kind.UNREADABLE) }

    /** Saves the place together with every paragraph note, because the service replaces the whole list. */
    suspend fun reading(document: ReaderDocument, section: ReadingSection, paragraph: Int, settled: List<String> = emptyList()): ReaderDocument {
        val receipt = call<Receipt>(Operation.READING, mapOf(
            "kind" to JsonPrimitive(document.kind.key), "id" to JsonPrimitive(document.id), "rev" to JsonPrimitive(document.rev), "version" to JsonPrimitive(document.version),
            "section" to json.encodeToJsonElement(section), "paragraph" to JsonPrimitive(paragraph), "marks" to json.encodeToJsonElement(document.marks)) +
            if (settled.isEmpty()) emptyMap() else mapOf("settled" to json.encodeToJsonElement(settled)))
        return document.copy(version = receipt.version, section = section, paragraph = paragraph)
    }
}
