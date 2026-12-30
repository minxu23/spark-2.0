package dev.sparkcloud.spark2.core

import java.net.URI
import kotlin.coroutines.AbstractCoroutineContextElement
import kotlin.coroutines.CoroutineContext
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** Installed on Mac requests only. Never persist the transient loopback address in a pairing. */
class PersonalTransport(private val https: Transport, private val port: () -> Int?) : Transport {
    private val gate = Mutex()
    private class Route(val local: Int?) : AbstractCoroutineContextElement(Key) {
        companion object Key : CoroutineContext.Key<Route>
    }

    // Pick one route for the entire round, including the status check and the upload confirmation.
    internal suspend fun round(block: suspend () -> Unit) = withContext(Route(port())) { block() }

    override suspend fun send(message: Transport.Message): Transport.Reply = gate.withLock {
        val selected = coroutineContext[Route] ?: Route(port())
        val local = selected.local ?: return@withLock https.send(message)
        if (port() != local) throw ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
        val pin = message.certificate ?: throw ReadingProblem(ReadingProblem.Kind.CERTIFICATE)
        val path = try {
            URI(message.url).rawPath.orEmpty()
        } catch (_: java.net.URISyntaxException) {
            throw ReadingProblem(ReadingProblem.Kind.WRONG_SERVICE)
        }
        if (!path.matches(Regex("/v1/[a-z_]{1,40}")) || !pin.matches(Regex("[0-9a-f]{64}")))
            throw ReadingProblem(ReadingProblem.Kind.WRONG_SERVICE)
        // The original certificate pin still decides which Mac may see the bearer.
        // No replay on the network after a lost response. MacSync reconciles the next round.
        https.send(Transport.Message("https://127.0.0.1:$local$path", message.bearer, message.body,
            pin, message.limits, once = true, raw = message.raw))
    }
}
