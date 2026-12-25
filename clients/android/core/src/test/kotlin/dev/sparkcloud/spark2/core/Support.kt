package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ReadingProblem.Kind
import java.util.Base64
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.fail

const val NOW = 1_800_000_000L

/** A service that answers from memory. */
class FakeService : Transport {
    class Call(val host: String, val operation: String, val bearer: String, val body: JsonObject)

    var state = "waiting"
    /** Seconds from now until a waiting request ends. */
    var wait = 300
    var down = false
    var loseRedeem = false
    var slowRedeem = false
    val revoked = mutableSetOf<String>()
    val known = mutableSetOf<String>()
    /** Documents that the service refuses without ending the device. */
    val refused = mutableSetOf<String>()
    /** This credential still waits, whatever the others may do. */
    var waitingOnly = ""
    var closed: String? = null
    var redeemError: String? = null
    val shelfPages = mutableMapOf<String, Any>()
    val documents = mutableMapOf<String, Any>()
    val contents = mutableMapOf<String, Any>()
    /** What this service can do besides reading. */
    var abilities = mapOf<String, Any>()
    val calls = mutableListOf<Call>()
    val operations get() = calls.map { it.operation }

    override suspend fun send(message: Transport.Message): Transport.Reply {
        if (down) throw ReadingProblem(Kind.UNREACHABLE)
        val input = json.parseToJsonElement(message.body).jsonObject
        val operation = message.url.substringAfterLast('/')
        val bearer = message.bearer
        calls += Call(message.url.substringAfter("https://").substringBefore(':'), operation, bearer, input)
        fun reply(value: Any?, status: Int = 200) = Transport.Reply(status, jsonOf(value).toString())
        fun refusal(reason: String, status: Int = 403) = reply(mapOf("error" to reason), status)
        fun text(name: String) = input.getValue(name).jsonPrimitive.content
        if (operation == "redeem") {
            redeemError?.let { return refusal(it) }
            val token = text("next")
            known += token
            // The request has arrived, but its reply takes until the phone gives up.
            if (slowRedeem) awaitCancellation()
            if (loseRedeem) { loseRedeem = false; down = true; throw ReadingProblem(Kind.LOST) }
            return reply(mapOf("id" to "phone", "token" to token, "expires" to NOW + wait, "state" to "waiting", "digits" to "4821", "service" to "team"))
        }
        if (bearer !in known || bearer in revoked) return refusal("access_denied")
        closed?.let { return refusal(if (operation == "pair_status") "access_denied" else it) }
        return when (operation) {
            "pair_status" -> {
                val state = if (bearer == waitingOnly) "waiting" else state
                val expires = if (state == "allowed") NOW + 30 * 86_400 else NOW + wait
                reply(mapOf("id" to "phone", "state" to state, "expires" to expires, "service" to "team") +
                    if (state == "waiting") mapOf("digits" to "4821") else emptyMap())
            }
            "pair_leave" -> { revoked += bearer; reply(mapOf("revoked" to true)) }
            "capabilities" -> reply(mapOf("version" to 1, "workspace" to "synthetic", "service" to "team", "member" to "owner",
                                          "role" to "owner", "paired" to true, "reading" to true) + abilities)
            "shelf" -> shelfPages[text("query") + "|" + text("after")]?.let { reply(it) } ?: refusal("internal", 500)
            "reader" -> if (text("id") in refused) refusal("read_only") else documents[text("id")]?.let { reply(it) } ?: refusal("not_found", 404)
            "read" -> if (text("id") in refused) refusal("read_only") else contents[text("id")]?.let { reply(it) } ?: refusal("not_found", 404)
            else -> refusal("unexpected", 500)
        }
    }

    companion object {
        val CODE = "c".repeat(43)

        fun link(host: String = "synthetic.local", certificate: String = "0f".repeat(32)): String {
            val content = jsonOf(mapOf("spark" to 1, "service" to "team", "at" to listOf("https://$host:18763"), "cert" to certificate, "code" to CODE))
            return "spark2://pair?d=" + Base64.getUrlEncoder().withoutPadding().encodeToString(content.toString().toByteArray())
        }
    }
}

class MemoryStore(var device: SavedDevice? = null, private val works: Boolean = true) : DeviceStore {
    // Through the real format, so that every test also covers it.
    override fun load() = device?.let { SavedDevice.decoded(it.encoded()) }
    override fun save(device: SavedDevice): Boolean { if (works) this.device = device; return works }
    override fun clear(): Boolean { device = null; return true }
}

@OptIn(ExperimentalCoroutinesApi::class)
fun TestScope.until(what: String = "", condition: () -> Boolean) {
    repeat(20) {
        runCurrent()
        if (condition()) return
        advanceTimeBy(1000)
    }
    fail("never happened: $what")
}

fun TestScope.makeSession(service: Transport, store: DeviceStore = MemoryStore()) =
    MobileSession(store, service, backgroundScope, StandardTestDispatcher(testScheduler)) { NOW }

fun TestScope.connect(service: FakeService, store: DeviceStore = MemoryStore(), remember: Boolean = false): MobileSession {
    val session = makeSession(service, store)
    service.state = "allowed"
    session.pair(remember)
    until("connected") { session.connection.value != null }
    return session
}

fun MobileSession.pair(remember: Boolean = false, label: String = "合成手机") {
    open(FakeService.link())
    confirmPairing(label, remember)
}

val MobileSession.failure get() = (pairing.value as? MobileSession.Pairing.Failed)?.message
val MobileSession.isWaiting get() = pairing.value is MobileSession.Pairing.Waiting

fun row(id: String, kind: String = "doc") = mapOf("kind" to kind, "id" to id, "title" to id, "rev" to 1, "updated" to 9)
fun page(vararg rows: Any, next: String? = null) = mapOf("items" to rows.toList(), "next" to next)
fun item(id: String, kind: ResourceKind = ResourceKind.DOC) = ShelfItem(kind, id, id, 1, 9)
fun document(id: String, body: String, kind: String = "doc", rev: Int = 1, summary: String = "", section: String = "body", paragraph: Int = 0) =
    row(id, kind) + mapOf("rev" to rev, "body" to body, "summary" to summary, "section" to section, "paragraph" to paragraph,
                          "marks" to emptyList<Any>(), "version" to 0)
