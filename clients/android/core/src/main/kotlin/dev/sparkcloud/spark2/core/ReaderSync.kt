package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.WritingClient.Patch
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

// How one open article joins its reading state with the service. [ReadingSync] decides when.

/** The service hears of a place once the text rests. */
internal fun ReaderPage.reportSoon() {
    if (!connection.sync.isOn) return
    reporting?.cancel()
    reporting = connection.session.scope.launch {
        delay(connection.sync.pauses.place)
        // A place that is on its way arrives, although the text moves on meanwhile.
        connection.session.scope.launch { report() }
    }
}

/** The service keeps one place for each article, together with the paragraph notes, which go along unchanged. */
internal suspend fun ReaderPage.report() {
    while (isReporting) delay(20)
    isReporting = true
    try {
        repeat(2) {
            val now = state.value
            val base = saved ?: now.document ?: return
            val place = SentPlace(now.section, this.place ?: return)
            if (!connection.sync.isOn) return
            if (place == SentPlace(base.section, base.paragraph)) return settledPlace()
            store.change(item.key, shows = false) { it.of(digest).copy(reported = place) }
            try {
                val new = connection.writer.reading(base, place.section, place.paragraph)
                if (connection.ended || state.value.document?.rev != base.rev) return
                saved = new
                // The person may have read on while this was on its way.
                val isStill = state.value.section == place.section && this.place == place.paragraph
                store.change(item.key, shows = false) { record -> record.of(digest).let { it.copy(seen = new.version, unsent = it.unsent && !isStill) } }
                return
            } catch (problem: ReadingProblem) {
                // Another device moved, or this one did and nobody told it. Reading again decides which place counts.
                if (problem.isRefusal(409) || problem.isLost) read() else return connection.sync.failed(problem, this)
            }
        }
    } finally { isReporting = false }
}

private fun ReaderPage.settledPlace() { store.change(item.key, shows = false) { it.copy(unsent = false) } }

/** The article leaves the screen, or the app does. */
suspend fun ReaderPage.leave() {
    if (connection.isLocal) return forgetRemovedPicture()
    reporting?.cancel()
    report()
    connection.sync.settle(item.key, this, leaving = true)
}

/** Keeps a highlight where its words stand now. */
fun ReaderPage.confirmPlace(id: String) {
    if (id !in state.value.moved) return
    confirming += id
    placed(state.value.spots, state.value.moved)
    connection.session.scope.launch { connection.sync.settle(item.key, this@confirmPlace) }
}

/** Takes over what the service has. False when the text changed meanwhile. */
internal suspend fun ReaderPage.join(service: PersonalState): Boolean {
    val before = state.value
    val document = before.document ?: return false
    val takesMarks = connection.info.continuity.hasExactMarks
    val version = store.record(item.key).version
    val marks = if (takesMarks) service.fields.marks else emptyMap()
    val found = if (marks.isEmpty()) emptyMap() else withContext(connection.session.background) { MarkPlaces(before.paragraphs, before.blocks).shown(marks) }
    // Something newer may have arrived in between.
    if (connection.ended || state.value.document?.rev != document.rev || store.record(item.key).version != version) return false
    val listed = connection.listed(item)
    val time = connection.session.now()
    val taken = mutableMapOf<ReadingSection, ReadingPlace>()
    store.change(item.key, tells = false) { old ->
        // The service was set back. Its numbers go on from the backup, so a lower one shows that only for a while.
        var new = if (old.version != null && (service.version < old.version || service.restored != old.restored)) old.startedOver() else old
        val fields = service.fields
        new = new.joined(ReadingFlag.READ, fields.read == true, listed.read == true, time).joined(ReadingFlag.STARRED, fields.starred == true, listed.starred == true, time)
            .joined(ReadingFlag.LATER, fields.later == true, listed.later == true, time).joined(fields.remark.orEmpty()).tagging { joined(fields.tags) }
        if (takesMarks) new = new.joined(marks, found, keepsWords)
        for (section in ReadingSection.entries) {
            // Places of the drafts that are not on the screen.
            val paragraph = fields.positions[section.key]?.paragraph ?: continue
            val own = new.places[section]?.paragraph
            val text = before.paragraphs[section]?.getOrNull(paragraph)
            if (section == before.section || text == null || own == paragraph || own != null && own != new.filed[section]) continue
            val place = ReadingPlace(paragraph, PassageSeal.of(text))
            taken[section] = place
            new = new.copy(places = new.places + (section to place), filed = new.filed + (section to paragraph))
        }
        new.copy(version = service.version, restored = service.restored)
    }
    goesOn(taken)
    refresh()
    if (takesMarks) {
        // Where the service knows a highlight, its place counts. The others are looked for here.
        val now = state.value
        val (shared, own) = now.record.highlights.partition { it.key in marks }
        val known = own.filter { it.id in now.spots }.associate { it.id to now.spots.getValue(it.id) }
        placed(located(own.filter { it.id !in known }, now.blocks) + known + shared.mapNotNull { one -> found[one.key]?.let { one.id to it } },
               shared.filter { marks[it.key]?.state == ExactMark.State.MOVED && it.key in found }.map { it.id }.toSet())
    }
    return true
}

internal val ReadingSection.key get() = name.lowercase(java.util.Locale.ROOT)

// Sending what is missing

internal fun ReaderPage.choices(leaving: Boolean): Patch {
    val record = store.record(item.key)
    return Patch(flags = ReadingFlag.entries.mapNotNull { flag -> record[flag]?.takeIf { it.agreed == null }?.let { flag to it.value } }.toMap(),
                 remark = record.reflection.takeIf { record.remarkWaits && it.codePointCount(0, it.length) <= ReadingRecord.REFLECTION_LIMIT }, tags = record.tagged?.missing,
                 positions = if (!leaving) emptyMap() else state.value.sections.mapNotNull { section ->
                     record.places[section]?.takeIf { it.paragraph != (record.filed[section] ?: 0) }?.let { section.key to Position(section, it.paragraph) }
                 }.toMap())
}

internal fun ReaderPage.trying(patch: Patch) = store.change(item.key, shows = false) { record ->
    val flagged = patch.flags.keys.fold(record) { all, flag -> all.with(flag, all[flag]?.copy(tried = true)) }
    val new = if (patch.tags == null) flagged else flagged.tagging { trying(patch.tags) }
    if (patch.remark == null) new else new.copy(remark = Agreement(new.remark?.agreed.orEmpty(), patch.remark))
}

internal fun ReaderPage.arrived(patch: Patch, version: Int) {
    val time = connection.session.now()
    store.change(item.key) { record ->
        val new = patch.flags.entries.fold(record) { all, (flag, sent) ->
            // It may have been changed again while this was on its way.
            all[flag]?.let { own -> all.with(flag, if (own.value == sent) LocalFlag(sent, sent, agreed = time) else LocalFlag(own.value, sent)) } ?: all
        }
        (if (patch.tags == null) new else new.tagging { arrived(patch.tags) }).copy(remark = patch.remark?.let { Agreement(it) } ?: new.remark, version = version,
                 filed = new.filed + patch.positions.values.mapNotNull { it.section?.let { section -> section to it.paragraph!! } })
    }
    refresh()
}

internal sealed interface Step {
    class Mark(val id: String, val name: String, val mark: Patch.Mark) : Step
    class Note(val id: String, val name: String, val note: String) : Step
    class Remove(val name: String) : Step
}

/** Every highlight that the service does not have as it is here. */
internal suspend fun ReaderPage.steps(): List<Step> {
    val now = state.value
    val record = store.record(item.key)
    val placed = record.highlights.filter { (it.agreed == null || it.id in confirming) && it.id !in now.stuck && it.id in now.spots }
    val marks = if (placed.isEmpty()) emptyMap() else withContext(connection.session.background) {
        val places = MarkPlaces(now.paragraphs, now.blocks)
        placed.associate { it.id to places.source(it.section, now.spots.getValue(it.id)) }
    }
    stuck(placed.map { it.id }.filter { marks[it] == null })
    return record.removed.keys.sorted().map(Step::Remove) + placed.mapNotNull { one -> marks[one.id]?.let { Step.Mark(one.id, one.key, Patch.Mark(one.section, it, one.note)) } } +
        record.highlights.filter { it.agreed != null && it.waits && it.id !in confirming }.map { Step.Note(it.id, it.key, it.note) }
}

internal fun patch(steps: List<Step>) = Patch(marks = steps.filterIsInstance<Step.Mark>().associate { it.name to it.mark }, notes = steps.filterIsInstance<Step.Note>().associate { it.name to it.note },
                                              removed = steps.filterIsInstance<Step.Remove>().map { it.name })

private fun notes(steps: List<Step>): Map<String, Pair<String, String>> =
    steps.mapNotNull { when (it) { is Step.Mark -> it.id to (it.name to it.mark.note); is Step.Note -> it.id to (it.name to it.note); is Step.Remove -> null } }.toMap()

internal fun ReaderPage.trying(steps: List<Step>) {
    val notes = notes(steps)
    store.change(item.key, shows = false) { record -> record.copy(highlights = record.highlights.map { one -> notes[one.id]?.let { one.copy(sent = it.second) } ?: one }) }
}

internal fun ReaderPage.arrived(steps: List<Step>, version: Int) {
    val notes = notes(steps)
    store.change(item.key) { record ->
        var removed = record.removed - steps.filterIsInstance<Step.Remove>().map { it.name }.toSet()
        // Taken away while it was on its way.
        for ((id, sent) in notes) if (sent.first in removed && record.highlights.none { it.id == id }) removed = removed + (sent.first to listOf(sent.second))
        record.copy(highlights = record.highlights.map { one -> notes[one.id]?.let { one.copy(agreed = it.second, sent = null) } ?: one }, removed = removed, version = version)
    }
    refresh()
    confirmed(steps.filterIsInstance<Step.Mark>().map { it.id })
}

/** The service did not take these, so they stay on this phone. */
internal fun ReaderPage.refuse(steps: List<Step>) {
    stuck(notes(steps).keys)
    val names = steps.filterIsInstance<Step.Remove>().map { it.name }.toSet()
    if (names.isNotEmpty()) store.change(item.key, tells = false) { it.copy(removed = it.removed - names) }
}

// Joining both sides

/** [listed] is what the lists say, which may be older. */
internal fun ReadingRecord.joined(flag: ReadingFlag, service: Boolean, listed: Boolean, time: Long): ReadingRecord {
    val own = this[flag]
    val counts = if (own == null) service != listed else if (own.value == service) own.agreed == null else own.agreed != null
    return if (counts) with(flag, LocalFlag(service, service, agreed = time)) else this
}

internal fun ReadingRecord.joined(service: String): ReadingRecord {
    val known = remark ?: Agreement()
    return when {
        reflection == service -> if (service.isNotEmpty() || remark != null) copy(remark = Agreement(service)) else this
        known.knows(service) -> copy(remark = Agreement(service))
        // Words that were only sent do not count: the service may have refused them because of these.
        reflection == known.agreed -> copy(reflection = service, remark = Agreement(service))
        // Both were written. The one of the service comes first, as it is on every other device.
        else -> copy(reflection = if (service in reflection) reflection else if (reflection in service) service else service + "\n\n" + reflection, remark = Agreement(service))
    }
}

internal fun ReadingRecord.joined(marks: Map<String, ExactMark>, found: Map<String, Spot>, keepsWords: Boolean): ReadingRecord {
    // Gone there as well, or worth keeping because another device wrote something since.
    val removed = removed.filter { (name, notes) -> marks[name]?.let { it.note in notes } == true }
    val copies = mutableListOf<Highlight>()
    val present = highlights.mapNotNull { own ->
        val mark = marks[own.key]
        // Deleted elsewhere. What was written here since is kept, and goes back.
        if (mark == null) return@mapNotNull if (own.agreed == null) own else if (own.waits) own.copy(agreed = null, sent = null) else null
        var new = own
        if (own.note != mark.note && own.agreed != mark.note && own.sent != mark.note) {
            // The name of a new one is on the service, so its first note did arrive. Any later note may have been refused.
            if (own.agreed != own.note && (own.agreed != null || own.sent != own.note)) {
                copies += own.copy(id = java.util.UUID.randomUUID().toString(), name = null, agreed = null, sent = null, doubled = true)
                new = new.copy(doubled = true)
            }
            new = new.copy(note = mark.note, updated = mark.updatedAt ?: own.updated)
        }
        new.copy(agreed = mark.note, sent = null, quote = found[own.key]?.quote?.takeIf { keepsWords } ?: own.quote)
    }
    val known = present.map { it.key }.toSet()
    val ids = present.map { it.id }.toSet()
    val more = marks.toSortedMap().filter { (name, _) -> name !in known && name !in removed }.map { (name, mark) ->
        val spot = found[name]
        val time = mark.updatedAt ?: 0
        Highlight(if (name in ids) java.util.UUID.randomUUID().toString() else name, mark.section, mark.paragraph ?: 0, spot?.leaf ?: 0, spot?.start ?: 0, PassageSeal.of(spot?.quote.orEmpty()),
                  if (keepsWords) spot?.quote ?: mark.quote?.let(ArticleText::plain) else null, mark.note, time, time, name = name.takeIf { it in ids }, agreed = mark.note)
    }
    return copy(highlights = present + more + copies, removed = removed)
}
