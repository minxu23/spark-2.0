package dev.sparkcloud.spark2.core

import java.io.IOException
import java.io.InterruptedIOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonObjectBuilder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.addJsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okio.Buffer
import okio.BufferedSink

/** The model that the person chose. Nothing here picks another one by itself. */
class ModelChoice(val provider: Provider, model: String, base: String = "") {
    @Serializable
    enum class Provider(val title: String, /** Names to pick from. The person may enter any other. */ val suggestions: List<String>) {
        @SerialName("openRouter") OPEN_ROUTER("OpenRouter", listOf(
            "anthropic/claude-sonnet-5.5", "anthropic/claude-opus-5.5", "anthropic/claude-haiku-5.5",
            "deepseek/deepseek-v4.1-flash", "qwen/qwen3.8-flash", "z-ai/glm-5.3-flash", "openai/gpt-6-luna", "google/gemini-3.1-flash-lite",
            "z-ai/glm-5.4", "openai/gpt-6.1-terra", "openai/gpt-6.2-sol", "qwen/qwen4-max", "deepseek/deepseek-v4-pro",
            "google/gemini-3.8-flash", "moonshotai/kimi-k2.6")),
        @SerialName("anthropic") ANTHROPIC("Anthropic（Claude）", listOf("claude-sonnet-5-6", "claude-opus-5-6", "claude-haiku-5-5", "claude-fable-5-2")),
        @SerialName("compatible") COMPATIBLE("OpenAI 兼容接口", emptyList());

        /** Strong ones for the brief of the day. The first is taken until the person enters another. */
        val briefSuggestions: List<String> get() = when (this) {
            ANTHROPIC -> listOf("claude-sonnet-5-6", "claude-opus-5-6", "claude-fable-5-2")
            OPEN_ROUTER -> listOf("anthropic/claude-sonnet-5.6", "anthropic/claude-opus-5.6", "openai/gpt-6.2-sol")
            COMPATIBLE -> emptyList()
        }
    }

    val model = model.trim()
    /** Only for a compatible service. */
    val base = if (provider == Provider.COMPATIBLE) base.trim() else ""
    val title get() = provider.title + " · " + model

    override fun equals(other: Any?) = other is ModelChoice && provider == other.provider && model == other.model && base == other.base
    override fun hashCode() = title.hashCode()
}

/**
 * Asks the chosen model. The rules are those of `ModelClient.swift`: without thinking where that is possible,
 * and once more with a larger limit when an answer was cut off.
 */
internal class ModelClient(val choice: ModelChoice, internal val key: String, /** False once the person has changed the model or the key. */ private val isCurrent: () -> Boolean = { true }, private val load: Load) {
    class Question(val address: String, val headers: Map<String, String>, val body: String, /** How long the service may be silent. */ val seconds: Long)
    class Reply(val status: Int, val text: String)

    fun interface Load {
        /** Throws [PageReader.Offline] when nothing was sent, and [Broken] when the connection ended after that. */
        suspend fun load(question: Question): Reply
    }

    class Broken : IOException("connection lost")

    class Failure(
        message: String,
        /** The service refuses, and would refuse the next question as well. */
        val isRefusal: Boolean = false,
        /** The model does not want to write about this text. Asking the same again brings nothing. */
        val isAboutText: Boolean = false,
    ) : Exception(message)

    /** No network. The work goes on later and is no failure. */
    class Interrupted(
        message: String,
        /** The connection broke off after the question was sent, which may have been paid for. */
        val isBroken: Boolean = false,
        /** The answer came and could not be kept. */
        val isStorage: Boolean = false,
    ) : Exception(message)

    private class Answer(val text: String, val isCut: Boolean, val limit: Int)
    private class Refused(val status: Int, val reason: String, val detail: String) : Exception()

    /** The same, with what [around] does before and after each request. */
    fun wrapped(around: (Load) -> Load) = ModelClient(choice, key, isCurrent, around(load))

    /** A request that is not the plain question, such as a search. It goes the same way out. */
    suspend fun send(question: Question): Reply {
        if (!isCurrent()) throw Failure("模型或密钥刚刚改过，请重试。", isRefusal = true)
        return load.load(question)
    }

    suspend fun complete(prompt: String, limit: Int = 4000, seconds: Long = 600): String {
        coroutineContext.ensureActive()
        if (choice.model.isEmpty()) throw Failure("还没有填模型名。")
        val text = try {
            if (choice.provider == ModelChoice.Provider.ANTHROPIC) anthropic(prompt, limit, seconds) else compatible(prompt, limit, seconds)
        } catch (refused: Refused) {
            throw Failure(words(refused), isRefusal = refused.status in listOf(401, 402, 403, 404, 429))
        }
        return tidy(text).ifEmpty { throw Failure("模型没有返回正文，请重试或换一个模型。") }
    }

    // Services

    private suspend fun post(address: String, headers: Map<String, String>, seconds: Long, body: JsonObjectBuilder.() -> Unit): JsonObject {
        if (!isCurrent()) throw Failure("模型或密钥刚刚改过，请重试。", isRefusal = true)
        val reply = try { load.load(Question(address, headers, buildJsonObject(body).toString(), seconds)) } catch (_: PageReader.Offline) {
            throw Interrupted("没有网络，连上后接着做。")
        } catch (_: Broken) {
            throw Interrupted("连接断了，稍后接着做。", isBroken = true)
        } catch (_: InterruptedIOException) {
            throw Failure("模型没有及时回应，请重试。")
        } catch (_: IOException) { throw Failure("连不上模型服务，请检查网络和接口地址。") }
        val value = elementOrNull(reply.text) as? JsonObject
        if (reply.status != 200) {
            val error = value?.get("error")
            throw Refused(reply.status, ((error as? JsonObject)?.word("message") ?: value?.word("error") ?: value?.word("message")).orEmpty().firstPoints(200), reply.text.take(2000))
        }
        return value ?: throw Failure("读不懂模型服务的答复，这个接口可能不兼容。")
    }

    private fun JsonObject.word(name: String): String? = (this[name] as? JsonPrimitive)?.contentOrNull
    private fun parts(value: JsonElement?) = (value as? JsonArray)?.filterIsInstance<JsonObject>().orEmpty()

    private fun JsonObjectBuilder.question(prompt: String) {
        put("model", choice.model)
        putJsonArray("messages") { addJsonObject { put("role", "user"); put("content", prompt) } }
    }

    private suspend fun anthropic(prompt: String, limit: Int, seconds: Long): String {
        suspend fun ask(limit: Int): Answer {
            // Models differ in how they are told not to think. Some cannot be told at all.
            var thinking: String? = "disabled"
            var effort: String? = null
            while (true) {
                // What it thinks counts too. A small limit would cut the answer off, and the next one is paid again.
                val used = if (thinking == null) maxOf(limit, LONG) else limit
                try {
                    val value = post("https://api.anthropic.com/v1/messages", mapOf("x-api-key" to key, "anthropic-version" to "2023-06-01"), seconds) {
                        question(prompt)
                        put("max_tokens", used)
                        thinking?.let { putJsonObject("thinking") { put("type", it) } }
                        effort?.let { putJsonObject("output_config") { put("effort", it) } }
                    }
                    if (value["content"] !is JsonArray) throw Failure("读不懂模型服务的答复。")
                    val reason = value.word("stop_reason")
                    if (reason == "refusal") throw Failure("模型拒绝写完这一段，请换一个模型。", isAboutText = true)
                    if (reason == "model_context_window_exceeded") throw Failure("文字超过了这个模型能读的长度，请换一个模型。")
                    return Answer(parts(value["content"]).filter { it.word("type") == "text" }.joinToString("") { it.word("text").orEmpty() }, reason == "max_tokens", used)
                } catch (refused: Refused) {
                    if (refused.status != 400 || thinking == null || !refused.detail.contains("thinking", ignoreCase = true)) throw refused
                    // Some cannot be told not to think, and name the way to think as little as they can.
                    if (thinking == "disabled" && "output_config.effort" in refused.detail) {
                        thinking = "adaptive"
                        effort = "low"
                    } else {
                        thinking = if (thinking == "disabled" && "between_tools" in refused.detail) "between_tools" else null
                        effort = null
                    }
                }
            }
        }
        var answer = ask(limit)
        if (answer.isCut && answer.limit < LONG) answer = ask(LONG)
        // Half a text would look like a whole one.
        if (answer.isCut) throw Failure(CUT)
        return answer.text
    }

    private suspend fun compatible(prompt: String, limit: Int, seconds: Long): String {
        val isRouter = choice.provider == ModelChoice.Provider.OPEN_ROUTER
        val url = if (isRouter) "https://openrouter.ai/api/v1/chat/completions" else address(choice.base)?.toString() ?: throw Failure("接口地址不对。请填以 https:// 开头的地址，到 /v1 为止。")
        var name = "max_tokens"
        suspend fun send(limit: Int, effort: String?) = post(url, mapOf("Authorization" to "Bearer $key", "Accept" to "application/json"), seconds) {
            question(prompt)
            put(name, limit)
            if (effort != null) putJsonObject("reasoning") { put("effort", effort) }
        }
        suspend fun ask(limit: Int, effort: String?): Answer {
            val value = try { send(limit, effort) } catch (refused: Refused) {
                if (refused.status != 400 || name != "max_tokens" || "max_completion_tokens" !in refused.detail) throw refused
                // The newer models of OpenAI want another name.
                name = "max_completion_tokens"
                send(limit, effort)
            }
            val first = parts(value["choices"]).firstOrNull()
            val message = first?.get("message") as? JsonObject ?: throw Failure("读不懂模型服务的答复，这个接口可能不兼容。")
            val reason = first.word("finish_reason")
            if (reason == "content_filter" || reason == "error") throw Failure("模型中途停下了，没有写完。请重试或换一个模型。", isAboutText = reason == "content_filter")
            return Answer(message.word("content") ?: parts(message["content"]).joinToString("") { it.word("text").orEmpty() }, reason == "length", limit)
        }
        var effort = if (isRouter) "none" else null
        var answer = try { ask(limit, effort) } catch (refused: Refused) {
            if (effort == null || refused.status !in listOf(400, 422)) throw refused
            // This one always thinks, and what it thinks counts too.
            effort = null
            ask(maxOf(limit, LONG), null)
        }
        if (answer.isCut && limit < LONGEST) {
            // Some services allow less than that.
            try { answer = ask(LONGEST, effort ?: if (isRouter) "low" else null) } catch (refused: Refused) { if (refused.status !in listOf(400, 422)) throw refused }
        }
        if (answer.isCut) throw Failure(CUT)
        return answer.text
    }

    private fun words(refused: Refused): String = when (refused.status) {
        401 -> "密钥无效，请到「助手与模型」重新填写。"
        402 -> "模型账号的可用额度不足。"
        403 -> "模型服务拒绝了访问，请核对账号能不能用这个模型。"
        404 -> "模型服务里没有这个模型，请核对模型名。"
        429 -> "模型服务说请求太频繁或额度已用完，过一会儿再试。"
        in 500..599 -> "模型服务暂时出错（${refused.status}），过一会儿再试。"
        else -> "模型服务没有接受请求（${refused.status}），请核对模型名。"
    } + if (refused.reason.isEmpty()) "" else "原话：" + refused.reason.replace(key, "…")

    companion object {
        private const val LONG = 20_000
        private const val LONGEST = 32_000
        /** No answer of a model is that long. */
        private const val MOST_BYTES = 20_000_000L
        private const val CUT = "模型的答复超过了长度上限，没有写完。请重试或换一个模型。"

        fun address(base: String): HttpUrl? {
            val text = base.trim().trimEnd('/')
            // OkHttp forgives marks that nobody would mean.
            if (!text.startsWith("https://", ignoreCase = true) || '\\' in text || '?' in text || '#' in text) return null
            val url = text.toHttpUrlOrNull()?.takeIf { it.username.isEmpty() && it.password.isEmpty() } ?: return null
            return if (url.encodedPath.endsWith("/chat/completions")) url else url.newBuilder().addPathSegments("chat/completions").build()
        }

        // Tidying

        private const val HAN = "\\u4E00-\\u9FFF\\u3400-\\u4DBF"
        private val CODE = Regex("```[\\s\\S]*?```|`[^`\\n]*`")
        private val SPACE = Regex("(?<=[$HAN])[ \\t]+(?=[A-Za-z0-9])|(?<=[A-Za-z0-9])[ \\t]+(?=[$HAN])")

        /** Takes out thoughts that got into the text, and the spaces between Chinese and Latin letters. */
        fun tidy(whole: String): String {
            var text = whole.trim()
            fun end() = text.indexOf("</think>", ignoreCase = true)
            // Thoughts stand at the beginning. Further down the text itself may speak of the mark.
            while (text.startsWith("<think>", ignoreCase = true)) text = if (end() < 0) return "" else text.substring(end() + 8).trim()
            // Some services leave out the first mark.
            if (end() >= 0 && !text.contains("<think>", ignoreCase = true)) text = text.substring(end() + 8).trim()
            val result = StringBuilder()
            var last = 0
            for (code in CODE.findAll(text)) {
                result.append(text.substring(last, code.range.first).replace(SPACE, "")).append(code.value)
                last = code.range.last + 1
            }
            return result.append(text.substring(last).replace(SPACE, "")).toString()
        }

        // The network

        private val client by lazy {
            // Never on to another address, which would get the key.
            OkHttpClient.Builder().cookieJar(CookieJar.NO_COOKIES).cache(null).followRedirects(false).followSslRedirects(false)
                .connectTimeout(30, TimeUnit.SECONDS).writeTimeout(60, TimeUnit.SECONDS).build()
        }

        /** Sent once only, because every question costs money. */
        private class Once(private val text: ByteArray) : RequestBody() {
            @Volatile var isSent = false
            override fun contentType() = "application/json".toMediaType()
            override fun contentLength() = text.size.toLong()
            override fun isOneShot() = true
            override fun writeTo(sink: BufferedSink) {
                isSent = true
                sink.write(text)
            }
        }

        fun network(isOffline: () -> Boolean) = Load { question ->
            val body = Once(question.body.toByteArray())
            val request = Request.Builder().url(question.address.toHttpUrl()).header("User-Agent", "Spark/1.0").post(body)
            question.headers.forEach(request::header)
            val call = client.newBuilder().readTimeout(question.seconds, TimeUnit.SECONDS).build().newCall(request.build())
            try {
                suspendCancellableCoroutine { done ->
                    done.invokeOnCancellation { call.cancel() }
                    call.enqueue(object : Callback {
                        override fun onFailure(call: Call, e: IOException) = done.resumeWith(Result.failure(e))
                        override fun onResponse(call: Call, response: Response) = done.resumeWith(runCatching {
                            response.use {
                                val data = Buffer()
                                val source = it.body.source()
                                while (source.read(data, 65_536) >= 0) if (data.size > MOST_BYTES) throw IOException("too large")
                                Reply(it.code, data.readUtf8())
                            }
                        })
                    })
                }
            } catch (problem: IOException) {
                throw when {
                    problem is InterruptedIOException && !isOffline() && body.isSent -> problem
                    body.isSent -> Broken()
                    isOffline() -> PageReader.Offline()
                    // A connection that never came about cost nothing, and is not taken for a request that was not answered.
                    problem is InterruptedIOException -> IOException("no connection", problem)
                    else -> problem
                }
            }
        }
    }
}
