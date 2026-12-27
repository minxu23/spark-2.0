package dev.sparkcloud.spark2.core

import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** Asks the person's own Mac for its library. Which operations there are is said by [MacShare]. */
internal class MacClient(val route: ServiceRoute, private val token: String, private val transport: Transport) {
    /** The address that answered last. Only [status] looks for another one, because it alone is quick to give up. */
    private var preferred = 0

    /** Whether this phone may read, and at which address the Mac is now. */
    suspend fun status(): PairingStatus {
        var problem = ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
        val count = route.addresses.size
        for (index in (0 until count).map { (preferred + it) % count }) {
            try {
                val status = ReadingClient.decode<PairingStatus>(ask("pair_status", JsonObject(emptyMap()), index, Transport.Limits(8, 20, 8)))
                if (status.service != ServiceMode.PERSONAL.key) throw ReadingProblem(ReadingProblem.Kind.WRONG_SERVICE)
                preferred = index
                return status
            } catch (failure: ReadingProblem) {
                when (failure.kind) {
                    ReadingProblem.Kind.UNREACHABLE -> Unit
                    // Another computer may have that address in this network.
                    ReadingProblem.Kind.LOST, ReadingProblem.Kind.CERTIFICATE -> problem = failure
                    else -> throw failure
                }
            }
        }
        throw problem
    }

    suspend fun leave() { ReadingClient(route, token, transport).leave() }

    // The Mac may load pictures from the web before it answers.
    private val long = Transport.Limits(connect = 30, total = 600, idle = 180)

    suspend inline fun <reified T> call(operation: String, fields: JsonObject = JsonObject(emptyMap())): T = ReadingClient.decode<T>(send(operation, fields))

    suspend fun send(operation: String, fields: JsonObject) = ask(operation, fields, preferred, long)

    /** The bytes of a part of a file. */
    suspend fun part(operation: String, fields: Map<String, JsonElement>): ByteArray {
        val reply = ask(operation, JsonObject(fields), preferred, Transport.Limits(30, 600, 60), raw = true)
        if (reply.status != 200) ReadingClient.decode<JsonObject>(reply)
        return reply.bytes ?: throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
    }

    private suspend fun ask(operation: String, fields: JsonObject, index: Int, limits: Transport.Limits, raw: Boolean = false) =
        transport.send(Transport.Message(route.addresses[index].trimEnd('/') + "/v1/" + operation, token, fields.toString(), route.certificate, limits, once = false, raw = raw))
}
