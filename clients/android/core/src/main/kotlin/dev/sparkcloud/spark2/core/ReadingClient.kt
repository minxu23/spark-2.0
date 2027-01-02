package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.EmptyCoroutineContext
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Everything a phone may ask. No operation here writes documents, reading state or tasks, and there is no way to name
 * another one. [WritingClient] holds those that do.
 */
class ReadingClient(val route: ServiceRoute, private val token: String, internal val transport: Transport, private val background: CoroutineContext = EmptyCoroutineContext) {
    internal enum class Operation(val key: String) {
        CAPABILITIES("capabilities"), SHELF("shelf"), FACETS("shelf_facets"), BRIEF("brief"), READER("reader"), READ("read"), STATUS("pair_status"), LEAVE("pair_leave"),
        EARLIER("reading_earlier"), PERSONAL("personal_get"), RECENT("continuity_list"), REVIEW("review_get"), JOBS("jobs"), REPORT("report_get"), VERSIONS("versions"), PULL("pull"), RELATED("related"),
        PUBLIC_SOURCES("public_sources"), PUBLIC_LATEST("public_latest"), PUBLICATIONS("publication_list"), PUBLISHED("publication_history"),
        PUBLIC_COPY("publication_prepare"), PUBLIC_PICTURE("publication_picture"), PUBLIC_MARKS("public_marks"),
        PREPARE("research_prepare"), TASKS("research_list"), FINDINGS("research_findings"),
        RESEARCH_LIST("investment_list"), RESEARCH("investment_get"), RESEARCH_TODAY("investment_today"), RESEARCH_TEXT("investment_material_read")
    }

    // Used from the main thread only, like the session that owns it.
    private var preferred = 0
    private var answered: Int? = null

    private suspend inline fun <reified T> call(operation: Operation, vararg fields: Pair<String, JsonElement>): T {
        // Start with the address that answered last. All of these only read, so asking again is safe.
        var problem = ReadingProblem(Kind.UNREACHABLE)
        val first = preferred
        for (index in route.addresses.indices.map { (first + it) % route.addresses.size }) {
            try {
                val tried = route.addresses.size == 1 || index == answered
                val reply = transport.send(withContext(background) { message(route, index, operation.key, token, fields.toMap(), tried, once = false) })
                preferred = index
                answered = index
                // Pictures make it long.
                return withContext(background) { decode<T>(reply) }
            } catch (failure: ReadingProblem) {
                when (failure.kind) {
                    Kind.UNREACHABLE -> if (index == answered) answered = null
                    Kind.LOST, Kind.CERTIFICATE -> problem = failure
                    else -> throw failure
                }
            }
        }
        throw problem
    }

    class Paired(val client: ReadingClient, val token: String, val status: PairingStatus)

    private suspend fun confirmed(service: ServiceMode): Paired {
        val status = status()
        if (status.service != service.key) {
            try { leave() } catch (_: ReadingProblem) {}
            throw ReadingProblem(Kind.WRONG_SERVICE)
        }
        return Paired(this, token, status)
    }

    suspend fun status(): PairingStatus = call(Operation.STATUS)

    @Serializable
    private class Left(val revoked: Boolean)

    /** Gives up this device's own credential, before or after it was allowed. */
    suspend fun leave() { call<Left>(Operation.LEAVE) }

    suspend fun capabilities(): Capabilities {
        val info = call<Capabilities>(Operation.CAPABILITIES)
        if (info.version != 1) throw ReadingProblem(Kind.UNREADABLE)
        return info
    }

    suspend fun shelf(query: String = "", today: Long = 0, after: String = "", filter: ShelfFilter = ShelfFilter(), order: ShelfOrder = ShelfOrder.NEWEST,
                      /** What the service found for the same words. Only the library of this phone is told. */ also: Set<String> = emptySet(),
                      hideMediaSummaries: Boolean = false): ShelfPage =
        call(Operation.SHELF, "query" to JsonPrimitive(query), "today" to JsonPrimitive(today), "after" to JsonPrimitive(after),
             *filter.payload.map { it.key to JsonPrimitive(it.value) }.toTypedArray(),
             *(if (hideMediaSummaries) arrayOf("hideMediaSummaries" to JsonPrimitive(true)) else emptyArray()),
             // Only the library of this phone knows another order.
             *(if (order == ShelfOrder.NEWEST) emptyArray() else arrayOf("order" to JsonPrimitive(order.key))),
             *(if (also.isEmpty()) emptyArray() else arrayOf("also" to JsonArray(also.map(::JsonPrimitive)))))

    internal suspend fun researchState(): CloudResearchState = call(Operation.CAPABILITIES)

    @Serializable private class Tasks(val items: List<CloudResearchTask>)
    internal suspend fun researchTasks() = call<Tasks>(Operation.TASKS).items

    internal suspend fun prepareResearch(materials: List<String>, question: String): CloudResearchOffer =
        call(Operation.PREPARE, "materials" to JsonArray(materials.map(::JsonPrimitive)), "question" to JsonPrimitive(question))

    internal suspend fun researchFindings(id: String, after: Int): CloudResearchFindings =
        call(Operation.FINDINGS, "id" to JsonPrimitive(id), "after" to JsonPrimitive(after))

    internal suspend fun researchShelf(query: String, after: String) =
        shelf(query = query, after = after, filter = ShelfFilter(isMine = true))

    @Serializable
    private class Projects(val items: List<ResearchProject>, val next: String? = null)
    @Serializable
    private class Agenda(val items: List<ResearchAgenda>, val next: String? = null)

    /** Follows a list to its end. */
    private suspend fun <T> all(page: suspend (after: String) -> Pair<List<T>, String?>): List<T> {
        val found = mutableListOf<T>()
        var after = ""
        while (true) {
            val (items, next) = page(after)
            found += items
            if (next == null) return found
            if (next <= after) throw ReadingProblem(Kind.UNREADABLE)
            after = next
        }
    }

    internal suspend fun researchProjects(): List<ResearchProject> = all { after -> call<Projects>(Operation.RESEARCH_LIST, "after" to JsonPrimitive(after)).let { it.items to it.next } }
    internal suspend fun researchToday(): List<ResearchAgenda> = all { after -> call<Agenda>(Operation.RESEARCH_TODAY, "after" to JsonPrimitive(after)).let { it.items to it.next } }

    internal suspend fun research(id: String, since: Int, after: Int?, view: String?): ResearchPage =
        call(Operation.RESEARCH, *listOfNotNull("id" to JsonPrimitive(id), "since" to JsonPrimitive(since), after?.let { "after" to JsonPrimitive(it) }, view?.let { "view" to JsonPrimitive(it) }).toTypedArray())

    internal suspend fun researchText(project: String, material: String): ResearchText = call(Operation.RESEARCH_TEXT, "id" to JsonPrimitive(project), "material" to JsonPrimitive(material))

    @Serializable private class Jobs(val items: List<ServiceJob>)
    internal suspend fun jobs(): List<ServiceJob> = call<Jobs>(Operation.JOBS).items.also { jobs ->
        if (jobs.any { it.id.isBlank() } || jobs.distinctBy { it.id }.size != jobs.size) throw ReadingProblem(Kind.UNREADABLE)
    }

    suspend fun facets(): ShelfFacets = call(Operation.FACETS)

    suspend fun brief(today: Long): DailyBrief = call(Operation.BRIEF, "today" to JsonPrimitive(today))

    /** Pairs of an article about the same thing and the words that say so. */
    internal suspend fun related(item: ShelfItem.Key): List<Kin> =
        call<Related.Answer>(Operation.RELATED, "kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id)).items.asSequence().map { it.kin }.filter { it.words.isNotEmpty() }.take(Related.MOST).toList()

    internal suspend fun earlier(id: String): EarlierNotes =
        call(Operation.EARLIER, "kind" to JsonPrimitive("doc"), "id" to JsonPrimitive(id))

    suspend fun reader(item: ShelfItem.Key): ReaderDocument {
        val document = call<ReaderDocument>(Operation.READER, "kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id))
        if (document.kind != item.kind || document.id != item.id) throw ReadingProblem(Kind.UNREADABLE)
        return document
    }

    /** Attachments whose content matches the digest the service names. The others are left out. */
    suspend fun attachments(id: String, revision: Int): Map<String, ByteArray> {
        val document = call<DocumentContent>(Operation.READ, "id" to JsonPrimitive(id))
        if (document.id != id || document.rev != revision || document.archived) {
            throw ReadingProblem(Kind.REFUSED, 409, "revision_conflict")
        }
        return document.attachments.orEmpty().mapNotNull { item ->
            val data = try { Base64.getDecoder().decode(item.data) } catch (_: IllegalArgumentException) { null }
            data?.takeIf { fingerprint(it) == item.sha256 }?.let { item.name to it }
        }.toMap()
    }

    /** What this person keeps about one item. */
    internal suspend fun personal(item: ShelfItem.Key): PersonalState = call(Operation.PERSONAL, "target" to target(item))

    @Serializable
    private class Recent(val items: List<Activity>)

    @Serializable private class Discussions(val items: List<ReviewEntry>, val next: String? = null)
    internal suspend fun discussions(): List<ReviewEntry> {
        val found = linkedMapOf<String, ReviewEntry>()
        val seen = mutableSetOf<String>()
        var after = ""
        repeat(10) {
            if (!seen.add(after)) throw ReadingProblem(Kind.UNREADABLE)
            val page = call<Discussions>(Operation.RECENT, "type" to JsonPrimitive("review"), "limit" to JsonPrimitive(50), "after" to JsonPrimitive(after))
            for (entry in page.items) if (entry.target.kind == "session" && entry.target.id.isNotBlank()) found.putIfAbsent(entry.target.id, entry)
            if (found.size >= 200) return found.values.take(200)
            after = page.next ?: return found.values.toList()
        }
        return found.values.toList()
    }

    internal suspend fun discussion(id: String): ServiceReview {
        val review = call<ServiceReview>(Operation.REVIEW, "target" to JsonObject(mapOf("kind" to JsonPrimitive("session"), "id" to JsonPrimitive(id))))
        if (review.version < 1 || review.content.messages.any { it.role !in setOf("user","assistant") || it.sourceIndices.any { index -> index !in review.sources.indices } })
            throw ReadingProblem(Kind.UNREADABLE)
        return review
    }

    internal suspend fun history(id: String): ReportHistory {
        val first = call<ReportHistory>(Operation.REPORT, "id" to JsonPrimitive(id))
        if (first.id != id) throw ReadingProblem(Kind.UNREADABLE)
        val all = first.sources.toMutableList()
        var next = first.next
        val seen = mutableSetOf<Int>()
        while (next != null) {
            if (seen.size >= 499 || !seen.add(next)) throw ReadingProblem(Kind.UNREADABLE)
            val more = call<ReportHistory>(Operation.REPORT, "id" to JsonPrimitive(id), "after" to JsonPrimitive(next))
            if (more.id != id || more.rev != first.rev) throw ReadingProblem(Kind.REFUSED, 409, "revision_conflict")
            all.addAll(more.sources)
            next = more.next
        }
        return first.copy(sources = all, next = null)
    }

    /** What this person opened last, on any device. */
    internal suspend fun recent(): List<Activity> =
        call<Recent>(Operation.RECENT, "type" to JsonPrimitive("reading"), "limit" to JsonPrimitive(20), "after" to JsonPrimitive("")).items

    @Serializable
    private class Named(val id: String)

    /** Reports may quote what others shared. */
    internal suspend fun isReport(id: String): Boolean =
        try { call<Named>(Operation.REPORT, "id" to JsonPrimitive(id)); true } catch (problem: ReadingProblem) { if (problem.status == 404) false else throw problem }

    /** The article as it is stored. [reader] may write some characters in another way. */
    internal suspend fun content(id: String): DocumentContent =
        call<DocumentContent>(Operation.READ, "id" to JsonPrimitive(id)).also { if (it.id != id || it.body == null) throw ReadingProblem(Kind.UNREADABLE) }

    /** The revisions of those articles that this person may still read. Archived ones are missing too. */
    internal suspend fun versions(ids: List<String>): Map<String, Int> =
        ids.chunked(500).fold(emptyMap()) { all, some -> all + call<Map<String, Int>>(Operation.VERSIONS, "ids" to JsonArray(some.map(::JsonPrimitive))) }

    @Serializable
    private class Pulled(val items: List<DocumentContent>, val next: String? = null)

    /** Everything of this person that lies in the trash, with its revision. The service lists it only together with the rest. */
    internal suspend fun archived(member: String): Map<String, Int> {
        val found = mutableMapOf<String, Int>()
        var after = ""
        repeat(10_000) {
            val page = call<Pulled>(Operation.PULL, "after" to JsonPrimitive(after))
            page.items.filter { it.archived && it.owner == member }.forEach { found[it.id] = it.rev }
            after = page.next?.takeIf { it > after } ?: return found
        }
        throw ReadingProblem(Kind.UNREADABLE)
    }

    // The public side of a Cloud

    internal suspend fun publicSources(): PublicDirectory = call(Operation.PUBLIC_SOURCES)

    internal suspend fun publicLatest(source: String, after: String?): PublicDirectory.Page {
        val page = call<PublicDirectory.Page>(Operation.PUBLIC_LATEST, *listOfNotNull(("source" to JsonPrimitive(source)).takeIf { source.isNotEmpty() }, after?.let { "after" to JsonPrimitive(it) }).toTypedArray())
        // A repeated cursor would load the same page for ever.
        if (page.next != null && (page.next == after || page.items.isEmpty())) throw ReadingProblem(Kind.UNREADABLE)
        return page
    }

    /** The square, or what this person published. */
    internal suspend fun publications(own: Boolean, before: Long?): Publication.Page {
        val page = call<Publication.Page>(if (own) Operation.PUBLISHED else Operation.PUBLICATIONS, *listOfNotNull(before?.let { "before" to JsonPrimitive(it) }).toTypedArray())
        if (!page.isValid(before, own)) throw ReadingProblem(Kind.UNREADABLE)
        return page
    }

    /** The public copy of an own article. Nothing is published by asking for it. */
    internal suspend fun publicCopy(id: String, placed: Boolean): PublicCopy =
        call<PublicCopy>(Operation.PUBLIC_COPY, *listOfNotNull("id" to JsonPrimitive(id), ("placed" to JsonPrimitive(true)).takeIf { placed }).toTypedArray())
            .also { if (it.rev <= 0 || it.notes < 0 || it.images < 0) throw ReadingProblem(Kind.UNREADABLE) }

    internal suspend fun publicQuote(place: PublicPlace): PublicQuote =
        call<PublicQuote>(Operation.PUBLIC_COPY, "anchor" to place.field).also { if (!SparkText.hasVisibleText(it.quote)) throw ReadingProblem(Kind.UNREADABLE) }

    @Serializable
    private class Picture(val data: String)

    private suspend fun picture(vararg fields: Pair<String, JsonElement>): ByteArray =
        call<Picture>(Operation.PUBLIC_PICTURE, *fields).let { try { Base64.getDecoder().decode(it.data) } catch (_: IllegalArgumentException) { throw ReadingProblem(Kind.UNREADABLE) } }

    /** A picture as others would receive it. */
    internal suspend fun draftPicture(document: String, rev: Int, name: String): ByteArray =
        picture("document" to JsonPrimitive(document), "rev" to JsonPrimitive(rev), "name" to JsonPrimitive(name))
    internal suspend fun publicPicture(id: String, position: Int): ByteArray = picture("id" to JsonPrimitive(id), "position" to JsonPrimitive(position))

    internal suspend fun publicMarks(item: ShelfItem.Key): PublicMarks = call(Operation.PUBLIC_MARKS, "kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id))

    companion object {
        internal fun target(item: ShelfItem.Key) = JsonObject(mapOf("kind" to JsonPrimitive(item.kind.key), "id" to JsonPrimitive(item.id)))

        internal fun limits(operation: String, tried: Boolean): Transport.Limits {
            // `read` carries every attachment as base64, about 14 MB. The other clients wait as long.
            val total = when (operation) { "read", "put" -> 180L; "reader", "publication_prepare", "publication_picture", "publication_publish", "publication_list", "publication_history" -> 90L; else -> 30L }
            return Transport.Limits(connect = if (tried) 30 else 8, total = total)
        }

        internal fun message(route: ServiceRoute, index: Int, operation: String, bearer: String, fields: Map<String, JsonElement>,
                            tried: Boolean, once: Boolean) =
            Transport.Message(route.addresses[index].trimEnd('/') + "/v1/" + operation, bearer, JsonObject(fields).toString(),
                              route.certificate, limits(operation, tried), once)

        @Serializable
        internal class Refusal(val error: String? = null, val expired: Boolean = false)

        internal inline fun <reified T> decode(reply: Transport.Reply): T {
            if (reply.status != 200) {
                val refusal = reply.body.takeIf { it.length <= 4096 }?.let { decodeOrNull<Refusal>(it) }
                throw ReadingProblem(Kind.REFUSED, reply.status, if (refusal?.expired == true) ReadingProblem.EXPIRED else refusal?.error)
            }
            return decodeOrNull<T>(reply.body) ?: throw ReadingProblem(Kind.UNREADABLE)
        }

        @Serializable
        private class Receipt(val token: String)

        /** Exchanges the one-time code. Pass the same [credential] when the person tries again after `LOST`. */
        suspend fun pair(link: PairingLink, label: String, credential: String, transport: Transport, background: CoroutineContext = EmptyCoroutineContext): Paired {
            fun client(token: String, index: Int) = ReadingClient(link.route, token, transport, background).also { it.preferred = index }
            var problem = ReadingProblem(Kind.UNREACHABLE)
            for (index in link.route.addresses.indices) {
                try {
                    val fields = mapOf("label" to JsonPrimitive(label), "next" to JsonPrimitive(credential))
                    val receipt = decode<Receipt>(transport.send(
                        message(link.route, index, "redeem", link.code, fields, tried = false, once = true)))
                    // A service that ignores the chosen credential names its own. Follow the service.
                    return try { client(receipt.token, index).confirmed(link.service) } catch (failure: ReadingProblem) {
                        // The code is used up. Only asking again with the same credential helps now.
                        throw if (failure.kind == Kind.UNREACHABLE) ReadingProblem(Kind.LOST) else failure
                    }
                } catch (failure: ReadingProblem) {
                    when {
                        failure.kind == Kind.UNREACHABLE -> continue
                        failure.kind == Kind.CERTIFICATE -> problem = failure
                        failure.kind == Kind.LOST || failure.reason == "pairing_used" || failure.reason == "invalid_credential" ->
                            // This phone may already hold the code: ask with the credential it chose.
                            return try {
                                client(credential, index).confirmed(link.service)
                            } catch (again: ReadingProblem) {
                                throw if (again.reason == "access_denied" || again.kind == Kind.UNREACHABLE) failure else again
                            }
                        else -> throw failure
                    }
                }
            }
            throw problem
        }
    }
}
