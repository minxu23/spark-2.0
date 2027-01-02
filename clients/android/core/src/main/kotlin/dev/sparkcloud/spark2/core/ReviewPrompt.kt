package dev.sparkcloud.spark2.core

import java.time.LocalDate
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** What a model is asked for a report about several articles, and how its answers are read. The rules are those of `ReviewPrompt.swift`. */
internal object ReviewPrompt {
    const val MOST_READ = 60
    const val MOST_CLIPS = 60
    const val MOST_ON_TOPIC = 30
    const val MOST_OLD = 25
    const val MOST_NEW = 40
    const val MOST_PICKED = 20
    const val MOST_RELATED = 20
    const val MOST_WITH_TAG = 40
    private const val MOST_CLAIMS = 30
    /** So many letters of all chosen articles together. */
    private const val PICKED_LIMIT = 60_000

    /** An article as a report sees it. */
    @Serializable
    data class Item(
        val id: String, val title: String, val show: String, /** yyyy-MM-dd, as the next one. */ val day: String, val collected: String, val tldr: String,
        /** The summary, or the beginning of the text where there is none. */
        val body: String,
        /** The text itself, only for a report about chosen articles. */
        val text: String = "",
        /** The thoughts, highlights and notes of the person. */
        val notes: String = "",
        /** Read to the end, or without a summary that could have been enough. */
        val isRead: Boolean = false,
        val tags: List<String> = emptyList(),
    ) {
        val name get() = "《$title》（${show.ifEmpty { "来源不详" }}，$day）"
    }

    fun cut(text: String, most: Int) = DiscussPrompt.cut(text, most)

    private fun blocks(items: List<Item>, between: String, lines: (Item) -> List<String>) =
        items.withIndex().joinToString(between) { (place, item) -> "[${place + 1}] " + lines(item).filter { it.isNotEmpty() }.joinToString("\n") }

    private fun said(tldr: String) = if (tldr.isEmpty()) "" else "一句话：$tldr"

    fun reading(items: List<Item>, total: Int, period: String) = Prompts.fill(Prompts.reviewReading, "period" to period, "style" to Prompts.reviewStyle, "total" to total, "n" to items.size,
        "title_rule" to "第一行写：TITLE: <这段时间主要读的是什么，一个短语，不超过 16 字，挑分量最重的一两个话题，比如「AI 安全与芯片出口」；不写时间，不带书名号和句号>",
        "materials" to blocks(items, "\n") { item ->
            listOf("${item.name}　读了：${if (item.isRead) "全文" else "小结"}" + if (item.isRead || item.notes.isNotEmpty()) "（读得深）" else "（只看了小结）", said(item.tldr), item.notes,
                   if (item.body.isEmpty()) "" else "小结摘录：\n" + cut(item.body, 900))
        })

    fun clips(items: List<Item>, period: String, earlier: List<Topics.Topic>, related: List<Item>) = Prompts.fill(Prompts.reviewClips, "period" to period, "style" to Prompts.reviewStyle, "n" to items.size,
        "title_rule" to "第一行写：TITLE: <这段时间主要在关注什么，一个短语，不超过 16 字，挑存得最多、最上心的一两个话题，比如「机器人量产与具身智能」；不写时间，不带书名号和句号>",
        "materials" to blocks(items, "\n\n") { listOf("《${it.title}》（${it.show.ifEmpty { "来源不详" }}，${it.collected} 存）", if (it.tags.isEmpty()) "" else "标签：" + it.tags.joinToString("、"), it.notes, cut(it.body, 600)) },
        "earlier" to earlier.take(30).joinToString("、") { "${it.name}（${it.count} 篇）" }.ifEmpty { "（这段时间以前没有剪藏，或者都没打标签）" },
        "related_n" to related.size, "related" to related.joinToString("\n") { "- ${it.name}：${it.tldr.ifEmpty { "（没有一句话总结）" }}" }.ifEmpty { "（无）" })

    fun limit(total: Int) = "这个主题共 $total 篇，这里只读了最近 $MOST_WITH_TAG 篇"

    /** From the newest to the oldest. [kinds] says what each of them is. */
    fun tag(tag: String, items: List<Item>, kinds: Map<String, String>, total: Int) = Prompts.fill(Prompts.reviewTag, "topic" to tag, "style" to Prompts.reviewStyle,
        "lead" to if (total > items.size) "第二行单独写一句：「${limit(total)}。」然后再写这几节：" else "从第二行开始写这几节：",
        "head" to if (total > items.size) limit(total) else "共 ${items.size} 篇",
        "materials" to "\n" + blocks(items, "\n\n") { listOf("${kinds[it.id] ?: "文章"}　${it.name}", said(it.tldr), cut(it.body, 1000)) })

    fun topic(topic: String, items: List<Item>) = Prompts.fill(Prompts.reviewTopic, "topic" to topic, "style" to Prompts.reviewStyle, "n" to items.size,
        "title_rule" to "第一行写：TITLE: <一个短语点出「$topic」这条线是怎么走的，必须带上「$topic」，不超过 24 字，比如「$topic 从理论设想走到实验验证」；不带书名号和句号>",
        "materials" to "\n" + blocks(items.sortedBy { it.day }, "\n\n") { listOf(it.name, said(it.tldr), cut(it.body, 1000)) })

    /** So many letters of each, when several texts go together. */
    fun share(count: Int) = (PICKED_LIMIT / maxOf(count, 1)).coerceIn(1500, 6000)

    fun picked(items: List<Item>) = Prompts.fill(Prompts.reviewPicked, "n" to items.size, "style" to Prompts.reviewStyle, "materials" to blocks(items, "\n\n") { item ->
        listOf("《${item.title}》（${item.show.ifEmpty { "来源不详" }}，${item.collected}）", item.notes, if (item.tldr.isEmpty()) "" else "摘要：\n" + cut(item.tldr + "\n" + item.body, 1200),
               if (item.text.isEmpty()) "" else "正文：\n" + cut(item.text, share(items.size)))
    })

    fun pickedTitle(first: String, count: Int) = first.firstPoints(24).let { "综合小结：《$it${if (it.length < first.length) "…" else ""}》等${count}篇" }

    // Claims and what became of them

    class Claim(val claim: String, val who: String, val horizon: String, val source: Item)

    fun extraction(old: List<Item>, topic: String) = Prompts.fill(Prompts.reviewExtraction, "limit" to MOST_CLAIMS, "scope" to if (topic.isEmpty()) "" else "只摘跟「$topic」有关的。\n",
        "materials" to blocks(old, "\n\n") { listOf(it.name, cut(it.body.ifEmpty { it.tldr }, 1500)) })

    fun claims(answer: String, old: List<Item>): List<Claim> = answer.lineSequence().mapNotNull { line ->
        val value = line.trim(' ', '\t', ',', '\r').takeIf { it.startsWith("{") }?.let(::elementOrNull) as? JsonObject ?: return@mapNotNull null
        fun word(name: String) = when (val part = value[name]) { null, JsonNull -> ""; is JsonPrimitive -> part.content; else -> part.toString() }
        val source = word("source").toDoubleOrNull()?.toInt()?.let { old.getOrNull(it - 1) }
        if (source == null || word("claim").isEmpty()) null else Claim(word("claim"), word("who"), word("horizon"), source)
    }.take(MOST_CLAIMS).toList()

    fun verdict(claims: List<Claim>, new: List<Item>, topic: String) = Prompts.fill(Prompts.reviewVerdict, "scope" to if (topic.isEmpty()) "" else "主题是「$topic」。", "style" to Prompts.reviewStyle,
        "claims_n" to claims.size, "n" to new.size,
        "claims" to claims.withIndex().joinToString("\n") { (place, it) -> "[C${place + 1}] ${it.claim}（${it.who.ifEmpty { "说话人不详" }}，${it.source.name}${if (it.horizon.isEmpty()) "" else "，时间范围：" + it.horizon}）" },
        "materials" to new.withIndex().joinToString("\n\n") { (place, it) -> "[E${place + 1}] ${it.name}\n${it.tldr}\n${cut(it.body, 700)}" })

    // The title of the model

    private val TITLE = Regex("^\\s*\\**TITLE\\**[ \\t]*[:：]([^\\n]*)\\n", RegexOption.IGNORE_CASE)

    fun splitTitle(answer: String): Pair<String, String> {
        val found = TITLE.find(answer + "\n") ?: return "" to answer
        return found.groupValues[1].trim { it.isWhitespace() || it in "*《》\"「」" }.firstPoints(40) to answer.drop(found.range.last + 1)
    }
}

/** The span of time and the first sentence of a report. No model writes them. The rules are those of `ReviewLead.swift`. */
internal object ReviewLead {
    fun date(day: LocalDate) = "${day.year}年${day.monthValue}月${day.dayOfMonth}日"

    fun period(from: LocalDate, to: LocalDate, days: Int, gap: String = "") = "${date(from)}到${if (from.year == to.year) "${to.monthValue}月${to.dayOfMonth}日" else date(to)}（近$gap$days${gap}天）"

    fun reading(period: String, read: Int, unread: Int) = "本复盘回顾${period}的阅读：共读${read}篇${if (unread > 0) "，另有${unread}篇新收录的内容未读" else ""}。"
    fun clips(period: String, count: Int) = "本复盘回顾${period}收录的剪藏：共${count}篇。"
    fun tag(tag: String, count: Int, span: String, written: String) = "本综述的主题是「$tag」，依据${count}篇材料（发表于$span），写于$written。"
    fun topic(topic: String, count: Int, span: String, written: String) = "本复盘的主题是「$topic」，依据${count}篇材料（时间跨度$span），写于$written。"
    fun claims(topic: String, cutoff: String, old: Int, new: Int, claims: Int, written: String) =
        "本检验取${cutoff}以前${if (topic.isEmpty()) "的" else "关于「$topic」的"}${old}篇内容，摘出${claims}条判断，对照此后的${new}篇逐条核对，写于$written。"
    fun picked(count: Int, written: String) = "本复盘针对选定的${count}篇内容，写于$written。"
}
