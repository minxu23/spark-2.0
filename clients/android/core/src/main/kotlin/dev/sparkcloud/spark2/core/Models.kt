package dev.sparkcloud.spark2.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

@Serializable
enum class ResourceKind(val title: String) {
    @SerialName("doc") DOC("文章"),
    @SerialName("job") JOB("节目");

    val key get() = name.lowercase(java.util.Locale.ROOT)
}

@Serializable
enum class ReadingSection {
    @SerialName("summary") SUMMARY,
    @SerialName("body") BODY,
}

/** A phone's own view of its pairing. Until `ALLOWED`, the credential opens nothing. */
@Serializable
data class PairingStatus(val id: String, val state: State, val digits: String? = null, val expires: Long, val service: String) {
    @Serializable
    enum class State {
        @SerialName("waiting") WAITING,
        @SerialName("allowed") ALLOWED,
        @SerialName("denied") DENIED,
    }
}

@Serializable
data class Capabilities(val version: Int, val workspace: String, val service: String, val member: String, val role: String, val paired: Boolean,
                        val library: Lists? = null, val continuity: Continuity = Continuity(), val reports: Reports = Reports(),
                        /** The public directory and the square of a Cloud. Older ones refuse phones. */ val publicSources: Boolean = false, val publicMarks: Boolean = false,
                        val publicationHistory: Boolean = false, val publicationPictures: Boolean = false, val publicationLayout: Boolean = false,
                        val investment: Investment = Investment(), val reading: Boolean = false, val readingEarlier: Boolean = false,
                        val taskExecution: Boolean = false, val episodeTerms: EpisodeTerms? = null,
                        val episode: Boolean = false, val articleEdition: Boolean? = null, val deletionState: String? = null) {
    /** What the lists of this service can do beyond showing everything. */
    @Serializable
    data class Lists(val version: Int = 1, val labels: Boolean = false, val filters: Boolean = false, val lists: Boolean = false, val brief: Boolean = false, val related: Boolean = false,
                     /** It says when this device came last, and how large an article is. */ val visits: Boolean = false, val sizes: Boolean = false)

    /** What the service keeps of the reading of one person. An older service names none of it. */
    @Serializable
    data class Continuity(val version: Int = 0, val recent: Boolean = false, val personal: Boolean = false, val exactMarks: Boolean = false, val review: Boolean = false) {
        val hasRecent get() = version == 1 && recent
        val hasPersonal get() = version == 1 && personal
        val hasExactMarks get() = version == 1 && exactMarks
    }

    @Serializable
    data class Reports(val version: Int = 0)

    /** Research projects. Older services refuse them to phones and do not name [phone]. */
    @Serializable
    data class Investment(val phone: Boolean = false, /** It takes projects of a phone with the texts they quote. */ val upload: Boolean = false)

    val mayWrite get() = role == "owner" || role == "member"

    val roleTitle
        get() = when (role) {
            "owner" -> "所有者"
            "member" -> "成员"
            "guest" -> "访客"
            else -> role
        }
}

@Serializable
data class ShelfItem(
    val kind: ResourceKind, val id: String, val title: String, val rev: Int, val updated: Long,
    // An older service sends none of these.
    val category: String? = null, val source: String? = null, val summary: String? = null,
    val read: Boolean? = null, val starred: Boolean? = null, val later: Boolean? = null, val notes: Int? = null,
    val author: String? = null, /** Unix seconds. */ val published: Long? = null, val link: String? = null,
    val owner: String? = null, /** Other people can read it. */ val shared: Boolean? = null,
    /** The version of what this person keeps about it. */ val personal: Int? = null,
    /** The revision that brought the present text. Sharing raises only [rev]. */ val textRev: Int? = null,
    /** Set in the lists of this phone, for what only the connected service has. */ val away: Away? = null,
    /** Of a talk at a meeting: its track, and its place in the agenda. Older services leave them out. */ val track: String? = null, val number: Int? = null,
    /** About how many bytes it takes to keep it, without any audio. Older services do not say. */ val size: Long? = null,
    val pdfName: String? = null,
    @kotlinx.serialization.Transient val singleEpisode: Boolean = false,
    @kotlinx.serialization.Transient val studyPlaylist: Boolean = false,
    val overview: Boolean? = null,
) {
    enum class Away {
        /** The person's own article, whose text is not on this phone yet. */
        OWN,
        /** A report of the service, which stays there. */
        REPORT,
        /** Somebody else shared it. */
        SHARED,
        /** It is on this phone too, but the service has the later text. */
        VERSION,
    }

    /** An article and an episode may carry the same id. So may an article of this phone and one of the service, which has [isAway]. */
    data class Key(val kind: ResourceKind, val id: String, val isAway: Boolean = false) {
        internal val name get() = kind.key + "/" + id
        /** As the service itself names it. */
        internal val there get() = if (isAway) copy(isAway = false) else this

        internal companion object {
            fun of(name: String): Key? {
                val kind = ResourceKind.entries.firstOrNull { it.key == name.substringBefore('/', "") } ?: return null
                return Key(kind, name.substringAfter('/'))
            }
        }
    }

    val categoryTitle get() = category.orEmpty().ifEmpty { "未分类" }

    val key get() = Key(kind, id, away != null)

    /** The first words, without the signs of headings that a service leaves in them. */
    val lead get() = summary.orEmpty().replace(HEADING, "")

    private companion object { val HEADING = Regex("(?<=^|\\s)#{1,6}\\s+") }

    internal operator fun get(flag: ReadingFlag) = when (flag) { ReadingFlag.READ -> read; ReadingFlag.STARRED -> starred; ReadingFlag.LATER -> later }
}

@Serializable
data class ShelfPage(val items: List<ShelfItem>, val next: String? = null, /** Where the words of a search stand. */ val hits: List<ShelfHit> = emptyList(),
                     /** The search found more than it shows. */ val isCut: Boolean = false)

@Serializable
data class ReaderDocument(
    val kind: ResourceKind,
    val id: String,
    val title: String,
    val rev: Int,
    val updated: Long,
    val body: String,
    val summary: String,
    val section: ReadingSection,
    val paragraph: Int,
    // Only the library of this phone knows these apart from the text.
    val author: String? = null,
    val published: Long? = null,
    val seconds: Int? = null,
    /** Notes on whole paragraphs. */
    val marks: List<ReadingMark> = emptyList(),
    /** Counts the changes of the place and of these notes. */
    val version: Int = 0,
    val owner: String? = null,
    val shared: Boolean? = null,
    /** The YouTube video of an episode, or else its page. */ val video: String? = null, val page: String? = null,
)

@Serializable
data class ReadingMark(val section: ReadingSection, val paragraph: Int, val note: String)

@Serializable
internal class DocumentContent(val id: String, val rev: Int, val archived: Boolean, val attachments: List<Attachment>? = null, val title: String = "", val body: String? = null,
                               val owner: String? = null, val shared: Boolean? = null) {
    @Serializable
    class Attachment(val name: String, val data: String, val sha256: String)
}

/** What another client may have changed: choices, places, a remark and exact marks. */
@Serializable
internal class PersonalState(val version: Int, val fields: Fields = Fields(), /** The revision that the places of the marks belong to. */ val rev: Int? = null,
                             /** Another value after every restore of the service from a backup. */ val restored: String? = null) {
    @Serializable
    class Fields(val read: Boolean? = null, val starred: Boolean? = null, val later: Boolean? = null, val remark: String? = null, val tags: List<String> = emptyList(),
                 val positions: Map<String, Position> = emptyMap(), @SerialName("marksByID") val marks: Map<String, ExactMark> = emptyMap())
}

@Serializable
internal data class Position(val section: ReadingSection? = null, val paragraph: Int? = null, val page: Int? = null)

/** A mark on exact words. Positions count the characters of the Markdown paragraph, not of what a screen shows. */
@Serializable
internal data class ExactMark(val section: ReadingSection, val state: State, val paragraph: Int? = null, val start: Int? = null, val end: Int? = null,
                              /** Missing when another member took the words out of the article. */ val quote: String? = null,
                              val note: String, val updatedAt: Long? = null) {
    @Serializable
    enum class State { @SerialName("current") CURRENT, @SerialName("moved") MOVED, @SerialName("changed") CHANGED }

    val isPlaced get() = state != State.CHANGED && paragraph != null && start != null && end != null && start in 0 until end
}

/** The last article that a device of this person had open. */
@Serializable
internal class Activity(val target: Target, /** Unix seconds. */ val confirmedAt: Long) {
    @Serializable
    class Target(val kind: String, val id: String? = null)
}
