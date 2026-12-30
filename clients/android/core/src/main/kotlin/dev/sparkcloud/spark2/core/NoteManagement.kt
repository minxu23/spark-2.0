package dev.sparkcloud.spark2.core

/** Export only this store's own notes. Recheck access before including a service quote. */
suspend fun Connection.exportNotes(): String {
    val out = StringBuilder()
    val generation = store.mark
    val keys = store.all.filterValues { it.hasNotes }.keys.sortedBy { it.name }
    for (key in keys) {
        if (ended || store.mark != generation) return ""
        val title = if (isLocal) row(key)?.title else try {
            client.reader(key).title
        } catch (problem: ReadingProblem) {
            if (problem.hidesContent) store.dropQuotes(key)
            session.check(problem, this)
            null
        }
        if (ended || store.mark != generation) return ""
        val record = store.record(key)
        if (!record.hasNotes) continue
        out.appendLine("# " + (title?.takeIf { it.isNotBlank() } ?: "未能读取标题的资料（${key.id}）")).appendLine()
        if (record.reflection.isNotEmpty()) out.appendLine(record.reflection).appendLine()
        for (mark in record.highlights) {
            if (isLocal || title != null) mark.quote?.let { out.appendLine("> " + it.replace("\n", "\n> ")).appendLine() }
            if (mark.note.isNotEmpty()) out.appendLine(mark.note).appendLine()
        }
    }
    return out.toString()
}

fun Connection.clearLocalReading(): String? {
    if (ended || sync.busy || session.librarySync.value?.state?.value?.isWorking == true ||
        pages.values.any { it.writing > 0 || it.isReporting || it.state.value.loading }) return "正在同步或编辑，请稍后再试。"
    if (!store.isReadable()) return "笔记暂时读不出来，未清除。"
    if (isLocal && session.mac?.beforeClearingNotes() == false) return "Mac 正在同步或同步记录无法保存，请稍后再试。"
    if (!store.clearReading()) return "无法保存修改，未清除。请检查存储空间。"
    pages.values.forEach { it.clearReading() }
    return null
}
