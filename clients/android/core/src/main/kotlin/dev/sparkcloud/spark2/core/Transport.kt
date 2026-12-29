package dev.sparkcloud.spark2.core

import java.io.IOException
import java.security.MessageDigest
import java.security.cert.CertPathValidatorException
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.X509TrustManager
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import okhttp3.Call
import okhttp3.Callback
import okhttp3.ConnectionPool
import okhttp3.ConnectionSpec
import okhttp3.CookieJar
import okhttp3.EventListener
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okhttp3.Response
import okio.BufferedSink

class ReadingProblem(val kind: Kind, val status: Int = 0, val reason: String? = null) : Exception("$kind $status") {
    enum class Kind {
        /** No address answered, so the request never left this device. */
        UNREACHABLE,
        /** The request was sent but no complete reply arrived. The service may have acted on it. */
        LOST,
        /** The certificate is not the one from the QR code, or the system does not trust it. */
        CERTIFICATE,
        REFUSED,
        UNREADABLE,
        /** The answering service is not the kind the QR code named. */
        WRONG_SERVICE,
        /** The library of this phone could not be read. [reason] says why, in words for the person. */
        LIBRARY,
    }

    /** What was read before must leave the screen, whether the device or only the item lost its access. */
    val hidesContent get() = kind == Kind.REFUSED && status in listOf(403, 404)

    /** The credential itself no longer works, as opposed to one document or one operation. */
    val endsSession
        get() = kind == Kind.WRONG_SERVICE || kind == Kind.REFUSED && status == 403 && reason in ENDING

    /** The thirty days of this device are over. Nobody took its access away. */
    val isExpiry get() = reason == EXPIRED
    /** The service cannot be reached, or cannot answer now. Asking again later may help. */
    internal val isPassing get() = kind == Kind.UNREACHABLE || kind == Kind.LOST || kind == Kind.REFUSED && (status == 429 || status >= 500)
    internal val isLost get() = kind == Kind.LOST
    internal fun isRefusal(vararg states: Int) = kind == Kind.REFUSED && status in states

    internal companion object {
        const val EXPIRED = "device_expired"
        // Spark itself never answers 401 to a credential. Something in between does, and that says nothing about the access.
        // The last two: the account waits for deletion. No device of it may read any more.
        private val ENDING = listOf("access_denied", EXPIRED, "pairing_pending", "account_pending", "account_frozen")
    }
}

/** One HTTPS exchange. The certificate rule belongs to the request, never to the whole app. */
fun interface Transport {
    /** [connect] covers finding the address and the handshake, [total] everything. Both in seconds. */
    data class Limits(val connect: Long, val total: Long, /** How long the reply may stand still. */ val idle: Long = 30)

    /** [once]: never send it twice, because the service acts on it. */
    class Message(val url: String, val bearer: String, val body: String, val certificate: String?, val limits: Limits, val once: Boolean,
                  /** The reply is wanted as it comes, such as a part of a file. */ val raw: Boolean = false)

    class Reply(val status: Int, val body: String, /** Only for a raw request that was carried out. */ val bytes: ByteArray? = null)

    /** Throws [ReadingProblem] when there is no complete reply. */
    suspend fun send(message: Message): Reply
}

internal fun fingerprint(data: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(data).let { sum ->
        // A feed can name twenty thousand articles, and a format for every byte takes long.
        String(CharArray(sum.size * 2) { "0123456789abcdef"[sum[it / 2].toInt() shr (if (it % 2 == 0) 4 else 0) and 15] })
    }

class HttpsTransport : Transport {
    private val open = OkHttpClient.Builder()
        .followRedirects(false).followSslRedirects(false)
        .cookieJar(CookieJar.NO_COOKIES).cache(null)
        .connectionSpecs(listOf(ConnectionSpec.MODERN_TLS))
        .readTimeout(30, TimeUnit.SECONDS).writeTimeout(30, TimeUnit.SECONDS)
        .build()
    private val pinned = ConcurrentHashMap<String, OkHttpClient>()

    private fun client(certificate: String?): OkHttpClient {
        if (certificate == null) return open
        return pinned.getOrPut(certificate) {
            val trust = OnlyThisCertificate(certificate)
            val context = SSLContext.getInstance("TLS").apply { init(null, arrayOf(trust), null) }
            // The fingerprint names one certificate, whatever address the computer has today.
            open.newBuilder().sslSocketFactory(context.socketFactory, trust).hostnameVerifier(HostnameVerifier { _, _ -> true }).build()
        }
    }

    private class OnlyThisCertificate(private val fingerprint: String) : X509TrustManager {
        override fun checkServerTrusted(chain: Array<X509Certificate>, authType: String) {
            if (chain.isEmpty() || fingerprint(chain[0].encoded) != fingerprint) throw CertificateException("fingerprint")
        }

        override fun checkClientTrusted(chain: Array<X509Certificate>, authType: String) = throw CertificateException("client")
        override fun getAcceptedIssuers() = emptyArray<X509Certificate>()
    }

    private class Body(text: String, private val once: Boolean) : RequestBody() {
        // Not on the thread that asks.
        private val bytes by lazy { text.toByteArray() }
        override fun contentType(): MediaType = "application/json".toMediaType()
        override fun contentLength() = bytes.size.toLong()
        override fun isOneShot() = once
        override fun writeTo(sink: BufferedSink) { sink.write(bytes) }
    }

    override suspend fun send(message: Transport.Message): Transport.Reply = coroutineScope {
        val sent = AtomicBoolean()
        val listener = object : EventListener() {
            override fun requestHeadersStart(call: Call) = sent.set(true)
        }
        val call = client(message.certificate).newBuilder()
            .callTimeout(message.limits.total, TimeUnit.SECONDS)
            .connectTimeout(message.limits.connect, TimeUnit.SECONDS)
            .readTimeout(message.limits.idle, TimeUnit.SECONDS)
            .eventListener(listener)
            // The service may just have closed an idle connection. Other requests are then repeated, this one cannot be.
            .apply { if (message.url.startsWith("https://127.0.0.1:")) proxy(java.net.Proxy.NO_PROXY) }
            .apply { if (message.once) connectionPool(ConnectionPool(0, 1, TimeUnit.SECONDS)) }
            .build()
            .newCall(Request.Builder().url(message.url)
                .header("Authorization", "Bearer " + message.bearer)
                .header("User-Agent", "Spark/2.0")
                .post(Body(message.body, message.once)).build())
        val result = CompletableDeferred<Transport.Reply>()
        fun broken() = ReadingProblem(if (sent.get()) ReadingProblem.Kind.LOST else ReadingProblem.Kind.UNREACHABLE)
        // Looking up a name cannot be interrupted, so the wait for it ends here and not in the client.
        val watch = launch {
            delay(message.limits.connect * 1000)
            if (!sent.get()) {
                call.cancel()
                result.completeExceptionally(broken())
            }
        }
        call.enqueue(object : Callback {
            override fun onFailure(call: Call, e: IOException) {
                result.completeExceptionally(if (e.isAboutCertificate()) ReadingProblem(ReadingProblem.Kind.CERTIFICATE) else broken())
            }

            override fun onResponse(call: Call, response: Response) {
                try {
                    val reply = response.use {
                        val source = it.body.source()
                        if (source.request(MAX_BYTES)) throw ReadingProblem(ReadingProblem.Kind.UNREADABLE)
                        if (message.raw && it.code == 200) Transport.Reply(it.code, "", source.buffer.readByteArray()) else Transport.Reply(it.code, source.buffer.readUtf8())
                    }
                    result.complete(reply)
                } catch (_: IOException) {
                    result.completeExceptionally(broken())
                } catch (problem: ReadingProblem) {
                    result.completeExceptionally(problem)
                }
            }
        })
        try {
            result.await()
        } finally {
            watch.cancel()
            // Without effect on a call that has ended.
            call.cancel()
        }
    }

    private fun IOException.isAboutCertificate() = generateSequence(this as Throwable) { it.cause }.take(8)
        .any { it is CertificateException || it is CertPathValidatorException || it is SSLPeerUnverifiedException }

    private companion object {
        const val MAX_BYTES = 64L * 1024 * 1024
    }
}
