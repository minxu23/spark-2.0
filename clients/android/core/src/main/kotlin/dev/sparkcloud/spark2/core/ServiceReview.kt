package dev.sparkcloud.spark2.core

import kotlinx.serialization.Serializable

@Serializable
data class SourceLink(val kind: ResourceKind? = null, val id: String? = null, val title: String? = null,
                      val rev: Int? = null, val section: ReadingSection? = null, val paragraph: Int? = null,
                      val quote: String? = null, val state: String = "current") {
    val readable get() = !id.isNullOrBlank() && kind != null && state in setOf("current", "moved", "changed")
}

@Serializable
data class ReportHistory(val id: String, val rev: Int, val sources: List<SourceLink>, val next: Int? = null, val previous: String? = null)

@Serializable
data class ServiceReview(val version: Int, val sources: List<SourceLink>, val content: Content) {
    @Serializable data class Content(val title: String, val messages: List<Message>)
    @Serializable data class Message(val role: String, val text: String, val sourceIndices: List<Int>)
}

@Serializable
data class ReviewEntry(val title: String, val target: Target, val confirmedAt: Long) {
    @Serializable data class Target(val kind: String, val id: String)
}

val Connection.hasDiscussions get() = !isLocal && info.continuity.hasRecent && info.continuity.review
fun Connection.discussions() = Remote(this) { it.discussions() }
fun Connection.discussion(id: String) = Remote(this) { it.discussion(id) }

suspend fun Connection.source(link: SourceLink): ReaderPage? {
    if (ended || !link.readable || isLocal) return null
    val page = page(ShelfItem(link.kind!!, link.id!!, link.title.orEmpty(), link.rev ?: 0, 0))
    page.open()
    val state = page.state.value
    val doc = state.document ?: return null
    val section = link.section ?: return page
    val quote = link.quote?.trim()?.takeIf { it.isNotEmpty() } ?: return page
    if (link.state == "changed" || ended) return page.takeUnless { ended }
    val words = state.paragraphs[section].orEmpty()
    val matches = words.indices.filter { quote == words[it].trim() || quote == ArticleText.plain(words[it]).trim() }
    val at = link.paragraph?.takeIf { doc.rev == link.rev && it in matches } ?: matches.singleOrNull() ?: return page
    val block = state.blocks[section]?.indexOfFirst { it.paragraph == at } ?: return page
    if (block >= 0) page.go(section, block)
    return page
}
