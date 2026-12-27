package dev.sparkcloud.spark2.core

import java.math.BigDecimal
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.intOrNull

/**
 * What the conditions of a project come to, and the reminders that follow from that. Only a Mac sets conditions, but a figure or a passage
 * that is added on the phone can fulfil one, and the Mac has to find the reminder that it would have made itself.
 *
 * These are the rules of `InvestmentRules.swift` and `InvestmentProject.swift`, and the two have to stay alike: the id of a reminder is
 * made from what it says.
 */
private typealias Project = PhoneResearch.Project

private const val SYSTEM = "system"
internal val VALUE_FIELDS = listOf("metric", "period", "kind", "value", "missing", "confirmed", "scope", "span")
private val DECIMAL = Regex("-?(0|[1-9][0-9]{0,23})(\\.[0-9]{1,12})?")

private fun JsonObject?.isTrue(name: String) = (this?.get(name) as? JsonPrimitive)?.let { !it.isString && it.booleanOrNull == true } == true
private fun JsonObject?.int(name: String) = (this?.get(name) as? JsonPrimitive)?.takeIf { !it.isString }?.intOrNull
internal fun JsonObject?.strings(name: String) = (this?.get(name) as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.takeIf { one -> one.isString }?.content }

/** The version in which any of these fields last changed. Editing a note is not a new figure. */
internal fun Project.lastChange(type: String, id: String, fields: List<String>): Int {
    val versions = versions("$type:$id")
    var last = versions.lastOrNull() ?: return 0
    for (older in versions.dropLast(1).asReversed()) {
        if (fields.any { older.data?.get(it) != last.data?.get(it) }) break
        last = older
    }
    return last.rev
}

internal fun Project.lastSeq(type: String, id: String, fields: List<String>): Int {
    val rev = lastChange(type, id, fields)
    return versions("$type:$id").firstOrNull { it.rev == rev }?.seq ?: 0
}

/** The material, and for a report everything it was made from. Every version of a report counts, also a deleted one. */
private fun Project.origins(material: String): Set<String> {
    val reports = history.values.filter { it.first().type == "report" }.flatten()
    val found = mutableSetOf<String>()
    val waiting = mutableListOf(material)
    while (waiting.isNotEmpty()) {
        val key = waiting.removeAt(waiting.lastIndex)
        if (found.add(key)) reports.filter { it.text("material") == key }.forEach { waiting += it.data.strings("materials") }
    }
    return found
}

/** False when withdrawn, or for a report made from something withdrawn. */
internal fun Project.isReadable(material: String) = origins(material).all { materials[it]?.isAvailable == true }

private val byPoints = Comparator<String> { first, second ->
    val one = first.codePoints().toArray()
    val other = second.codePoints().toArray()
    var at = 0
    while (at < one.size && at < other.size && one[at] == other[at]) at += 1
    if (at < one.size && at < other.size) one[at] - other[at] else one.size - other.size
}

private fun Project.countedSubjects(condition: ResearchRecord, until: Int = Int.MAX_VALUE): List<String> =
    current("link").filter { (it.data?.get("target") as? JsonObject).let { target -> target.text("type") == "condition" && target.text("id") == condition.id } }.mapNotNull { link ->
        val item = record("evidence:" + link.text("evidence")) ?: return@mapNotNull null
        if (until != Int.MAX_VALUE && !(lastSeq("link", link.id, listOf("evidence", "target", "relation")) <= until && lastSeq("evidence", item.id, listOf("material", "position", "subject", "verdict")) <= until)) return@mapNotNull null
        if (link.text("relation") != "supports" || item.text("verdict") != "valid" || !isReadable(item.text("material"))) return@mapNotNull null
        SparkText.nfc(item.text("subject").trim { it.isWhitespace() || it == '\uFEFF' }).lowercase().ifEmpty { null }
    }.distinct().sortedWith(byPoints)

private class Cell(val period: String, val state: String, val observation: String = "", val revision: Int = 0, val recordRev: Int = 0, val value: JsonElement? = null)
private class Evaluation(val outcome: String, val window: List<Cell> = emptyList(), val subjects: List<String> = emptyList()) {
    val reminds get() = outcome in listOf("unverified", "triggered", "ready")
}

private class Span(val type: String, val index: Int) {
    private val count = SIZES.getValue(type)
    val previous get() = Span(type, index - 1)
    val key: String get() {
        val number = index % count + 1
        val year = index / count
        return when (type) {
            "half" -> "${year}H$number"
            "quarter" -> "${year}Q$number"
            "month" -> "$year-" + number.toString().padStart(2, '0')
            else -> "$year"
        }
    }

    companion object {
        private val SIZES = mapOf("year" to 1, "half" to 2, "quarter" to 4, "month" to 12)
        fun of(value: JsonObject?): Span? {
            val count = SIZES[value.text("type")] ?: return null
            val year = value.int("year") ?: return null
            val number = value.int("n") ?: return null
            return Span(value.text("type"), year * count + number - 1)
        }
    }
}

/** Confirmed by the person responsible, and for a count still backed by enough of the evidence that was confirmed. */
internal fun Project.isFulfilled(condition: ResearchRecord): Boolean {
    if (!condition.data.isTrue("met")) return false
    if (condition.text("kind") != "count") return true
    val confirmed = lastSeq("condition", condition.id, listOf("met", "metReason", "kind", "rule"))
    return countedSubjects(condition, confirmed).size >= ((condition.data?.get("rule") as? JsonObject).int("needed") ?: Int.MAX_VALUE)
}

private fun Project.evaluate(condition: ResearchRecord): Evaluation {
    val data = condition.data
    val rule = data?.get("rule") as? JsonObject ?: return Evaluation("manual")
    if (data.text("kind") == "count") {
        val subjects = countedSubjects(condition)
        return Evaluation(if (subjects.size >= (rule.int("needed") ?: Int.MAX_VALUE)) "ready" else "counting", subjects = subjects)
    }
    val metric = record("metric:" + rule.text("metric"))?.data
    val threshold = rule.text("threshold").takeIf(DECIMAL::matches)?.let(::BigDecimal)
    if (metric == null || threshold == null) return Evaluation("empty")
    val rows = current("observation").mapNotNull { item ->
        val value = item.data ?: return@mapNotNull null
        val period = value["period"] as? JsonObject
        if (value.text("metric") != rule.text("metric") || value.text("kind") != "actual" || !value.isTrue("confirmed") || period.text("type") != rule.text("period")) return@mapNotNull null
        Span.of(period)?.let { it to item }
    }
    var cursor = rows.maxByOrNull { it.first.index }?.first ?: return Evaluation("empty")
    val window = mutableListOf<Cell>()
    repeat(rule.int("periods") ?: 1) {
        val here = rows.filter { it.first.index == cursor.index }.map { it.second }
        val match = here.firstOrNull { item -> listOf("scope", "span").all { (item.data?.get(it) ?: metric[it]) == metric[it] } }
        window.add(0, cell(cursor.key, match, here, rule, threshold))
        cursor = cursor.previous
    }
    // One period that clearly misses the threshold settles it, whatever else is unknown.
    val outcome = if (window.any { it.state == "fails" }) "untriggered" else if (window.all { it.state == "meets" }) "triggered" else "unverified"
    return Evaluation(outcome, window)
}

private fun Project.cell(period: String, match: ResearchRecord?, others: List<ResearchRecord>, rule: JsonObject, threshold: BigDecimal): Cell {
    val item = match ?: others.firstOrNull() ?: return Cell(period, "unrecorded")
    val missing = item.text("missing")
    val value = item.text("value").takeIf(DECIMAL::matches)?.let(::BigDecimal)
    val state = if (match == null) "basis" else if (item.data?.get("missing") != null) missing.takeIf { it in listOf("undisclosed", "incomparable", "absent") } ?: "absent" else if (value != null) {
        val order = value.compareTo(threshold)
        val ok = when (rule.text("op")) { "lt" -> order < 0; "le" -> order <= 0; "gt" -> order > 0; else -> order >= 0 }
        if (ok) "meets" else "fails"
    } else "absent"
    return Cell(period, state, item.id, lastChange("observation", item.id, VALUE_FIELDS), item.rev, item.data?.get("value"))
}

private fun Project.update(signal: ResearchRecord, standing: String, now: Long): ResearchRecord {
    val record = ResearchRecord("signal", signal.id, signal.rev + 1, seq + 1, now, SYSTEM, JsonObject(signal.data.orEmpty() + ("standing" to JsonPrimitive(standing))))
    add(record)
    return record
}

/** Saving a judgement or a decision that names a signal, or confirming its condition, settles the reminder. */
internal fun Project.settleSignals(staged: List<ResearchRecord>, now: Long): List<ResearchRecord> {
    val handled = staged.filter { it.type == "thesis" || it.type == "decision" }.map { it.text("signal") }.filter { it.isNotEmpty() }.toMutableSet()
    val met = staged.filter { it.type == "condition" && isFulfilled(it) }.mapTo(HashSet()) { it.id }
    handled += current("signal").filter { it.text("standing") == "current" && it.text("condition") in met }.map { it.id }
    return handled.sorted().mapNotNull { id ->
        record("signal:$id")?.takeIf { it.text("standing") == "current" }?.let { update(it, "resolved", now) }
    }
}

/** Evaluates every condition against the current records and stores what changed. */
internal fun Project.refreshSignals(now: Long): List<ResearchRecord> {
    val produced = mutableListOf<ResearchRecord>()
    val known = current("signal").groupBy { it.text("condition") }.toMutableMap()
    for (condition in current("condition").sortedWith(compareBy({ versions(it.key).first().seq }, { it.id }))) {
        val signals = known.remove(condition.id).orEmpty()
        val open = signals.filter { it.text("standing") == "current" }
        val result = evaluate(condition)
        val ruleRev = lastChange("condition", condition.id, listOf("kind", "rule"))
        val periods = JsonArray(result.window.map { JsonPrimitive(it.period) })
        if (isFulfilled(condition) || !result.reminds) {
            for (signal in open) if (result.outcome == "empty" || result.outcome == "counting" || signal.data.int("ruleRev") != ruleRev || signal.data?.get("periods") == periods)
                produced += update(signal, "withdrawn", now)
            continue
        }
        val key = (listOf(condition.id, "$ruleRev", result.outcome) + result.window.map {
            it.period + "=" + (if (it.observation.isEmpty()) "-" else it.observation + "@" + it.revision) + (if (it.state == "withdrawn") "!" else "")
        } + result.subjects).joinToString("|")
        val id = "s-" + fingerprint(key.toByteArray()).take(24)
        for (signal in open) if (signal.id != id) produced += update(signal, "superseded", now)
        val earlier = record("signal:$id")
        if (earlier != null) {
            // The same figures again. Remind only if this reminder lapsed without being handled.
            if (earlier.text("standing") == "superseded" || earlier.text("standing") == "withdrawn") produced += update(earlier, "current", now)
            continue
        }
        // Losing a source is not a correction by the company.
        val corrected = result.window.none { it.state == "withdrawn" } && signals.any { it.text("result") == "triggered" && it.data.int("ruleRev") == ruleRev && it.data?.get("periods") == periods }
        val window = result.window.map { cell ->
            val fields = mutableMapOf<String, JsonElement>("period" to JsonPrimitive(cell.period), "state" to JsonPrimitive(cell.state))
            if (cell.observation.isNotEmpty()) { fields["observation"] = JsonPrimitive(cell.observation); fields["rev"] = JsonPrimitive(cell.recordRev) }
            cell.value?.let { fields["value"] = it }
            JsonObject(fields)
        }
        val record = ResearchRecord("signal", id, 1, seq + 1, now, SYSTEM, JsonObject(mapOf(
            "condition" to JsonPrimitive(condition.id), "ruleRev" to JsonPrimitive(ruleRev), "result" to JsonPrimitive(result.outcome), "periods" to periods,
            "window" to JsonArray(window), "subjects" to JsonArray(result.subjects.map(::JsonPrimitive)), "corrected" to JsonPrimitive(corrected), "standing" to JsonPrimitive("current"))))
        add(record)
        produced += record
    }
    // The condition behind these reminders is gone.
    for (signal in known.values.flatten().sortedBy { it.id }) if (signal.text("standing") == "current") produced += update(signal, "withdrawn", now)
    return produced
}
