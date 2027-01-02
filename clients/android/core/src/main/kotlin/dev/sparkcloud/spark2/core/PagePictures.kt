package dev.sparkcloud.spark2.core

import java.io.File
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.time.Duration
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
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okio.Buffer
import okio.sink

/** Loads one file from the web, without cookies. */
fun interface WebLoader {
    class TooLarge : IOException("too large")
    class NoRoom : IOException("no space")

    /** [site] is the page that shows the file, told only when a server refuses without it, and then only its host. */
    suspend fun load(address: String, site: String?): ByteArray

    /** The site answered, and not with the file. */
    class Refused(val status: Int) : IOException("status $status")
    class Answer(val data: ByteArray, /** Where the file lay in the end. */ val address: String,
                 /** Where it is to be looked for the next time. A detour that is not meant to last is left out. */ val lasting: String = address,
                 /** What the server wants to hear the next time, so that it need not send the same file again. */ val mark: String? = null)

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
        private fun contents(response: Response, limit: Long = LIMIT): ByteArray {
            if (response.body.contentLength() > limit) throw TooLarge()
            val data = Buffer()
            val source = response.body.source()
            while (source.read(data, 65_536) >= 0) if (data.size > limit) throw TooLarge()
            return data.readByteArray()
        }

        val network = WebLoader { address, site ->
            try { ask(address, imagePage = site.orEmpty()).data } catch (refused: Refused) {
                // Some servers give their pictures only to pages of their own.
                val origin = site?.toHttpUrlOrNull()?.takeIf { it.isHttps }?.resolve("/") ?: throw refused
                if (refused.status !in listOf(401, 403)) throw refused
                ask(address, referer = origin.toString(), imagePage = site.orEmpty()).data
            }
        }

        private class Step<T>(val next: String?, val answer: T?)

        /** Every step of a redirect is asked for with encryption. [read] gets the file and the address to look for it the next time. */
        private suspend fun <T : Any> follow(client: OkHttpClient, address: String, follows: Boolean = true, prepare: (Request.Builder, String) -> Unit = { _, _ -> }, read: (Response, String) -> T): T {
            var next = address
            var lasting: String? = null
            repeat(8) {
                val url = WebAddress.encrypted(next) ?: throw IOException("refused address")
                val call = client.newCall(Request.Builder().url(url).header("User-Agent", "Spark/1.0").also { prepare(it, url) }.build())
                val step = suspendCancellableCoroutine { done ->
                    done.invokeOnCancellation { call.cancel() }
                    call.enqueue(object : Callback {
                        override fun onFailure(call: Call, e: IOException) = done.resumeWith(Result.failure(e))

                        override fun onResponse(call: Call, response: Response) = done.resumeWith(runCatching {
                            response.use {
                                val target = it.header("Location")?.takeIf { _ -> follows && it.isRedirect }?.let(it.request.url::resolve)
                                if (target != null) {
                                    if (it.code !in listOf(301, 308) && lasting == null) lasting = url
                                    Step<T>(target.toString(), null)
                                } else if (it.code != 200 && it.code != 206) throw Refused(it.code) else Step(null, read(it, lasting ?: it.request.url.toString()))
                            }
                        })
                    })
                }
                step.answer?.let { return it }
                next = step.next.orEmpty()
            }
            throw IOException("too many steps")
        }

        /**
         * With a [body] of JSON it is sent there, and not followed.
         * A server that knows the [mark] of the file and has nothing newer refuses with 304.
         */
        suspend fun ask(address: String, body: String? = null, referer: String? = null, mark: String? = null, headers: Map<String, String> = emptyMap(), imagePage: String? = null): Answer {
            val first = WebAddress.host(address)
            return follow(steps, address, follows = body == null, prepare = { request, url ->
                if (imagePage != null && !WebAddress.imageAllowed(url, imagePage)) throw IOException("unavailable picture")
                headers.forEach(request::header)
                // Not to another server that the picture was moved to.
                if (referer != null && url.toHttpUrlOrNull()?.host == first) request.header("Referer", referer)
                mark?.split('\n')?.let { (tag, date) ->
                    if (tag.isNotEmpty()) request.header("If-None-Match", tag)
                    if (date.isNotEmpty()) request.header("If-Modified-Since", date)
                }
                if (body != null) request.post(body.toRequestBody("application/json".toMediaType()))
            }) { response, lasting ->
                fun header(name: String) = response.header(name)?.takeIf { value -> value.length <= 300 && value.all { char -> char in ' '..'~' } }.orEmpty()
                val new = header("ETag") + "\n" + header("Last-Modified")
                Answer(contents(response), response.request.url.toString(), lasting, new.takeIf { it.length > 1 })
            }
        }

        private val patient by lazy { steps.newBuilder().readTimeout(60, TimeUnit.SECONDS).callTimeout(1, TimeUnit.HOURS).build() }

        /** Loads a long file, such as the audio of an episode, without holding it in memory. [tell] hears how many percent are there. */
        suspend fun save(address: String, file: File, tell: (Int) -> Unit) = follow(patient, address) { response, _ ->
            val whole = response.body.contentLength()
            // Some space stays for the rest of the phone.
            fun room() = file.absoluteFile.parentFile!!.usableSpace - 100_000_000
            if (whole > MOST_AUDIO) throw TooLarge()
            if (whole > room()) throw NoRoom()
            var told = 0
            file.sink().use { sink ->
                val part = Buffer()
                var count = 0L
                var left = room()
                while (true) {
                    val new = response.body.source().read(part, 65_536)
                    if (new < 0) break
                    count += new
                    left -= new
                    if (count > MOST_AUDIO) throw TooLarge()
                    if (left < 0) throw NoRoom()
                    sink.write(part, new)
                    val share = if (whole > 0) (count * 100 / whole).toInt().coerceAtMost(100) else 0
                    if (share > told) { told = share; tell(share) }
                }
            }
        }

        private const val START = 1024L

        /** Loads a file that may be larger than a page. With [onlyStart] no more than its beginning is taken, whatever the server sends. */
        suspend fun file(address: String, limit: Long, onlyStart: Boolean): ByteArray =
            follow(if (limit > LIMIT) patient else steps, address, prepare = { request, _ -> if (onlyStart) request.header("Range", "bytes=0-${START - 1}") }) { response, _ ->
                if (!onlyStart) contents(response, limit) else response.body.source().let { it.request(START); it.readByteArray(minOf(START, it.buffer.size)) }
            }

        private const val MOST_AUDIO = 2_000_000_000L
    }
}

/** Makes a picture small enough to keep. Android and not this module knows how pictures are read. */
fun interface PictureFitter {
    sealed interface Answer {
        class Picture(val data: ByteArray, val ending: String, val originalSize: Pair<Int, Int>? = null) : Answer
        /** Marks that count visitors, and icons. */
        data object Tiny : Answer
        data object Missing : Answer
    }

    suspend fun fit(data: ByteArray): Answer
    fun largeQrCodes(data: ByteArray): List<String> = emptyList()
}

/** Fetches the pictures that a page shows, so that the article keeps them without the network. The rules follow `PagePictures.swift`. */
internal class PagePictures(private val loader: WebLoader, private val fitter: PictureFitter) {
    /** The text names the stored pictures. One that is missing keeps its address there. */
    class Taken(val text: String, val files: List<NamedFile> = emptyList(), private val missing: Int = 0, private val tiny: Int = 0,
                /** Were not asked for, because an article keeps only so many. */
                private val over: Int = 0, private val isFull: Boolean = false) {
        val note get() = when {
            missing > 0 || over > 0 -> listOf(
                if (over == 0) "" else if (isFull) "一篇最多存${LocalLibrary.MOST_FILES}个附件，还有${over}张图片没有存，可以在浏览器里看。" else "图片很多，还有${over}张没有存。可以在右上角的菜单里点「把图片存到手机」接着存。",
                if (missing == 0) "" else "有${missing}张图片没有取到，可以在浏览器里看。").joinToString("")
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
    suspend fun take(source: String, beside: List<LocalLibrary.Entry.Attached>, isNew: Boolean, site: String? = null, article: String? = null,
                     unwanted: Set<String> = emptySet()): Taken {
        if ("![" !in source) return Taken(source)
        var text = SparkText.normalizeLineEndings(source)
        if (isNew) text = apart(text)
        if (article != null) {
            for (ref in references(text).asReversed()) {
                if (!WebAddress.imageAllowed(ref.address, article))
                    text = text.replaceRange(ref.range, "〔图片未保存〕")
            }
        }
        val references = references(text).filter { isNew || it.isAlone }
        val (skipped, addresses) = references.map { it.address }.distinct().partition {
            isNew && unwanted.isNotEmpty() && PictureRemoval.plain(it) in unwanted
        }
        val asked = addresses.take(maxOf(0, minOf(MOST, LocalLibrary.MOST_FILES - beside.size)))
        // A new article waits for its pictures, one that is there does not.
        val found = load(asked, site, if (isNew) 20.seconds else 60.seconds)

        // Fit one at a time. The original dimensions come from the same read as the file type.
        val fitted = asked.associateWith { address -> found[address]?.let { fitter.fit(it) } ?: PictureFitter.Answer.Missing }
        val ads = if (isNew) AdPictures.places(text, article, fitted) { address ->
            fitter.largeQrCodes(found.getValue(address))
        } else emptySet()
        val over = addresses.drop(asked.size).count { it !in ads }
        val names = mutableMapOf<String, String?>()
        for (address in skipped) names[address] = null
        for (address in ads) names[address] = null
        val used = beside.map { it.name.lowercase() }.toMutableSet()
        val files = mutableListOf<NamedFile>()
        var number = 0
        var missing = 0
        var tiny = 0
        var room = minOf(MOST_BYTES, LocalLibrary.MOST_BYTES - beside.sumOf { it.size })
        for (address in asked) {
            if (address in ads) continue
            if (isNew && unwanted.isNotEmpty() && found[address]?.let { fingerprint(it) in unwanted } == true) {
                names[address] = null
                continue
            }
            when (val answer = fitted.getValue(address)) {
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
        if (names.isEmpty()) return Taken(if (isNew) text else source, files, missing, tiny, over, beside.size >= LocalLibrary.MOST_FILES)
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
        return Taken(result.append(text, at, text.length).toString(), files, missing, tiny, over, beside.size + files.size >= LocalLibrary.MOST_FILES)
    }

    private suspend fun load(addresses: List<String>, site: String?, patience: Duration): Map<String, ByteArray> {
        val found = ConcurrentHashMap<String, ByteArray>()
        var loaded = 0L
        withTimeoutOrNull(patience) {
            var rest = addresses
            while (rest.isNotEmpty()) {
                // Each of them may be as large as the limit of one.
                val count = minOf(4L, (MOST_LOADED - loaded) / WebLoader.LIMIT).toInt()
                if (count <= 0) break
                coroutineScope {
                    rest.take(count).map { address ->
                        async {
                            try {
                                loader.load(address, site).also { found[address] = it }.size.toLong()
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

        /**
         * What follows the words of a picture. Its parts are bounded, because a page may open thousands that it never closes.
         * None reaches into the next one, so that each letter is looked at once.
         */
        private val TARGET = Regex("""\]\((?:<(https?:[^<>]{1,4000}+)>|(https?:[^)\s\[]{1,4000}+))(?:\s{1,20}"[^"]{0,1000}")?\)""")
        /** No article shows so many. */
        private const val MOST_REFERENCES = 2000
        private val LINK_END = Regex("""\]\((?:<[^<>]{0,4000}+>|[^)\s\[]{0,4000}+)\)""")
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
