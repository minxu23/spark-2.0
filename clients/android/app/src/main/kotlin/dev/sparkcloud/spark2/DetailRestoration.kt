package dev.sparkcloud.spark2

import dev.sparkcloud.spark2.core.CycleComparison

import android.os.Bundle
import androidx.compose.foundation.lazy.LazyListState
import dev.sparkcloud.spark2.core.Research

/** Android may save this bundle outside the process. Save local navigation and editable
 * judgement drafts only. Never retain source excerpts, server records or credentials. */
internal fun Place.Over.anchor(): Bundle? {
    val box = Bundle()
    when (this) {
        is Place.Over.Review -> {
            if (!Research.isOnPhone(project)) return null
            val draft = form ?: return null
            box.putString("type", "review")
            box.putString("project", project)
            box.putString("thesis", id)
            box.putInt("rev", draft.base)
            box.putBoolean("reschedule", rescheduling)
            box.putString("statement", draft.statement.value)
            box.putString("status", draft.status.value)
            box.putString("why", draft.reason.value)
            box.putString("range", draft.range.value)
            draft.timing.value?.let { box.putStringArrayList("timing", ArrayList(it)) }
            box.putString("keep", draft.keepReason.value)
            box.putString("later", draft.later.value.name)
            box.putString("schedule", draft.schedule.value.name)
            box.putString("action", draft.action.value.name)
            box.putBoolean("check", draft.checking.value)
            draft.originalVersion.value?.let { box.putInt("original", it) }
            draft.proof.value?.let { id ->
                box.putString("proof", id)
                draft.passages[id]?.let { box.saveRows("passage", it.rows) }
            }
            draft.scrolls.forEach { (key, value) -> box.putInt("offset-${key.first.name}-${key.second}", value.value) }
        }
        is Place.Over.Evidence -> {
            if (!Research.isOnPhone(project)) return null
            box.putString("type", "evidence")
            box.putString("project", project)
            box.putString("thesis", thesis)
            box.putString("initial", section.name)
            with(position) {
                box.putString("section", this.section.value.name)
                box.putString("part", part.value.name)
                box.putString("source", source.value)
                box.putBoolean("wide", wideMenu.value)
                report?.let { box.putString("report", it.first); box.putInt("revision", it.second) }
                lists.forEach { (key, rows) -> box.saveRows(key, rows) }
                source.value?.let { passages[it]?.rows?.let { rows -> box.saveRows("passage", rows) } }
            }
        }
        is Place.Over.Materials -> {
            if (selectedProject?.let { !Research.isOnPhone(it) } == true) return null
            box.putString("type", "materials")
            box.putString("project", selectedProject)
            box.putString(if (podcast == null) "meeting" else "podcast", groupName)
            box.putBoolean("select", drafts[selectedProject]?.editing?.value ?: resumeSelection)
            box.putBundle("parent", back?.anchor())
            box.saveRows("links", links)
        }
        is Place.Over.Feeds -> {
            box.putString("type", "feeds")
            position?.let {
                box.putString("kind", it.kind.value)
                box.putString("group", it.group.value)
                box.putString("feed", it.changing.value)
                box.putString("status", it.status.value)
                box.saveRows("feeds", it.rows)
                box.putBoolean("queue", it.queue != null)
                it.queue?.let { queue ->
                    box.putString("source", queue.source.value)
                    box.putBoolean("preview", queue.preview.value)
                    box.putString("page", queue.screen.page.name)
                    val ids = queue.restoredRecords ?: queue.receipt.value?.map { record -> record.id }
                    if (ids != null && ids.sumOf { id -> id.length } <= 12000)
                        box.putStringArray("records", ids.toTypedArray())
                    val selected = queue.restoredChoices ?: queue.chosen.value.takeIf { items -> items.size <= 180 }
                        ?.map { item -> item.selectionKey }
                    box.putStringArray("chosen", selected?.toTypedArray())
                }
            }
        }
        else -> return null
    }
    return box
}

private fun Bundle.saveRows(key: String, state: LazyListState) {
    putIntArray("list:$key", intArrayOf(state.firstVisibleItemIndex, state.firstVisibleItemScrollOffset))
}

private fun Bundle.rows(key: String): LazyListState {
    val pair = getIntArray("list:$key") ?: return LazyListState()
    return LazyListState(pair[0], pair[1])
}

internal fun Bundle.detail(): Place.Over? {
    val project = getString("project")
    if (project != null && !Research.isOnPhone(project)) return null
    return when (getString("type")) {
        "review" -> {
            val entry = Place.Over.Review(project ?: return null, getString("thesis") ?: return null,
                expected = getInt("rev"), rescheduling = getBoolean("reschedule"))
            entry.form = ReviewDraft(getInt("rev"), getString("statement").orEmpty(),
                getString("status").orEmpty(), entry.rescheduling, false).apply {
                reason.value = getString("why").orEmpty()
                range.value = getString("range").orEmpty()
                timing.value = getStringArrayList("timing")?.takeIf { it.size == CycleComparison.Field.entries.size }
                keepReason.value = getString("keep").orEmpty()
                later.value = Later.entries.find { it.name == getString("later") } ?: Later.QUARTER
                schedule.value = dev.sparkcloud.spark2.core.ReviewSchedule.entries.find { it.name == getString("schedule") }
                    ?: dev.sparkcloud.spark2.core.ReviewSchedule.TOMORROW
                action.value = ReviewAction.entries.find { it.name == getString("action") } ?: ReviewAction.EDIT
                checking.value = getBoolean("check")
                if (containsKey("original")) originalVersion.value = getInt("original")
                proof.value = getString("proof")
                proof.value?.let {
                    if (containsKey("list:passage")) passages[it] = PassagePosition(rows("passage")).apply { positioned = true }
                }
                for (step in ReviewAction.entries) for (check in listOf(false, true)) {
                    val key = "offset-${step.name}-$check"
                    if (containsKey(key)) scrolls[step to check] = androidx.compose.foundation.ScrollState(getInt(key))
                }
            }
            entry
        }
        "evidence" -> {
            val initial = EvidencePage.entries.find { it.name == getString("initial") } ?: return null
            val page = Place.Over.Evidence(project ?: return null, getString("thesis") ?: return null, initial)
            with(page.position) {
                section.value = EvidencePage.entries.find { it.name == getString("section") } ?: initial
                part.value = ReportPart.entries.find { it.name == getString("part") } ?: ReportPart.SUMMARY
                wideMenu.value = getBoolean("wide", true)
                source.value = getString("source")
                report = getString("report")?.let { it to getInt("revision") }
                keySet().filter { it.startsWith("list:") && it != "list:passage" }.forEach {
                    val key = it.removePrefix("list:")
                    lists[key] = rows(key)
                }
                source.value?.let {
                    if (containsKey("list:passage")) passages[it] = PassagePosition(rows("passage")).apply { positioned = true }
                }
            }
            page
        }
        "materials" -> Place.Over.Materials(project, getString("meeting"), rows("links"),
            getBundle("parent")?.detail() as? Place.Over.Evidence, podcast = getString("podcast")).also { it.resumeSelection = getBoolean("select") }
        "feeds" -> Place.Over.Feeds().also { page ->
            page.position = FeedDesk(null, rows("feeds")).apply {
                kind.value = getString("kind").orEmpty()
                group.value = getString("group").orEmpty()
                changing.value = getString("feed")
                status.value = getString("status") ?: "全部状态"
                if (getBoolean("queue")) queue = QueuePosition().also { restored ->
                    restored.source.value = getString("source")
                    restored.preview.value = getBoolean("preview")
                    restored.restoredRecords = getStringArray("records")?.toList()
                    restored.restoredChoices = getStringArray("chosen")?.toSet()
                    restored.screen.page = ReceiptPage.entries.find { it.name == getString("page") } ?: ReceiptPage.TASKS
                }
            }
        }
        else -> null
    }
}
