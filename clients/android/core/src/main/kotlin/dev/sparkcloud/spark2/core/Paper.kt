package dev.sparkcloud.spark2.core

import java.io.Closeable
import java.io.IOException
import java.text.Normalizer
import java.util.concurrent.atomic.AtomicInteger
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/** The pages of an open PDF. */
interface PdfPages : Closeable {
    val count: Int
    /** The title that the file gives itself. */
    val title: String
    fun words(page: Int): String
}

/** What papers and a few sites need beyond the reader of web pages. The app knows how, and a test answers with made pages. */
interface SiteTools {
    class Look(val values: List<String>, /** Where the page lay in the end. */ val address: String)

    /** Loads a file without cookies. With [onlyStart] the first 1024 bytes are enough. Fails as [WebLoader] does, or with [PageReader.Offline]. */
    suspend fun load(address: String, limit: Long = WebLoader.LIMIT, onlyStart: Boolean = false): ByteArray

    /** Opens a page of one of these sites as the browser of this device and runs [script] in it. */
    suspend fun look(address: String, hosts: List<String>, script: String): Look

    /** Null for a file that is damaged or locked. Waits, so it is called from a thread of its own. */
    fun open(pdf: ByteArray): PdfPages?

    object None : SiteTools {
        override suspend fun load(address: String, limit: Long, onlyStart: Boolean): ByteArray = throw PageReader.Offline()
        override suspend fun look(address: String, hosts: List<String>, script: String): Look = throw PageReader.Offline()
        override fun open(pdf: ByteArray): PdfPages? = null
    }
}

/**
 * Papers: what arXiv says about one, and the words of a PDF. The rules are those of `Paper.swift`.
 * Everything is read on this phone, one request after the other.
 */
internal object Paper {
    const val CATEGORY = "论文"
    /** Longer ones are not opened. */
    const val MOST_BYTES = 50 * 1024 * 1024
    private const val MOST_PAGES = 1000
    private const val MOST_LETTERS = 3_000_000
    /** A page of the web with less than that is no paper, so its PDF is read. */
    private const val LEAST = 2000
    /** So much of a paper goes to a model. */
    const val MOST = 400_000
    /** A service would take the file as well. */
    private const val MOST_KEPT = 8 * 1024 * 1024
    /** Nothing can stop the reader inside of a page, and a page can be made so that it takes hours. */
    private val LONGEST = 120.seconds

    const val SCANNED = "这份 PDF 是扫描版，取不出文字。"
    const val LOCKED = "这个 PDF 打不开，可能已损坏或设了密码。"
    const val TOO_LARGE = "PDF 超过 50 MB，没有读取。"
    const val TOO_SLOW = "这份 PDF 太复杂，两分钟内没有读完。"
    const val TOO_LONG = "PDF 超过 1000 页，没有读取。"

    // Addresses

    private val PLACE = Regex("""/(?:abs|pdf|html)/(\d{4}\.\d{4,5}|[a-z][a-z-]*(?:\.[A-Z]{2})?/\d{7})(?:v\d+)?(?:\.pdf)?/?""")

    /** The number of a paper on arXiv, without its version. Mirrors are ordinary pages. */
    fun arxiv(url: HttpUrl): String? =
        if (url.host !in listOf("arxiv.org", "www.arxiv.org", "export.arxiv.org")) null else PLACE.matchEntire(url.encodedPath)?.groupValues?.get(1)

    fun isPdf(url: HttpUrl) = url.encodedPath.endsWith(".pdf", ignoreCase = true)
    fun isPdf(data: ByteArray) = data.size >= 5 && String(data, 0, 5, Charsets.ISO_8859_1) == "%PDF-"

    // arXiv

    data class Meta(val title: String, val authors: List<String> = emptyList(), val day: String = "", val summary: String = "") {
        val facts get() = ArticleFacts(line(authors), ArticleFacts.moment(day))
    }

    /** 「A、B、C、D、E 等 N 人」, or fewer of them where the names are long. */
    fun line(authors: List<String>): String? {
        val names = authors.mapNotNull(ArticleFacts::name)
        return (minOf(5, names.size) downTo 1).firstNotNullOfOrNull { count ->
            ArticleFacts.name(names.take(count).joinToString("、") + if (count < names.size) " 等 ${names.size} 人" else "")
        }
    }

    private val SPACE = Regex("\\s+")
    private fun squash(text: String) = text.trim().replace(SPACE, " ")

    /** The answer of export.arxiv.org. Null when it names no paper. */
    fun metaOfFeed(data: ByteArray): Meta? {
        val found = mutableMapOf<String, StringBuilder>()
        val authors = mutableListOf<StringBuilder>()
        val path = mutableListOf<String>()
        var isDone = false
        // Reads the first entry. What stands in the names of the marks before the colon is left out.
        val isWhole = XmlText.read(XmlText.decoded(data) ?: return null, object : XmlText.Reader {
            override fun start(name: String, attributes: Map<String, String>) {
                path += name.substringAfter(':')
                if (!isDone && path == listOf("feed", "entry", "author", "name")) authors += StringBuilder()
            }

            override fun text(words: String) {
                if (isDone || path.take(2) != listOf("feed", "entry")) return
                if (path.size == 3) found.getOrPut(path[2], ::StringBuilder).append(words)
                else if (path.size == 4 && path[2] == "author" && path[3] == "name") authors.last().append(words)
            }

            override fun end(name: String) {
                if (path.size == 2 && path[1] == "entry") isDone = true
                path.removeAt(path.lastIndex)
            }
        })
        fun value(name: String) = squash(found[name]?.toString().orEmpty())
        if (!isWhole || "/api/errors" in value("id") || value("title").isEmpty()) return null
        return Meta(value("title"), authors.map { squash(it.toString()) }.filter { it.isNotEmpty() }, value("published").take(10), value("summary"))
    }

    private val META = Regex("""<meta\s([^<>]{0,20000})>""", RegexOption.IGNORE_CASE)

    /** The page of the paper says the same, for when the interface does not answer. */
    fun metaOfPage(html: String): Meta? {
        val found = mutableMapOf<String, MutableList<String>>()
        for (match in META.findAll(html.take(500_000))) {
            val name = FeedText.attribute("name", match.groupValues[1])?.lowercase()?.takeIf { it.startsWith("citation_") } ?: continue
            found.getOrPut(name, ::mutableListOf) += squash(FeedText.attribute("content", match.groupValues[1]) ?: continue)
        }
        fun value(name: String) = found["citation_$name"]?.first().orEmpty()
        if (value("title").isEmpty()) return null
        val authors = found["citation_author"].orEmpty().map { name -> name.split(',').map { it.trim() }.let { if (it.size == 2) it[1] + " " + it[0] else name } }
        return Meta(value("title"), authors, value("date").replace('/', '-'), value("abstract"))
    }

    // Reading

    /** Null when the address names no paper. [reader] reads the page that newer papers have on the web. */
    suspend fun read(address: String, tools: SiteTools, reader: PageReader): PageReader.Page? {
        val url = address.toHttpUrlOrNull() ?: return null
        arxiv(url)?.let { return onArxiv(it, tools, reader) }
        return if (isPdf(url)) page(file(address, tools), url, tools) else null
    }

    /** What lies at an address that turned out to hold a PDF. */
    private suspend fun page(data: ByteArray, url: HttpUrl, tools: SiteTools): PageReader.Page {
        val words = words(data, tools)
        val title = words.title.ifEmpty { titleOfFile(url.pathSegments.lastOrNull { it.isNotEmpty() } ?: url.host) }
        return PageReader.Page(title, words.text + unkept(data), stamped(words, tools), CATEGORY, kept(data, title))
    }

    /** For a page that is no text of the web: the PDF that lies there without saying so in its address. */
    suspend fun hidden(address: String, tools: SiteTools): PageReader.Page? {
        val start = try { tools.load(address, onlyStart = true) } catch (_: IOException) { return null }
        return if (isPdf(start)) page(file(address, tools), address.toHttpUrlOrNull() ?: return null, tools) else null
    }

    /** The words of a PDF that the person collected. */
    suspend fun page(data: ByteArray, name: String, tools: SiteTools): PageReader.Page {
        val words = words(data, tools)
        return PageReader.Page(words.title.ifEmpty { titleOfFile(name) }, words.text, stamped(words, tools), CATEGORY)
    }

    /** The date and the authors of a PDF that carries the stamp of arXiv. */
    private suspend fun stamped(words: Words, tools: SiteTools) = words.stamp?.let { meta(it, tools) }?.facts ?: ArticleFacts()

    private suspend fun file(address: String, tools: SiteTools): ByteArray = try { tools.load(address, MOST_BYTES.toLong()) } catch (refused: WebLoader.Refused) {
        // It may be there later.
        if (refused.status in listOf(408, 429) || refused.status >= 500) throw PageReader.Busy("网站暂时没有给出 PDF（${refused.status}），过一会儿再试。")
        throw PageReader.Refused("PDF 没有打开（${refused.status}）。")
    } catch (_: WebLoader.TooLarge) { throw PageReader.Refused(TOO_LARGE) }
    // A small phone may not have room for all of it at once.
    catch (_: OutOfMemoryError) { throw PageReader.Refused(TOO_MUCH) }

    /** Null when neither the interface nor the page of the paper answers. */
    private suspend fun meta(id: String, tools: SiteTools): Meta? {
        suspend fun ask(address: String) = try { tools.load(address) } catch (_: IOException) { null }
        return ask("https://export.arxiv.org/api/query?id_list=$id")?.let(::metaOfFeed) ?: ask("https://arxiv.org/abs/$id")?.let { metaOfPage(String(it)) }
    }

    private suspend fun onArxiv(id: String, tools: SiteTools, reader: PageReader): PageReader.Page {
        val meta = meta(id, tools)
        var title = meta?.title.orEmpty()
        // Papers of the last years also have a web page, which keeps headings, formulas and pictures.
        var text = try { spaced(withoutTitle(reader.read("https://arxiv.org/html/$id").text, title)) } catch (_: IOException) { "" } catch (_: PageReader.Refused) { "" }
        var problem: Exception? = null
        val data = try { file("https://arxiv.org/pdf/$id", tools) } catch (failed: IOException) { problem = failed; null } catch (failed: PageReader.Refused) { problem = failed; null }
        if (text.count { !it.isWhitespace() } < LEAST) {
            text = ""
            if (data != null) try {
                val words = words(data, tools)
                text = words.text
                if (title.isEmpty()) title = words.title
            } catch (failed: PageReader.Refused) { problem = failed }
        }
        if (text.isEmpty()) {
            // Without a network it is read later. The abstract is only better than nothing.
            if (problem is IOException) throw problem
            if (meta == null || meta.summary.isEmpty()) throw problem ?: PageReader.Refused("没有取到这篇论文的正文。")
            text = "> 正文没有取到，只存了 arXiv 上的摘要。\n\n" + SitePages.words(meta.summary)
        }
        title = title.ifEmpty { "arXiv $id" }
        return PageReader.Page(title, text + data?.let(::unkept).orEmpty(), meta?.facts ?: ArticleFacts(), CATEGORY, data?.let { kept(it, title) }.orEmpty())
    }

    /** The file itself stays beside its text when a service would take it as well. */
    private fun kept(data: ByteArray, title: String) =
        if (isPdf(data) && data.size <= MOST_KEPT) listOf(NamedFile(LocalLibrary.safeNames(listOf(title.firstPoints(80) + ".pdf")).first(), data)) else emptyList()

    /** Says at the end of the text why there is no file. */
    private fun unkept(data: ByteArray) = if (isPdf(data) && data.size > MOST_KEPT) "\n\n> PDF 超过 8 MB，没有存为附件。" else ""

    // PDF

    class Words(val title: String, val text: String, val stamp: String?)

    /** Threads that read a file, also those that nobody waits for any more. */
    private val threads = AtomicInteger()

    /** What takes too long goes on alone until its page ends, and the others need not wait for it. */
    suspend fun words(data: ByteArray, tools: SiteTools, within: Duration = LONGEST): Words {
        if (threads.incrementAndGet() > 3) {
            threads.decrementAndGet()
            throw PageReader.Refused("有几份 PDF 太复杂，还没有停下。请重新打开 Spark 再试。")
        }
        val answer = CompletableDeferred<Result<Words>>()
        // Not one of the few threads that all other work shares, because the reader may never come back from a page.
        Thread(null, {
            answer.complete(try { Result.success(read(data, tools) { answer.isCompleted }) } catch (refused: PageReader.Refused) { Result.failure(refused) }
                catch (_: Exception) { Result.failure(PageReader.Refused(LOCKED)) }
                // A page can be made so that it needs more than this phone has.
                catch (_: OutOfMemoryError) { Result.failure(PageReader.Refused(TOO_MUCH)) } catch (_: StackOverflowError) { Result.failure(PageReader.Refused(TOO_MUCH)) })
            threads.decrementAndGet()
        }, "pdf", 8L shl 20).start()
        try {
            return withContext(Dispatchers.Default) {
                // In small steps, because the time goes on while the system holds Spark still.
                repeat(120) { withTimeoutOrNull(within / 120) { answer.await() }?.let { return@withContext it.getOrThrow() } }
                throw PageReader.Refused(TOO_SLOW)
            }
        } finally { answer.cancel() }
    }

    private const val TOO_MUCH = "这份 PDF 太复杂，这台设备读不了。"

    private fun read(data: ByteArray, tools: SiteTools, isOver: () -> Boolean): Words {
        if (data.size > MOST_BYTES) throw PageReader.Refused(TOO_LARGE)
        return (if (isPdf(data)) tools.open(data) else null)?.use { file ->
            if (file.count == 0) throw PageReader.Refused(LOCKED)
            if (file.count > MOST_PAGES) throw PageReader.Refused(TOO_LONG)
            var size = 0
            val pages = List(file.count) { number ->
                if (isOver()) throw PageReader.Refused(TOO_SLOW)
                letters(SparkText.normalizeLineEndings(file.words(number))).trim().also { size += it.length; if (size > MOST_LETTERS) throw PageReader.Refused("这份 PDF 的文字太多，没有收下。") }
            }
            if (pages.sumOf { page -> page.count { !it.isWhitespace() } } < 20 * pages.size) throw PageReader.Refused(SCANNED)
            Words(squash(file.title), SitePages.words(paragraphs(clean(pages))), stamp(pages.first()))
        } ?: throw PageReader.Refused(LOCKED)
    }

    // The parts of Chinese signs that have a place of their own in Unicode and look like a whole one.
    private const val PARTS = "⺠⻄⻅⻆⻉⻋⻓⻔⻘⻙⻚⻛⻜⻝⻢⻣⻤⻥⻦⻧⻨⻩⻬⻮⻰"
    private const val WHOLE = "民西见角贝车长门青韦页风飞食马骨鬼鱼鸟卤麦黄齐齿龙"

    /** Some files name these parts where they mean the sign, and then nobody finds the word. */
    fun letters(text: String): String = if (text.none { it in '\u2E80'..'\u2FDF' }) text else buildString(text.length) {
        for (letter in text) append(when (letter) {
            in PARTS -> WHOLE[PARTS.indexOf(letter)]
            in '\u2E80'..'\u2FDF' -> Normalizer.normalize(letter.toString(), Normalizer.Form.NFKC)
            else -> letter
        })
    }

    fun titleOfFile(name: String) = squash((if (name.endsWith(".pdf", ignoreCase = true)) name.dropLast(4) else name).replace('_', ' ').replace('-', ' '))

    private val NUMBERED = Regex("""(?m)^(#{1,6} (?:[A-Z]|\d{1,2})(?:\.\d{1,2}){0,3})(?=[A-Z][a-z])""")
    /** The web pages of arXiv run the number of a section into its name. */
    fun spaced(text: String) = text.replace(NUMBERED, "$1 ")

    private val HEADING = Regex("""(?m)^#{1,6}[ \t]+([^\n]+)\n*""")
    /** Takes the first heading away when it is the title once more. */
    private fun withoutTitle(text: String, title: String): String {
        val heading = HEADING.find(text) ?: return text
        return if (title.isEmpty() || !squash(heading.groupValues[1]).equals(squash(title), ignoreCase = true)) text else text.removeRange(heading.range)
    }

    private const val REFERENCES = """(?:(?:[0-9]{1,2}|[ivx]{1,5})[.)]?\s+)?(?:references|bibliography|参考文献)"""
    private val REFERENCES_LINE = Regex(REFERENCES)
    private val REFERENCES_HEADING = Regex("#{1,6} $REFERENCES")
    private val PAGE_NUMBER = Regex("""[-–—]\s*[0-9]{1,4}\s*[-–—]|[0-9]{1,4}|[0-9]{1,4}\s*/\s*[0-9]{1,4}|page\s*[0-9]{1,4}(?:\s*of\s*[0-9]{1,4})?""")
    private val BEFORE = Regex("""([0-9]{1,4})(\D.*)""")
    private val BEHIND = Regex("""(.*\D)([0-9]{1,4})""")

    /** The number of a page may stand at either end of such a line. It moves on with the pages, as the numbers of a table do not. */
    private fun key(line: String, page: Int): String {
        // 「Question 3」 on the third page is a heading.
        val words = line.split(' ').filter { it.toIntOrNull() == null }
        if (words.size <= 1 && words.none { it.length >= 4 && it.all { char -> char >= '\u0080' } }) return line
        BEFORE.matchEntire(line)?.let { return "${it.groupValues[1].toInt() - page}<${it.groupValues[2]}" }
        BEHIND.matchEntire(line)?.let { return "${it.groupValues[1]}>${it.groupValues[2].toInt() - page}" }
        return line
    }

    /**
     * Takes away the lines that stand at the top and at the bottom of most pages, and the numbers of the pages.
     * The line above the references becomes a heading.
     */
    fun clean(pages: List<String>): List<String> {
        val split = pages.map { page -> page.split('\n').map { it.trim() } }
        val edges = split.map { lines -> lines.indices.filter { lines[it].isNotEmpty() }.let { (it.take(2) + it.takeLast(2)).toSet() } }
        // Some lines stay the same with their number.
        fun keys(line: String, page: Int) = squash(line).lowercase().let { setOf(key(it, page), it) }
        // Left and right pages often have different ones, and the first page has none.
        val counts = List(3) { mutableMapOf<String, Int>() }
        if (pages.size >= 3) split.forEachIndexed { page, lines ->
            edges[page].map { lines[it] }.filter { it.length <= 120 }.flatMap { keys(it, page) }.toSet().forEach { key -> for (side in listOf(page % 2, 2)) counts[side].merge(key, 1, Int::plus) }
        }
        val sides = listOf((pages.size + 1) / 2, pages.size / 2, pages.size)
        fun isRunning(line: String, page: Int) = keys(line, page).any { key -> listOf(page % 2, 2).any { side -> (counts[side][key] ?: 0) >= maxOf(3, (sides[side] + 1) / 2) } }
        return split.mapIndexed { page, lines ->
            lines.flatMapIndexed { index, line ->
                when {
                    line.isEmpty() || line.length > 120 -> listOf(line)
                    index in edges[page] && (isRunning(line, page) || PAGE_NUMBER.matches(line.lowercase())) -> emptyList()
                    REFERENCES_LINE.matches(line.lowercase()) -> listOf("", "## $line", "")
                    else -> listOf(line)
                }
            }.joinToString("\n")
        }
    }

    private fun isHan(char: Char) = char in '\u4E00'..'\u9FFF' || char in '\u3000'..'\u303F' || char in '\uFF00'..'\uFFEF'

    /** Puts the broken lines of a PDF together. A short line that ends a sentence ends the paragraph. */
    fun paragraphs(pages: List<String>): String {
        val found = mutableListOf<String>()
        for (page in pages) {
            val lines = page.split('\n').map { it.trim() }
            val width = lines.maxOf { it.length }
            val part = StringBuilder()
            fun flush() {
                if (part.isNotEmpty()) found += part.toString()
                part.clear()
            }
            for (line in lines) {
                if (line.isEmpty()) { flush(); continue }
                if (part.length >= 2 && part.last() == '-' && part[part.length - 2].isLetter() && line.first().isLowerCase()) part.setLength(part.length - 1)
                else if (part.isNotEmpty() && !(isHan(part.last()) && isHan(line.first()))) part.append(' ')
                part.append(line)
                if (line.last() in ".!?。！？:：" && line.length < 0.8 * width) flush()
            }
            flush()
        }
        return found.joinToString("\n\n")
    }

    /** The text up to its references, which say nothing to a model. A heading in the first fifth of the text is another one. */
    fun beforeReferences(text: String): String {
        var place = 0
        for (line in text.split('\n')) {
            if (line.startsWith("#") && line.length <= 130 && REFERENCES_HEADING.matches(line.trim().lowercase())) {
                val head = text.substring(0, place).trim()
                if (head.isNotEmpty() && head.length * 5L >= text.length) return head
            }
            place += line.length + 1
        }
        return text
    }

    private val STAMP = Regex("""arXiv\s{0,3}:\s{0,3}(?:(\d{4}\.\d{4,5})(?:v\d+)?\s{0,9}\[[A-Za-z][A-Za-z.\-]{0,20}]|([a-z][a-z-]{0,20}(?:\.[A-Z]{2})?/\d{7})(?:v\d+)?(?:\s{0,9}\[[A-Za-z][A-Za-z.\-]{0,20}])?)\s{0,9}\d{1,2}\s{1,3}[A-Z][a-z]{2}\s{1,3}\d{4}""")

    /** The number that arXiv prints beside the first page. A number in the text belongs to another paper. */
    fun stamp(page: String): String? = STAMP.find(page.take(20_000))?.let { it.groupValues[1].ifEmpty { it.groupValues[2] } }
}
