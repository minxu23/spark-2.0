package dev.sparkcloud.spark2.core

import java.time.DateTimeException
import java.time.LocalDate
import java.time.ZoneId
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.longOrNull

/** A request about research that is not carried out. The reasons are those of the service. */
internal class ResearchRefusal(val status: Int, val reason: String) : Exception("$status $reason")

/**
 * What the fields of the records may hold that a phone writes. The source is `contracts/schemas/investment/records.json`, and a test keeps this
 * part of it identical. `InvestmentSchema.swift` has all of it.
 */
internal object ResearchRules {
    class References {
        val records = mutableListOf<String>()
        val materials = mutableListOf<String>()
        val members = mutableListOf<String>()
    }

    val project = mapOf("name" to "line:120", "topic" to "line:40?", "question" to "text:1000?", "subjects" to "objects:subject:20?", "cycle" to "enum:weekly|monthly|quarterly|semiannual|yearly?",
                        "start" to "date?", "timezone" to "zone", "external" to "bool?", "secrets" to "lines:30:60?")

    val objects = mapOf(
        "period" to mapOf("type" to "enum:year|half|quarter|month", "year" to "int:1900:2200", "n" to "int:1:12", "end" to "date"),
        "target" to mapOf("type" to "enum:thesis|condition|observation|option|task|promise", "id" to "id"),
        "position" to mapOf("section" to "enum:body|summary?", "paragraph" to "int:0:1000000?", "through" to "int:0:1000000?", "page" to "int:1:100000?", "ms" to "int:0:1000000000?", "start" to "int:0:2000000?", "end" to "int:0:2000000?"),
        "feed" to mapOf("provider" to "enum:sec", "cik" to "line:10?", "entity" to "line:200", "tag" to "line:200", "form" to "line:20?", "accession" to "line:40?", "filed" to "date?", "retrieved" to "int:0:9999999999"),
    )

    val types = mapOf(
        "thesis" to mapOf("statement" to "text:2000", "status" to "enum:pending|partial|supported|challenged|refuted|retired", "owner" to "member", "due" to "date?", "nextReview" to "date?", "conditions" to "refs:condition?", "reason" to "text:2000?", "signal" to "ref:signal?"),
        "metric" to mapOf("name" to "line:120", "unit" to "line:40", "currency" to "line:3?", "scope" to "enum:consolidated|parent|segment|entity", "span" to "enum:single|cumulative|instant", "subject" to "id?", "note" to "text:2000?"),
        "observation" to mapOf("metric" to "ref:metric", "period" to "object:period", "kind" to "enum:actual|forecast|scenario", "value" to "decimal?", "missing" to "enum:undisclosed|incomparable|absent?", "confirmed" to "bool", "scope" to "enum:consolidated|parent|segment|entity?", "span" to "enum:single|cumulative|instant?", "scenario" to "line:120?", "correction" to "text:2000?", "feed" to "object:feed?", "note" to "text:2000?"),
        "evidence" to mapOf("material" to "material", "position" to "object:position", "nature" to "enum:disclosed|party|third|computed|inferred", "subject" to "line:120?", "verdict" to "enum:valid|insufficient?", "period" to "object:period?", "published" to "date?", "origin" to "line:120?", "informant" to "enum:customer|prospect|former|peer|expert|company?", "note" to "text:2000?"),
        "link" to mapOf("evidence" to "ref:evidence", "target" to "object:target", "relation" to "enum:supports|opposes|context", "note" to "text:2000?"),
        "task" to mapOf("question" to "text:2000", "evidence" to "text:2000?", "owner" to "member", "due" to "date?", "blocking" to "bool", "state" to "enum:open|closed", "closing" to "text:2000?"),
        "decision" to mapOf("kind" to "enum:diary|resolution|correction|outcome", "action" to "enum:follow|buy|add|reduce|sell|hold|track|adjust|respond?", "conclusion" to "enum:approved|conditional|diligence|deferred|rejected?", "about" to "ref:decision?", "reason" to "text:8000", "dissent" to "text:8000?", "conditions" to "refs:condition?", "tasks" to "refs:task?", "nextReview" to "date?", "external" to "line:200?", "date" to "date?", "signal" to "ref:signal?", "memo" to "ref:memo?", "cause" to "enum:information|judgement|execution|external?", "lesson" to "text:2000?", "stands" to "enum:yes|partly|no?", "process" to "enum:sound|flawed?", "proposer" to "member?", "owner" to "member?", "renews" to "ref:decision?", "afresh" to "text:4000?"),
    )

    /** Only an entry of the diary. The other decisions are made elsewhere. */
    private val notOfDiary = listOf("conclusion", "about", "memo", "cause", "lesson", "stands", "process", "proposer", "owner", "renews", "afresh")

    private val ID = Regex("[A-Za-z0-9_-]{1,64}")
    private val DATE = Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")
    /** Amounts stay decimal strings. */
    private val DECIMAL = Regex("-?(0|[1-9][0-9]{0,23})(\\.[0-9]{1,12})?")

    fun isID(text: String) = ID.matches(text)
    fun bad() = ResearchRefusal(400, "invalid_request")

    private fun need(ok: Boolean) { if (!ok) throw bad() }
    private fun string(value: JsonElement?) = (value as? JsonPrimitive)?.takeIf { it.isString }?.content
    private fun number(value: JsonElement?) = (value as? JsonPrimitive)?.takeIf { !it.isString }?.longOrNull

    fun checkProject(data: JsonObject) {
        // No page of the phone names any, and their rules are not here.
        need("subjects" !in data)
        check(data, project, References())
    }

    /** Returns what the record names. */
    fun check(type: String, data: JsonObject): References {
        val found = References()
        check(data, types[type] ?: throw bad(), found)
        relations(type, data)
        return found
    }

    private fun check(data: JsonObject, spec: Map<String, String>, found: References) {
        need(data.keys.all { it in spec })
        for ((name, all) in spec) {
            val value = data[name]
            if (value == null) need(all.endsWith("?")) else check(value, all.removeSuffix("?"), found)
        }
    }

    private fun check(value: JsonElement, rule: String, found: References) {
        val parts = rule.split(':')
        when (parts[0]) {
            "text", "line" -> {
                val text = string(value) ?: throw bad()
                need(SparkText.hasVisibleText(text) && text.codePointCount(0, text.length) <= parts[1].toInt() && '\u0000' !in text)
                need(parts[0] == "text" || '\n' !in text && '\r' !in text)
            }
            "enum" -> need(string(value) in parts[1].split('|'))
            "date" -> need(string(value)?.let { DATE.matches(it) && !it.startsWith("0000") && try { LocalDate.parse(it); true } catch (_: DateTimeException) { false } } == true)
            "decimal" -> need(string(value)?.let(DECIMAL::matches) == true)
            "int" -> need(number(value)?.let { it in parts[1].toLong()..parts[2].toLong() } == true)
            "bool" -> need((value as? JsonPrimitive)?.let { !it.isString && it.booleanOrNull != null } == true)
            "zone" -> need(string(value)?.let { (it == "UTC" || "/" in it) && try { ZoneId.of(it); true } catch (_: DateTimeException) { false } } == true)
            "id" -> need(string(value)?.let(::isID) == true)
            "member", "material", "ref" -> {
                val id = string(value)?.takeIf { it.toByteArray().size in 1..128 } ?: throw bad()
                when (parts[0]) { "member" -> found.members += id; "material" -> found.materials += id; else -> found.records += "${parts[1]}:$id" }
            }
            "refs" -> {
                val ids = (value as? JsonArray)?.map { string(it) ?: throw bad() } ?: throw bad()
                need(ids.size <= 200 && ids.toSet().size == ids.size)
                found.records += ids.map { "${parts[1]}:$it" }
            }
            "object" -> {
                val fields = value as? JsonObject ?: throw bad()
                check(fields, objects.getValue(parts[1]), found)
                relations(parts[1], fields)
                if (parts[1] == "target") found.records += "${fields.text("type")}:${fields.text("id")}"
            }
            "lines" -> {
                val lines = value as? JsonArray ?: throw bad()
                need(lines.size <= parts[1].toInt())
                lines.forEach { check(it, "line:${parts[2]}", found) }
            }
            else -> throw bad()
        }
    }

    /** Rules that involve more than one field. */
    private fun relations(type: String, data: JsonObject) {
        fun has(name: String) = name in data
        when (type) {
            "period" -> need(number(data["n"])!! <= mapOf("year" to 1, "half" to 2, "quarter" to 4, "month" to 12).getValue(data.text("type")))
            "position" -> {
                val kinds = listOf("section", "page", "ms").filter(::has)
                need(kinds.size == 1 || kinds == listOf("section", "ms"))
                need(has("section") == has("paragraph"))
                number(data["through"])?.let { last -> need(number(data["paragraph"])?.let { last >= it } == true) }
                need(has("start") == has("end"))
                if (has("start")) need(number(data["start"])!! < number(data["end"])!! && !has("through"))
            }
            "observation" -> {
                need(has("value") != has("missing"))
                need((data.text("kind") == "scenario") == has("scenario"))
            }
            "task" -> need(data.text("state") == "open" || has("closing"))
            "decision" -> need(data.text("kind") == "diary" && has("action") && notOfDiary.none(::has))
        }
    }
}
