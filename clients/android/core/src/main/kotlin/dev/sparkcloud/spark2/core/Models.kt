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
data class Capabilities(val version: Int, val workspace: String, val service: String, val member: String, val role: String, val paired: Boolean) {
    val roleTitle
        get() = when (role) {
            "owner" -> "所有者"
            "member" -> "成员"
            "guest" -> "访客"
            else -> role
        }
}

@Serializable
data class ShelfItem(val kind: ResourceKind, val id: String, val title: String, val rev: Int, val updated: Long) {
    /** An article and an episode may carry the same id. */
    data class Key(val kind: ResourceKind, val id: String)

    val key get() = Key(kind, id)
}

@Serializable
data class ShelfPage(val items: List<ShelfItem>, val next: String? = null)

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
)

@Serializable
internal class DocumentContent(val id: String, val rev: Int, val archived: Boolean, val attachments: List<Attachment>? = null) {
    @Serializable
    class Attachment(val name: String, val data: String, val sha256: String)
}
