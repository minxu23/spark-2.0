package dev.sparkcloud.spark2.core

import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okio.Buffer

/** Loads one file from the web, without cookies and without saying where its address was seen. */
fun interface WebLoader {
    class TooLarge : IOException("too large")

    suspend fun load(address: String): ByteArray

    /** The site answered, and not with the file. */
    class Refused(val status: Int) : IOException("status $status")
    class Answer(val data: ByteArray, /** Where the file lay in the end. */ val address: String)

    companion object {
        const val LIMIT = 8_000_000L

        private val client by lazy {
            OkHttpClient.Builder().cookieJar(CookieJar.NO_COOKIES).cache(null).dns(WebAddress.dns)
                .connectTimeout(10, TimeUnit.SECONDS).readTimeout(15, TimeUnit.SECONDS).callTimeout(30, TimeUnit.SECONDS)
                // Runs for every step of a redirect.
                .addNetworkInterceptor(Interceptor { chain ->
                    val address = chain.request().url
                    if (!address.isHttps || WebAddress.isPrivate(address.host)) throw IOException("refused address")
                    chain.proceed(chain.request())
                }).build()
        }

        /** One file that belongs to a web page, as its server gave it. */
        class Part(val status: Int, val type: String, val charset: String?, val headers: Map<String, String>, val data: ByteArray)

        private val steps by lazy { client.newBuilder().followRedirects(false).followSslRedirects(false).build() }

        /** Loads a script or a style for a page and follows it only within the site of the page. Waits, so call it from a thread of its own. */
        fun part(page: String, address: String, headers: Map<String, String>): Part {
            var next = address
            repeat(5) {
                if (!WebAddress.isOwnPart(page, next)) throw IOException("refused address")
                val request = Request.Builder().url(next)
                for ((name, value) in headers) if (name.lowercase() !in listOf("accept-encoding", "x-requested-with", "cookie", "host")) request.header(name, value)
                steps.newCall(request.build()).execute().use { response ->
                    val target = response.header("Location")?.takeIf { response.isRedirect }?.let(response.request.url::resolve)
                    if (target == null) {
                        val kind = response.body.contentType()
                        return Part(response.code, kind?.let { "${it.type}/${it.subtype}" } ?: "text/plain", kind?.charset()?.name(),
                                    response.headers.toMultimap().filterKeys { it !in listOf("content-encoding", "content-length", "content-type", "set-cookie", "transfer-encoding") }
                                        .mapValues { it.value.joinToString(", ") }, contents(response))
                    }
                    next = target.toString()
                }
            }
            throw IOException("too many steps")
        }

        /** Counted while it comes, because a packed answer can be a thousand times as large as it seems. */
        private fun contents(response: Response): ByteArray {
            val data = Buffer()
            val source = response.body.source()
            while (source.read(data, 65_536) >= 0) if (data.size > LIMIT) throw TooLarge()
            return data.readByteArray()
        }

        val network = WebLoader { ask(it).data }

        /** Every step of a redirect is asked for with encryption. With a [body] of JSON it is sent there, and not followed. */
        suspend fun ask(address: String, body: String? = null): Answer {
            var next = address
            repeat(8) {
                val url = WebAddress.encrypted(next) ?: throw IOException("refused address")
                val request = Request.Builder().url(url).header("User-Agent", "Spark/1.0")
                if (body != null) request.post(body.toRequestBody("application/json".toMediaType()))
                val call = steps.newCall(request.build())
                val answer = suspendCancellableCoroutine { done ->
                    done.invokeOnCancellation { call.cancel() }
                    call.enqueue(object : Callback {
                        override fun onFailure(call: Call, e: IOException) = done.resumeWith(Result.failure(e))

                        override fun onResponse(call: Call, response: Response) = done.resumeWith(runCatching {
                            response.use {
                                val target = it.header("Location")?.takeIf { _ -> body == null && it.isRedirect }?.let(it.request.url::resolve)
                                if (target != null) Answer(ByteArray(0), target.toString()) to true
                                else if (it.code != 200) throw Refused(it.code)
                                else Answer(contents(it), it.request.url.toString()) to false
                            }
                        })
                    })
                }
                if (!answer.second) return answer.first
                next = answer.first.address
            }
            throw IOException("too many steps")
        }
    }
}

/** Makes a picture small enough to keep. Android and not this module knows how pictures are read. */
fun interface PictureFitter {
    sealed interface Answer {
        class Picture(val data: ByteArray, val ending: String) : Answer
        /** Marks that count visitors, and icons. */
        data object Tiny : Answer
        data object Missing : Answer
    }

    suspend fun fit(data: ByteArray): Answer
}

/** Fetches the pictures that a page shows, so that the article keeps them without the network. The rules follow `PagePictures.swift`. */
internal class PagePictures(private val loader: WebLoader, private val fitter: PictureFitter) {
    /** The text names the stored pictures. One that is missing keeps its address there. */
    class Taken(val text: String, val files: List<NamedFile> = emptyList(), private val missing: Int = 0, private val tiny: Int = 0) {
        val note get() = when {
            missing > 0 -> "有 $missing 张图片没有取到，可以在浏览器里看。"
            tiny > 0 && files.isEmpty() -> "网页里只有图标大小的图片，没有存下。"
            else -> null
        }
    }

    /** A picture in Markdown and where it stands, with the link around it, because a stored picture opens in Spark. */
    class Reference(val range: IntRange, val alt: String, val address: String,
                    /** Nothing else stands on its line but the marks of a quote, which are these. */
                    val isAlone: Boolean, val quote: String)

    /**
     * In a text that [isNew], icons leave it and a picture in the middle of a line gets a place of its own, where the reader draws it.
     * In an article that is there already the notes count the paragraphs, so only pictures that stand alone take part.
     */
    suspend fun take(source: String, beside: List<LocalLibrary.Entry.Attached>, isNew: Boolean): Taken {
        if ("![" !in source) return Taken(source)
        var text = SparkText.normalizeLineEndings(source)
        if (isNew) text = apart(text)
        val references = references(text).filter { isNew || it.isAlone }
        val addresses = references.map { it.address }.distinct()
        val found = load(addresses.take(maxOf(0, minOf(MOST, LocalLibrary.MOST_FILES - beside.size))))

        val names = mutableMapOf<String, String?>()
        val used = beside.map { it.name.lowercase() }.toMutableSet()
        val files = mutableListOf<NamedFile>()
        var number = 0
        var missing = 0
        var tiny = 0
        var room = minOf(MOST_BYTES, LocalLibrary.MOST_BYTES - beside.sumOf { it.size })
        for (address in addresses) {
            // One after the other, because an open picture is many times as large as its file.
            when (val answer = found[address]?.let { fitter.fit(it) } ?: PictureFitter.Answer.Missing) {
                is PictureFitter.Answer.Picture -> if (answer.data.size > room) missing += 1 else {
                    do { number += 1 } while ("图片-$number.${answer.ending}" in used)
                    val name = "图片-$number.${answer.ending}"
                    used += name
                    names[address] = name
                    files += NamedFile(name, answer.data)
                    room -= answer.data.size
                }
                PictureFitter.Answer.Tiny -> if (isNew) names[address] = null else tiny += 1
                PictureFitter.Answer.Missing -> missing += 1
            }
        }
        if (names.isEmpty()) return Taken(if (isNew) text else source, files, missing, tiny)
        // Once from the front to the back, because a page may name one picture thousands of times in one paragraph.
        val result = StringBuilder()
        val below = StringBuilder()
        var at = 0
        var stop = 0
        fun close() {
            result.append(text, at, stop).append(below)
            below.clear()
            at = stop
        }
        for (reference in references) {
            if (reference.address !in names) continue
            if (below.isNotEmpty() && reference.range.first >= stop) close()
            result.append(text, at, reference.range.first)
            at = reference.range.last + 1
            val picture = names[reference.address]?.let { "![${reference.alt}](<$it>)" }
            if (picture != null && !reference.isAlone) {
                // Below the paragraph, the list or the table, and in the same quote.
                if (below.isEmpty()) stop = end(reference, text)
                below.append("\n${reference.quote}\n${reference.quote}$picture")
            } else {
                result.append(picture.orEmpty())
            }
        }
        if (below.isNotEmpty()) close()
        return Taken(result.append(text, at, text.length).toString(), files, missing, tiny)
    }

    private suspend fun load(addresses: List<String>): Map<String, ByteArray> {
        val found = ConcurrentHashMap<String, ByteArray>()
        var loaded = 0L
        withTimeoutOrNull(PATIENCE) {
            var rest = addresses
            while (rest.isNotEmpty()) {
                // Each of them may be as large as the limit of one.
                val count = minOf(4L, (MOST_LOADED - loaded) / WebLoader.LIMIT).toInt()
                if (count <= 0) break
                coroutineScope {
                    rest.take(count).map { address ->
                        async {
                            try {
                                loader.load(address).also { found[address] = it }.size.toLong()
                            } catch (_: WebLoader.TooLarge) { WebLoader.LIMIT } catch (_: IOException) { 0 }
                        }
                    }.awaitAll()
                }.forEach { loaded += it }
                rest = rest.drop(count)
            }
        }
        return found
    }

    companion object {
        const val MOST = 24
        /** Below the limit of the service for one article, because the text and its pictures travel in one request. */
        const val MOST_BYTES = 8 * 1024 * 1024
        /** What one page may load in all, because the network may be a paid one. */
        const val MOST_LOADED = 40L * 1024 * 1024
        private val PATIENCE = 45.seconds

        /** What follows the words of a picture. Its parts are bounded, because a page may open thousands that it never closes. */
        private val TARGET = Regex("""\]\((?:<(https?:[^>]{1,4000})>|(https?:[^)\s]{1,4000}))(?:\s{1,20}"[^"]{0,1000}")?\)""")
        /** No article shows so many. */
        private const val MOST_REFERENCES = 2000
        private val LINK_END = Regex("""\]\((?:<[^>]{0,4000}>|[^)\s]{0,4000})\)""")
        private val NUMBER = Regex("""^[\s>]*\d+[.)]\s""")

        private fun isBlank(line: CharSequence) = line.all { it in " >\t" }

        /** Where the lines end that belong together with this one. */
        private fun end(reference: Reference, text: CharSequence): Int {
            var place = reference.range.last + 1
            while (true) {
                val next = text.indexOf('\n', place)
                if (next < 0) return text.length
                val stop = text.indexOf('\n', next + 1).let { if (it < 0) text.length else it }
                if (isBlank(text.subSequence(next + 1, stop))) return next
                place = stop
            }
        }

        /** Lines that show only pictures become paragraphs of their own, without the marks of a list, a heading or bold words. */
        fun apart(text: String): String {
            val references = references(text)
            if (references.isEmpty()) return text
            val lines = mutableListOf<String>()
            var isAfter = false
            var start = 0
            var index = 0
            for (line in text.split("\n")) {
                val end = start + line.length
                val first = index
                while (index < references.size && references[index].range.first < end) index += 1
                val here = references.subList(first, index)
                val rest = StringBuilder()
                var at = start
                here.forEach { rest.append(text, at, it.range.first); at = it.range.last + 1 }
                rest.append(text, at, end)
                val isOnly = here.isNotEmpty() && rest.toString().replace(NUMBER, "").all { it in " \t>-*+#_" }
                val last = lines.lastOrNull()
                if ((isAfter || isOnly) && last != null && !isBlank(last) && !isBlank(line)) lines += here.firstOrNull()?.quote.orEmpty()
                if (isOnly) here.forEachIndexed { number, reference ->
                    if (number > 0) lines += reference.quote
                    lines += reference.quote + text.substring(reference.range)
                } else lines += line
                isAfter = isOnly
                start = end + 1
            }
            return lines.joinToString("\n")
        }

        /** The pictures on the web that the text shows. Code only speaks of them. */
        fun references(text: String): List<Reference> {
            val found = mutableListOf<Reference>()
            var isCode = false
            var start = 0
            for (line in text.split("\n")) {
                val begin = start
                start += line.length + 1
                if (line.dropWhile { it == ' ' || it == '>' }.startsWith("```")) { isCode = !isCode; continue }
                if (isCode || "![" !in line) continue
                val quote = line.takeWhile { it == ' ' || it == '>' }
                val firstWord = line.indices.firstOrNull { it >= quote.length && !line[it].isWhitespace() } ?: line.length
                val lastWord = line.indexOfLast { !it.isWhitespace() }
                var place = 0
                var close = -1
                var target: MatchResult? = null
                var ticks = 0
                var counted = 0
                while (found.size < MOST_REFERENCES) {
                    var from = line.indexOf("![", place)
                    if (from < 0) break
                    if (close < from + 2) {
                        close = line.indexOf(']', from + 2)
                        if (close < 0) break
                        target = TARGET.matchAt(line, close)
                    }
                    place = from + 2
                    val match = target ?: continue
                    val alt = line.substring(from + 2, close)
                    var to = match.range.last + 1
                    place = to
                    while (counted < from) if (line[counted++] == '`') ticks += 1
                    if (ticks % 2 != 0) continue
                    if (from > 0 && line[from - 1] == '[') LINK_END.matchAt(line, to)?.let {
                        from -= 1
                        to = it.range.last + 1
                        place = to
                    }
                    found += Reference(begin + from until begin + to, alt, match.groupValues[1].ifEmpty { match.groupValues[2] }, firstWord >= from && lastWord < to,
                                       if ('>' in quote) quote else "")
                }
            }
            return found
        }
    }
}
