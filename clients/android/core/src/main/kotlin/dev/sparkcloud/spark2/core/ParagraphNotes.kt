package dev.sparkcloud.spark2.core

import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.Serializable

@Serializable
data class EarlierNotes(val rev: Int, val version: Int, val more: Boolean, val items: List<Item>) {
    @Serializable
    data class Item(val id: String, val section: ReadingSection, val paragraph: Int, val note: String,
                    val places: List<Int>, val quote: String? = null)
}

@Serializable
internal data class ParagraphDraft(val rev: Int, val original: String, val words: String)

class ParagraphNotes internal constructor(private val page: ReaderPage, private val connection: Connection) {
    private val previous = MutableStateFlow<EarlierNotes?>(null)
    val earlier = previous.asStateFlow()
    private val key get() = page.item.key
    val writable get() = !connection.ended && !connection.isLocal && connection.info.mayWrite && connection.info.reading
    private val ReadingMark.slot get() = "$section/$paragraph"
    fun draft(mark: ReadingMark, rev: Int) = page.store.record(key).drafts[mark.slot]?.takeIf { it.rev == rev && it.original == mark.note }?.words
    fun keep(mark: ReadingMark, rev: Int, words: String?) {
        if (!writable || page.state.value.document?.rev != rev) return
        page.store.change(key, shows = false, tells = false) {
            it.copy(drafts = if (words == null || words == mark.note) it.drafts - mark.slot
                         else it.drafts + (mark.slot to ParagraphDraft(rev, mark.note, words)))
        }
    }

    suspend fun load(): String? {
        if (!writable || !connection.info.readingEarlier || key.kind != ResourceKind.DOC) return null
        return try {
            val list = connection.client.earlier(key.id)
            if (writable && page.state.value.document?.rev == list.rev) previous.value = list
            null
        } catch (problem: ReadingProblem) {
            previous.value = null
            if (problem.hidesContent) page.failed(problem)
            MobileSession.message(problem)
        }
    }

    suspend fun change(mark: ReadingMark, rev: Int, words: String): String? {
        if (words.isNotEmpty() && words.isBlank()) return "请填写批注。"
        val error = rewrite(rev, null) { marks ->
            val index = marks.indexOf(mark)
            val edited = mark.copy(note = words)
            when {
                index >= 0 -> marks.toMutableList().apply { if (words.isEmpty()) removeAt(index) else set(index, edited) }
                words.isEmpty() && marks.none { it.section == mark.section && it.paragraph == mark.paragraph } -> marks
                words.isNotEmpty() && edited in marks -> marks
                else -> null
            }
        }
        if (error == null) keep(mark, rev, null)
        return error
    }

    /** A null destination explicitly discards an earlier note. */
    suspend fun restore(note: EarlierNotes.Item, rev: Int, target: ReadingMark?): String? {
        if (!connection.info.readingEarlier || earlier.value?.items?.contains(note) != true) return "请重新读取改稿前的批注。"
        if (target != null && page.state.value.quote(target) == null) return "请重新选择段落。"
        val error = rewrite(rev, note.id) { marks ->
            if (target == null) marks else marks.toMutableList().apply {
                val index = indexOfFirst { it.section == target.section && it.paragraph == target.paragraph }
                if (index < 0) add(target.copy(note = note.note)) else {
                    val text = get(index).note
                    if (text != note.note && !text.endsWith("\n\n" + note.note))
                        set(index, target.copy(note = listOf(text, note.note).filter(String::isNotEmpty).joinToString("\n\n")))
                }
            }
        }
        if (error == null) { previous.value = null; load() }
        return error
    }

    val current: ReadingMark? get() {
        val state = page.state.value
        val paragraph = page.place ?: state.current.firstOrNull()?.paragraph ?: return null
        return ReadingMark(state.section, paragraph, "")
    }

    private suspend fun rewrite(rev: Int, settle: String?, edit: (List<ReadingMark>) -> List<ReadingMark>?): String? {
        if (!writable) return "没有修改权限。"
        page.reporting?.cancel()
        while (page.isReporting) delay(20)
        page.isReporting = true
        try {
            repeat(3) {
                if (!writable || page.state.value.document?.rev != rev) return "正文已更新，请重新打开。"
                try {
                    val base = connection.client.reader(key)
                    if (!writable || base.rev != rev || page.state.value.document?.rev != rev) return "正文已更新，请重新打开。"
                    if (settle != null) {
                        val old = connection.client.earlier(key.id)
                        if (!writable || old.rev != rev) return "正文已更新，请重新打开。"
                        if (page.state.value.document?.rev != rev) return "正文已更新，请重新打开。"
                        if (old.version != base.version) return@repeat
                        if (old.items.none { it.id == settle }) {
                            page.savedMarks(base)
                            return if (old.more) "请重新读取改稿前的批注。" else null
                        }
                    }
                    val marks = edit(base.marks) ?: run {
                        page.savedMarks(base)
                        return "批注已在另一台设备上改过。请复制草稿，核对最新内容后再改。"
                    }
                    if (marks.size > 100) return "每篇最多100条段落批注。"
                    if (marks.any { it.note.codePointCount(0, it.note.length) > 2000 }) return "合并后的批注超过2000字，请先删短。"
                    val new = if (marks == base.marks && settle == null) base else
                        connection.writer.reading(base.copy(marks = marks), base.section, base.paragraph, listOfNotNull(settle))
                    if (!writable || page.state.value.document?.rev != rev) return "请重新打开文章核对保存结果。"
                    page.savedMarks(new)
                    return null
                } catch (failure: ReadingProblem) {
                    if (!failure.isRefusal(409) && !failure.isLost) {
                        if (failure.hidesContent) page.failed(failure)
                        return MobileSession.message(failure)
                    }
                }
            }
            return "未能确认保存结果，请刷新后重试。"
        } finally {
            page.isReporting = false
            if (page.store.record(key).unsent) page.reportSoon()
        }
    }
}
