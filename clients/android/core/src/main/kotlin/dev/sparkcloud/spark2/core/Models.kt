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
                        val library: Lists? = null) {
    /** What the lists of this service can do beyond showing everything. */
    @Serializable
    data class Lists(val version: Int = 1, val labels: Boolean = false, val filters: Boolean = false, val lists: Boolean = false, val brief: Boolean = false)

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
) {
    /** An article and an episode may carry the same id. */
    data class Key(val kind: ResourceKind, val id: String) {
        internal val name get() = kind.key + "/" + id

        internal companion object {
            fun of(name: String): Key? {
                val kind = ResourceKind.entries.firstOrNull { it.key == name.substringBefore('/', "") } ?: return null
                return Key(kind, name.substringAfter('/'))
            }
        }
    }

    val categoryTitle get() = category.orEmpty().ifEmpty { "未分类" }

    val key get() = Key(kind, id)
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
)

@Serializable
internal class DocumentContent(val id: String, val rev: Int, val archived: Boolean, val attachments: List<Attachment>? = null) {
    @Serializable
    class Attachment(val name: String, val data: String, val sha256: String)
}
