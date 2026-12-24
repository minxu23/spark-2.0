package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Everything a phone may ask in the read-only release. No operation here writes documents, reading state or tasks,
 * and there is no way to name another one.
 */
class ReadingClient(val route: ServiceRoute, private val token: String, private val transport: Transport) {
    internal enum class Operation(val key: String) {
        CAPABILITIES("capabilities"), SHELF("shelf"), FACETS("shelf_facets"), BRIEF("brief"), READER("reader"), READ("read"), STATUS("pair_status"), LEAVE("pair_leave")
    }

    // Used from the main thread only, like the session that owns it.
    private var preferred = 0
    private var answered: Int? = null

    private suspend inline fun <reified T> call(operation: Operation, vararg fields: Pair<String, JsonPrimitive>): T {
        // Start with the address that answered last. All of these only read, so asking again is safe.
        var problem = ReadingProblem(Kind.UNREACHABLE)
        val first = preferred
        for (index in route.addresses.indices.map { (first + it) % route.addresses.size }) {
            try {
                val tried = route.addresses.size == 1 || index == answered
                val reply = transport.send(message(route, index, operation.key, token, fields.toMap(), tried, once = false))
                preferred = index
                answered = index
                return decode(reply)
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

    suspend fun shelf(query: String = "", today: Long = 0, after: String = "", filter: ShelfFilter = ShelfFilter(), order: ShelfOrder = ShelfOrder.NEWEST): ShelfPage =
        call(Operation.SHELF, "query" to JsonPrimitive(query), "today" to JsonPrimitive(today), "after" to JsonPrimitive(after),
             *filter.payload.map { it.key to JsonPrimitive(it.value) }.toTypedArray(),
             // Only the library of this phone knows another order.
             *(if (order == ShelfOrder.NEWEST) emptyArray() else arrayOf("order" to JsonPrimitive(order.key))))

    suspend fun facets(): ShelfFacets = call(Operation.FACETS)

    suspend fun brief(today: Long): DailyBrief = call(Operation.BRIEF, "today" to JsonPrimitive(today))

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

    companion object {
        internal fun limits(operation: String, tried: Boolean): Transport.Limits {
            // `read` carries every attachment as base64, about 14 MB. The other clients wait as long.
            val total = when (operation) { "read" -> 180L; "reader" -> 90L; else -> 30L }
            return Transport.Limits(connect = if (tried) 30 else 8, total = total)
        }

        private fun message(route: ServiceRoute, index: Int, operation: String, bearer: String, fields: Map<String, JsonPrimitive>,
                            tried: Boolean, once: Boolean) =
            Transport.Message(route.addresses[index].trimEnd('/') + "/v1/" + operation, bearer, JsonObject(fields).toString(),
                              route.certificate, limits(operation, tried), once)

        @Serializable
        private class Refusal(val error: String? = null)

        private inline fun <reified T> decode(reply: Transport.Reply): T {
            if (reply.status != 200) {
                val reason = reply.body.takeIf { it.length <= 4096 }?.let { decodeOrNull<Refusal>(it) }?.error
                throw ReadingProblem(Kind.REFUSED, reply.status, reason)
            }
            return decodeOrNull<T>(reply.body) ?: throw ReadingProblem(Kind.UNREADABLE)
        }

        @Serializable
        private class Receipt(val token: String)

        /** Exchanges the one-time code. Pass the same [credential] when the person tries again after `LOST`. */
        suspend fun pair(link: PairingLink, label: String, credential: String, transport: Transport): Paired {
            fun client(token: String, index: Int) = ReadingClient(link.route, token, transport).also { it.preferred = index }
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
