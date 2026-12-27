package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.time.Instant
import java.time.ZoneId
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.intOrNull

/** A small file of settings and results. One that cannot be read, or that a newer build wrote, is not written over. */
internal class Kept<T>(private val name: String, private val serializer: KSerializer<T>, private val empty: T, private val version: (T) -> Int) {
    private var file: File? = null
    private val _state = MutableStateFlow(empty)
    val state: StateFlow<T> = _state.asStateFlow()
    val value get() = _state.value

    @Synchronized
    fun open(folder: File) {
        val new = File(folder, name)
        if (file == new) return
        file = null
        _state.value = empty
        // One that cannot be read now is read again the next time.
        if (new.exists()) _state.value = read(new) ?: return
        file = new
    }

    private fun read(file: File): T? = try {
        file.contents()?.let { json.decodeFromString(serializer, String(it)) }?.takeIf { version(it) == 1 }
    } catch (_: IOException) { null } catch (_: IllegalArgumentException) { null }

    /** Whether what was changed is on the disk now. */
    @Synchronized
    fun change(change: (T) -> T): Boolean {
        val file = file ?: return false
        if (file.exists() && read(file) == null) return false
        val new = change(value)
        try {
            file.parentFile.makeFolder()
            file.replace(json.encodeToString(serializer, new).toByteArray())
        } catch (_: IOException) { return false }
        _state.value = new
        return true
    }
}

/**
 * 「联网与花费」: the one switch and the daily limit of everything that Spark asks a model or the web for on its own, which is
 * 「最近关注」 and 「机构观点」. What the person taps to have done is not counted here. The rules are those of `Spending.swift`.
 *
 * Every paid request goes through [metered], so that nothing has to add up its own.
 */
class Spending internal constructor(private val now: () -> Long) {
    @Serializable
    data class Saved(
        val version: Int = 1,
        val isOn: Boolean = false,
        /** In US dollars. */
        val limit: Double = SUGGESTED,
        val day: Long? = null,
        val spent: Double = 0.0,
        /** Some of today's sum was worked out from list prices. */
        val isEstimate: Boolean = false,
        /** A model without a known price took part. */
        val isAssumed: Boolean = false,
        val isStopped: Boolean = false,
    ) {
        fun isToday(now: Long) = day == today(now)
        fun spentOn(now: Long) = if (isToday(now)) spent else 0.0
        fun isStoppedOn(now: Long) = isToday(now) && (isStopped || spent >= limit)

        /** 「今天已花$0.42（估算），上限$1。」 */
        fun words(now: Long) = "今天已花${dollars(spentOn(now))}${if (isToday(now) && isEstimate) "（估算）" else ""}，上限${dollars(limit)}。" + if (isStoppedOn(now)) "今天已停，明天恢复。" else ""
    }

    class Stopped(message: String) : Exception(message)

    private val kept = Kept("spending.json", Saved.serializer(), Saved()) { it.version }
    val state: StateFlow<Saved> get() = kept.state
    /** Held for requests that are on their way. Most of it comes back. */
    private var holding = 0.0

    internal fun open(folder: File) = kept.open(folder)
    internal fun turn(on: Boolean) { kept.change { it.copy(isOn = on) } }

    /** False when it is no amount that can be a limit. */
    fun set(limit: Double): Boolean {
        if (!limit.isFinite() || limit < 0.1 || limit > 100) return false
        // The page keeps what stands in the field whenever it is left.
        return limit == state.value.limit || kept.change { it.copy(limit = limit, isStopped = false) }
    }

    /** Holds back what a request may cost before it is sent, so that nothing is lost when Spark ends meanwhile. */
    @Synchronized
    private fun reserve(amount: Double, now: Long) {
        val saved = state.value
        val spent = saved.spentOn(now)
        val limit = saved.limit
        if (!saved.isOn) throw Stopped("「联网与花费」已关闭。")
        if (spent + amount > limit) {
            // The day is over only when it would not fit even after what is on its way has come back.
            if (spent - holding + amount > limit) kept.change { if (it.isToday(now)) it.copy(isStopped = true) else it.copy(day = today(now), spent = 0.0, isStopped = true, isEstimate = false, isAssumed = false) }
            throw Stopped("今天的花费上限是${dollars(limit)}，已花${dollars(spent)}，这一次可能超过上限，先停下，明天恢复。")
        }
        if (!add(amount, isEstimate = false, isAssumed = false, now = now)) throw Stopped("花费记不下来，先不发请求。请检查剩余空间。")
        holding += amount
    }

    private fun add(amount: Double, isEstimate: Boolean, isAssumed: Boolean, now: Long) = kept.change { old ->
        val day = if (old.isToday(now)) old else old.copy(day = today(now), spent = 0.0, isStopped = false, isEstimate = false, isAssumed = false)
        day.copy(spent = maxOf(0.0, day.spent + amount), isEstimate = day.isEstimate || isEstimate, isAssumed = day.isAssumed || isAssumed)
    }

    /** Puts what a request did cost in the place of what was held for it on [day]. */
    @Synchronized
    private fun settle(cost: Double, held: Double, day: Long, isEstimate: Boolean, isAssumed: Boolean) {
        val now = now()
        holding = maxOf(0.0, holding - held)
        // What was held on another day is not taken from this one.
        add(if (day == today(now)) cost - held else cost, isEstimate, isAssumed, now)
    }

    /** Wraps the way out to a model: asks before each request and writes down after it. */
    internal fun metered(load: ModelClient.Load) = ModelClient.Load { question ->
        val asked = asked(question.body)
        val sent = now()
        val day = today(sent)
        reserve(asked.held, sent)
        var reply: ModelClient.Reply? = null
        var isUnsent = false
        try {
            load.load(question).also { reply = it }
        } catch (problem: IOException) {
            // What may have left the phone may be paid for in full. The network gives these two only when nothing did.
            isUnsent = problem !is ModelClient.Broken && problem !is java.io.InterruptedIOException
            throw problem
        } finally {
            val answer = reply
            if (answer == null) settle(if (isUnsent) 0.0 else asked.held, asked.held, day, !isUnsent, !isUnsent && !asked.price.isKnown)
            else {
                val (cost, isEstimate) = if (answer.status == 200) paid(answer.text, asked) else 0.0 to false
                settle(cost, asked.held, day, isEstimate, isEstimate && !asked.price.isKnown)
            }
        }
    }

    /** US dollars for a million tokens. */
    internal data class Price(val input: Double, val output: Double, val isKnown: Boolean = true) {
        fun cost(read: Double, written: Double) = (read * input + written * output) / 1_000_000
    }

    internal data class Asked(val held: Double, val price: Price, /** What the searches of this request may cost on their own. */ val searches: Double = 0.0)

    companion object {
        /** What stands in the field until the person enters something else. */
        const val SUGGESTED = 1.0
        internal const val SEARCH = 0.01
        /** Searches that one request may make at most. */
        internal const val USES = 2

        /** Anthropic's list prices of December 2026. Haiku stands with its higher step. */
        private val LIST = mapOf(
            "claude-fable-5-2" to (8.0 to 40.0), "claude-fable-5-1" to (10.0 to 50.0), "claude-fable-5" to (10.0 to 50.0),
            "claude-opus-5-6" to (4.0 to 20.0), "claude-opus-5-5" to (4.0 to 20.0), "claude-opus-5" to (5.0 to 25.0),
            "claude-sonnet-5-6" to (2.0 to 10.0), "claude-sonnet-5-5" to (2.0 to 10.0), "claude-sonnet-5" to (2.0 to 10.0), "claude-sonnet-4-6" to (3.0 to 15.0),
            "claude-haiku-5-5" to (0.5 to 2.5), "claude-haiku-4-5" to (1.0 to 5.0))
        /** For a model whose price nobody here knows: high, so that the limit holds. Never nothing. */
        internal val UNKNOWN = Price(10.0, 50.0, isKnown = false)

        internal fun price(model: String): Price = LIST[model.lowercase().substringAfterLast('/').replace('.', '-')]?.let { Price(it.first, it.second) } ?: UNKNOWN

        internal fun today(now: Long, zone: ZoneId = ZoneId.systemDefault()) = Instant.ofEpochSecond(now).atZone(zone).toLocalDate().atStartOfDay(zone).toEpochSecond()

        fun dollars(amount: Double) = "$" + if (amount == Math.rint(amount)) amount.toLong().toString() else "%.2f".format(java.util.Locale.ROOT, amount)

        private fun JsonObject.number(name: String) = (this[name] as? JsonPrimitive)?.doubleOrNull

        internal fun asked(body: String): Asked {
            val value = elementOrNull(body) as? JsonObject ?: JsonObject(emptyMap())
            val price = price((value["model"] as? JsonPrimitive)?.contentOrNull.orEmpty())
            // A Chinese character is three bytes and about one token; other words are cheaper than that.
            val read = body.toByteArray().size / 3.0
            // All that the answer is allowed to be.
            val limit = ((value["max_tokens"] ?: value["max_completion_tokens"]) as? JsonPrimitive)?.intOrNull ?: 4000
            var held = price.cost(read, limit.toDouble())
            var searches = 0.0
            val tools = (value["tools"] as? JsonArray)?.filterIsInstance<JsonObject>().orEmpty()
            if (tools.any { (it["type"] as? JsonPrimitive)?.contentOrNull?.contains("web_search") == true }) {
                searches = USES * SEARCH
                // The pages that are found are read too.
                held += price.cost(30_000.0, 0.0) + searches
            }
            return Asked(held, price, searches)
        }

        /** What was paid, and whether that was worked out from list prices. */
        internal fun paid(text: String, asked: Asked): Pair<Double, Boolean> {
            val usage = (elementOrNull(text) as? JsonObject)?.get("usage") as? JsonObject ?: return asked.held to true
            // OpenRouter says what it took.
            usage.number("cost")?.takeIf { it > 0 }?.let { return it to false }
            val searches = (usage["server_tool_use"] as? JsonObject)?.number("web_search_requests") ?: 0.0
            usage.number("input_tokens")?.let { read ->
                val all = read + 1.25 * (usage.number("cache_creation_input_tokens") ?: 0.0) + 0.1 * (usage.number("cache_read_input_tokens") ?: 0.0)
                return asked.price.cost(all, usage.number("output_tokens") ?: 0.0) + searches * SEARCH to true
            }
            usage.number("prompt_tokens")?.let { return asked.price.cost(it, usage.number("completion_tokens") ?: 0.0) + asked.searches to true }
            return asked.held to true
        }
    }
}
