package dev.sparkcloud.spark2.core

import java.util.UUID
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

/**
 * What the library of the person's own Mac and a phone of the same person say to each other. The Mac answers and the phone asks.
 * Nothing here names an account, because both belong to one person. The words are those of `MacShare.swift`.
 */
internal object MacShare {
    const val TASK_CONDITIONS = "task_conditions"
    const val TASK_SUBMIT = "task_submit"
    const val TASK_STATUS = "task_status"
    const val TASK_CANCEL = "task_cancel"
    const val TASK_RETRY = "task_retry"

    /** As large as a file may be on a phone. */
    const val LARGEST = 60L * 1024 * 1024
    /** On a phone that opens to the width of a tablet. */
    const val LARGEST_THERE = 150L * 1024 * 1024
    /** So many states go into one answer. */
    const val BATCH = 200
    /** As much of a file as goes to the Mac at once. */
    const val SENT = 512 * 1024
    /** The Mac takes requests of 3 MB. */
    const val REQUEST = 3 * 1024 * 1024
    /** About as much as goes into one request to the Mac, which takes three megabytes. */
    const val STUDY_BATCH = 1024 * 1024

    /** The Mac takes a field that is left out for a mistake, unless it may be absent there. */
    val format = Json { ignoreUnknownKeys = true; encodeDefaults = true; explicitNulls = false }

    @Serializable class Known(val content: String, val files: String, val isCurrent: Boolean)
    @Serializable class Row(val id: String, val text: String, val state: String, val known: Known? = null)
    @Serializable class Library(val library: String, val name: String, val stamp: String, val items: List<Row>? = null, val gone: List<String>? = null, val downloadOnly: Boolean = false,
                                /** Whether it takes how far somebody read. */ val supportsReading: Boolean = false,
                                val dropped: List<String>? = null)

    /** How far somebody read. [updated] is in Unix milliseconds. The later one counts. */
    @Serializable
    data class Reading(val fraction: Double, val updated: Long) {
        /** [now] is in Unix seconds. A clock may be ahead by five minutes. */
        fun isValid(now: Long) = fraction in 0.0..1.0 && updated > 0 && updated <= now * 1000 + 300_000
    }

    @Serializable class Mark(val key: String, val quote: String, val nth: Int, val count: Int, val note: String)
    /** What a cable brought along with the article. */
    @Serializable class First(val marks: Map<String, String> = emptyMap(), val reflection: String = "", val tags: List<String> = emptyList(), val starred: Boolean = false, val later: Boolean = false)
    @Serializable data class State(val marks: List<Mark> = emptyList(), val reflection: String = "", val tags: List<String> = emptyList(), val starred: Boolean = false, val later: Boolean = false, val first: First? = null,
                                   val reading: Reading? = null)
    @Serializable class One(val token: String, val state: State)
    @Serializable class States(val items: Map<String, One>)

    @Serializable class File(val name: String, val digest: String, val size: Long)
    /** A file that stays on the Mac, because it is too large for the phone. */
    @Serializable class Left(val name: String, val size: Long)
    @Serializable
    class Article(val id: String, val text: String, val title: String, val category: String = "", val source: String = "", val summary: String = "", val body: String,
                  val files: List<File> = emptyList(), val left: List<Left> = emptyList(), val created: Long, val updated: Long,
                  val published: Long? = null, val seconds: Int? = null, val number: Int? = null, val link: String? = null, val author: String? = null,
                  val track: String? = null, val role: String? = null, val writer: String? = null) {
        val known get() = Known(LocalLibrary.digest(title, body), LocalLibrary.fileDigest(files.map { it.name to it.digest }), true)
    }

    /** A text that is new or was changed on the phone, or an article that was thrown away there. The same [request] is carried out only once. */
    @Serializable
    class Change(val id: String, val request: String, /** The token of the text that was changed. Empty for an article that the Mac does not have. */ val base: String,
                 val isTrash: Boolean = false, val title: String = "", val body: String = "", val category: String = "", val source: String = "",
                 val link: String? = null, val author: String? = null, val published: Long? = null, val created: Long? = null, val seconds: Int? = null,
                 val summary: String? = null, val files: List<File> = emptyList(),
                 val video: String? = null, val audio: String? = null)

    /** [outcome] is `written`, `copied` (the Mac kept its text and ours beside it), `asked` (too much thrown away at once) or `passed`. */
    @Serializable class Done(val outcome: String, val same: String? = null, val covers: Boolean? = null)

    @Serializable class NewMark(val id: String, val quote: String, val before: String, val after: String, val note: String) {
        /** What the Mac calls it from then on. */
        val key get() = "m:phone-" + id.uppercase()
    }
    @Serializable class Words(val old: String, val new: String)

    /** What was done with an article on the phone since both sides last agreed. */
    @Serializable
    data class Note(val id: String, val request: String = "", val added: List<NewMark> = emptyList(), val notes: Map<String, Words> = emptyMap(), val removed: List<String> = emptyList(),
                    val reflection: Words? = null, val tagged: List<String> = emptyList(), val untagged: List<String> = emptyList(), val starred: Boolean? = null, val later: Boolean? = null) {
        val isEmpty get() = added.isEmpty() && notes.isEmpty() && removed.isEmpty() && reflection == null && tagged.isEmpty() && untagged.isEmpty() && starred == null && later == null
    }
    /** [missed] names what found no place on the Mac: the keys of marks, or `reflection` and `tags`. */
    @Serializable class Noted(val missed: List<String> = emptyList())

    @Serializable class Study(/** The name of its folder on the Mac. */ val id: String, /** `ResearchLog.mark` of each line, by the id of the commit. */ val lines: Map<String, String>, val texts: List<String>)
    @Serializable class Studies(val projects: List<Study>)
    /** Lines of one project, or one of its texts. */
    @Serializable class StudyPart(val lines: List<String> = emptyList(), /** Base64. */ val text: String? = null)

    /** One subscription, as both sides need it to begin. The first of its addresses is the one to ask. */
    @Serializable data class Feed(val addresses: List<String>, val title: String, val kind: String, val group: String, val skipsShorts: Boolean,
        /** Only the Mac says this, and only of a source of 「信息」: it is not checked on its own there. A device follows when this changes. */
        val manual: Boolean? = null,
        val shortsChosen: Boolean? = null) {
        val shorts: Boolean? get() = when (shortsChosen) {
            true -> skipsShorts
            false -> null
            null -> if (skipsShorts && kind != "播客") true else null
        }
    }
    /** What the phone did with its subscriptions. With nothing in it, it only asks for the list. [remove] has the addresses of each one that a person left here. */
    @Serializable data class FeedChange(val add: List<Feed> = emptyList(), val remove: List<List<String>> = emptyList(), val shorts: List<Shorts>? = null) {
        @Serializable data class Shorts(val addresses: List<String>, val skips: Boolean)
    }
    /** The subscriptions of the Mac after that. One that is missing was only left there when [gone] names it. [secret] and [unreadable] stay on the Mac. */
    @Serializable class Feeds(val feeds: List<Feed>, val gone: List<String>, val secret: Int = 0, val unreadable: Int = 0)
}

/**
 * The words of an article as a screen shows them, to say where a mark stands without counting paragraphs. A picture more or less in the
 * text does not move them.
 */
internal class MarkedText(body: String, title: String) {
    val passages = Passage.all(ArticleBlock.parse(body, title))
    val texts = passages.map { ArticleText.plain(it.source).points() }

    class Place(val passage: Int, val start: Int)

    fun places(quote: String): List<Place> {
        val words = quote.points()
        val seal = PassageSeal.of(words)
        if (seal.length <= 0) return emptyList()
        return texts.indices.flatMap { at -> seal.places(texts[at]).map { Place(at, it) } }
    }

    /** Null when the words are gone, or when nobody can tell which of several places is meant. */
    fun highlight(mark: MacShare.Mark, at: Long): Highlight? {
        val places = places(mark.quote)
        // With more or fewer of these words than on the Mac nobody can say which ones are meant.
        if (places.size != mark.count) return null
        val place = places.getOrNull(mark.nth) ?: return null
        val passage = passages[place.passage]
        return Highlight(UUID.randomUUID().toString(), ReadingSection.BODY, passage.paragraph, passage.leaf, place.start,
                         PassageSeal.of(mark.quote.points()), mark.quote, mark.note, at, at)
    }
}
