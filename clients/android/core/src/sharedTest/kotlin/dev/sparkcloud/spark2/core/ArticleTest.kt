package dev.sparkcloud.spark2.core

import dev.sparkcloud.spark2.core.ArticleBlock.Kind
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The samples in `contracts/formats/mobile-samples.json`, which the iPhone app has to pass too. */
class ArticleTest {
    private val samples = Json.parseToJsonElement(sampleText()).jsonObject
    private fun each(name: String, check: (JsonObject) -> Unit) = samples.getValue(name).jsonArray.also { assertTrue(it.isNotEmpty()) }
        .forEach { check(it.jsonObject) }
    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.contentOrNull

    private fun described(block: ArticleBlock): JsonElement {
        val fields: Map<String, Any> = when (val kind = block.kind) {
            is Kind.Heading -> mapOf("kind" to "heading", "level" to kind.level, "text" to kind.text)
            is Kind.Paragraph -> mapOf("kind" to "paragraph", "text" to kind.text)
            is Kind.Item -> mapOf("kind" to "item", "text" to kind.text, "marker" to kind.marker, "depth" to kind.depth)
            is Kind.Quote -> mapOf("kind" to "quote", "blocks" to kind.blocks.map(::described))
            is Kind.Code -> mapOf("kind" to "code", "text" to kind.text)
            is Kind.Table -> mapOf("kind" to "table", "header" to kind.header, "rows" to kind.rows)
            is Kind.Image -> mapOf("kind" to "image", "alt" to kind.alt, "source" to kind.source)
            Kind.Rule -> mapOf("kind" to "rule")
            is Kind.Formula -> mapOf("kind" to "formula", "text" to kind.text)
            is Kind.Footnote -> mapOf("kind" to "footnote", "label" to kind.label, "text" to kind.text)
        }
        return jsonOf(fields + ("paragraph" to block.paragraph))
    }

    @Test fun links() = each("links") { sample ->
        val result = try {
            val link = PairingLink.parse(sample.text("text")!!)
            assertEquals("c".repeat(43), link.code)
            jsonOf(mapOf("service" to link.service.key, "at" to link.route.addresses, "cert" to link.route.certificate))
        } catch (problem: LinkProblem) {
            JsonPrimitive(mapOf(LinkProblem.Kind.NOT_PAIRING to "notPairing", LinkProblem.Kind.NEWER_VERSION to "newerVersion",
                                LinkProblem.Kind.DAMAGED to "damaged").getValue(problem.kind))
        }
        assertEquals(sample.text("text"), sample["result"], result)
    }

    @Test fun paragraphs() = each("paragraphs") {
        assertEquals(it["paragraphs"], jsonOf(SparkText.paragraphs(it.text("text")!!)))
    }

    @Test fun blocks() = each("blocks") {
        val text = it.text("text")!!
        val title = it.text("title")
        val blocks = if (title == null) ArticleBlock.parse(text) else ArticleBlock.parse(text, title)
        assertEquals(text, it["blocks"], jsonOf(blocks.map(::described)))
        assertTrue(text, blocks.all { block -> block.paragraph in SparkText.paragraphs(text).indices })
    }

    @Test fun inlineStyles() = each("inline") {
        val found = ArticleText.inline(it.text("source")!!)
        assertEquals(it.text("text"), found.text)
        fun sorted(spans: Iterable<JsonElement>) = spans.map(JsonElement::toString).sorted()
        val spans = found.spans.map { span ->
            jsonOf(mapOf("style" to span.style.name.lowercase(), "text" to found.text.substring(span.start, span.end)) +
                (span.address?.takeIf { span.style == ArticleText.Style.LINK }?.let { address -> mapOf("address" to address) } ?: emptyMap()))
        }
        assertEquals(sorted(it.getValue("spans").jsonArray), sorted(spans))
    }

    @Test fun attachmentsStayInsideTheDocument() = each("attachments") {
        assertEquals(it["name"] ?: JsonNull, jsonOf(ArticleBlock.attachment(it.text("source")!!)))
    }

    @Test fun longTextIsFastAndEndlessQuotesDoNotCrash() {
        assertEquals(1, ArticleBlock.parse(">".repeat(100_000) + " 字").size)
        val text = (0 until 4000).joinToString("\n\n") { "**说话人**：第 $it 段，一些 `代码` 和 [链接](https://example.com)。" }
        val start = System.nanoTime()
        assertEquals(4000, ArticleBlock.parse(text).size)
        assertTrue(System.nanoTime() - start < 2_000_000_000)
    }
}
