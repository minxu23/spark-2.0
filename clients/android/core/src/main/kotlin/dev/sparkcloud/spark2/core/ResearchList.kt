package dev.sparkcloud.spark2.core

/** What the page of all projects shows. The rules are those of `ResearchFront.swift`. */

/** A judgement with a day: whatever is due, and what is reviewed later. */
data class ResearchWaiting(val project: ResearchProject, val thesis: String, val statement: String, val day: String, val isDue: Boolean, val isToday: Boolean,
                           /** Null until the project was read. */ val trend: Trend?) {
    /** What the evidence of the last thirty days says. */
    enum class Trend(val title: String) {
        STRONGER("走强"), WEAKER("减弱"),
        /** As much for it as against it. */
        SPLIT("有分歧"),
        /** There is evidence, but none of late. */
        STEADY("无变化"),
        UNPROVEN("暂无证据")
    }
}

/** A project in the list of all of them. */
data class ResearchListed(
    val project: ResearchProject,
    /** The question to be answered, else one of the judgements. Empty where there is neither. */
    val question: String,
    /** Null until the project was read, as are the pieces of evidence. */
    val judgements: Int?, val evidence: Int?,
    /** The evidence that came since the last review. */
    val fresh: Int,
    /** The next review. Empty when no day is set. */
    val day: String, val isDue: Boolean, val isToday: Boolean,
)

private fun ResearchFile.State.next() = judgements.filter(::isActive).minWithOrNull(compareBy<ResearchRecord> { it.text("nextReview").ifEmpty { "9999" } }.thenByDescending { it.seq })

internal fun researchTrend(proofs: List<ResearchFile.Proof>, now: Long): ResearchWaiting.Trend {
    val late = proofs.filter { it.relation != "context" && it.link.at >= now - 30 * 86_400L }
    val supports = late.count { it.relation == "supports" }
    val opposes = late.size - supports
    return when {
        late.isEmpty() -> if (proofs.isEmpty()) ResearchWaiting.Trend.UNPROVEN else ResearchWaiting.Trend.STEADY
        supports > opposes -> ResearchWaiting.Trend.STRONGER
        opposes > supports -> ResearchWaiting.Trend.WEAKER
        else -> ResearchWaiting.Trend.SPLIT
    }
}

/**
 * The judgements with a day, the earliest first. [files] holds what was read of each project. Until then only what waits in it
 * is known, from the list of today.
 */
fun researchWaiting(list: Research.State, files: Map<String, ResearchFile.State>, today: String, now: Long): List<ResearchWaiting> = list.projects.orEmpty().flatMap { project ->
    val file = files[project.id]
    if (file == null || !file.loaded) {
        // The list of today is older than a refusal.
        if (file?.isGone == true) emptyList()
        else list.agenda.firstOrNull { it.id == project.id }?.reviews.orEmpty().map { ResearchWaiting(project, it.id, it.label, it.date, true, it.date == today, null) }
    } else file.judgements.filter { file.isActive(it) && it.text("nextReview").isNotEmpty() }.map {
        val day = it.text("nextReview")
        ResearchWaiting(project, it.id, it.text("statement"), day, file.isDue(it), day == file.today, researchTrend(file.proofs("thesis", it.id), now))
    }
}.sortedWith(compareBy({ it.day }, { it.project.id + " " + it.thesis }))

/** All projects, as the list has them. */
fun researchListed(list: Research.State, files: Map<String, ResearchFile.State>, today: String): List<ResearchListed> = list.projects.orEmpty().map { project ->
    val asked = (project.data["question"] as? kotlinx.serialization.json.JsonPrimitive)?.content.orEmpty()
    val due = list.agenda.firstOrNull { it.id == project.id }?.reviews?.takeIf { it.isNotEmpty() }
    val file = files[project.id]?.takeIf { it.loaded }
    if (file == null) {
        val isToday = due?.any { it.date == today } == true
        ResearchListed(project, asked.ifEmpty { project.topic }, null, null, 0, if (isToday) today else due?.minOf { it.date }.orEmpty(), due != null, isToday)
    } else {
        val next = file.next()
        // What is due today is named before what has waited longer.
        val isToday = file.judgements.any { file.isActive(it) && it.text("nextReview") == file.today }
        val fresh = file.confirmed?.let { one -> file.current("evidence").count { it.seq > one.seq } } ?: 0
        ResearchListed(project, asked.ifEmpty { (next ?: file.judgements.firstOrNull())?.text("statement").orEmpty() }, file.judgements.size,
                       file.judgements.sumOf { file.proofs("thesis", it.id).size }, fresh, if (isToday) file.today else next?.text("nextReview").orEmpty(),
                       next?.let(file::isDue) == true, isToday)
    }
}
