package dev.sparkcloud.spark2

import android.content.Context
import androidx.compose.foundation.layout.*
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.*

internal enum class InquiryStep { ASK, CLARIFY, CHALLENGE, RESULTS }

internal class InquiryBook {
    private val entries = mutableMapOf<String?, Inquiry>()
    val draft = mutableStateOf<String?>(null)
    val editing = mutableStateOf(false)
    fun forThesis(id: String?) = entries.getOrPut(id) { Inquiry(this) }
}

internal class Inquiry(book: InquiryBook) {
    var step by mutableStateOf(InquiryStep.ASK)
    var question by mutableStateOf("")
    var scope by mutableStateOf("")
    var clarify by mutableStateOf(false)
    var challenge by mutableStateOf(false)
    var counterOnly by mutableStateOf(false)
    var editing by book.editing
    var draft by book.draft
    private data class Round(val question: String, val scope: String, val counterOnly: Boolean, val clarify: Boolean, val challenge: Boolean)
    private val earlier = ArrayDeque<Round>()
    // What was typed into a follow-up and left with Back.
    private var unsent = ""
    val canReturn get() = earlier.isNotEmpty()
    val handlesBack get() = editing || canReturn || step != InquiryStep.ASK
    val filter get() = if (clarify) scope else ""
    fun followUp() {
        earlier.addLast(Round(question, scope, counterOnly, clarify, challenge))
        question = unsent
        unsent = ""
        step = InquiryStep.ASK
    }
    fun ask() {
        counterOnly = false
        step = when {
            clarify -> InquiryStep.CLARIFY
            challenge -> InquiryStep.CHALLENGE
            else -> InquiryStep.RESULTS
        }
    }
    fun back() {
        if (editing) {
            editing = false
        } else if (step == InquiryStep.ASK && canReturn) {
            unsent = question
            val last = earlier.removeLast()
            question = last.question
            scope = last.scope
            counterOnly = last.counterOnly
            clarify = last.clarify
            challenge = last.challenge
            step = InquiryStep.RESULTS
        }
        else step = when {
            step == InquiryStep.RESULTS && challenge -> InquiryStep.CHALLENGE
            step != InquiryStep.CLARIFY && clarify -> InquiryStep.CLARIFY
            else -> InquiryStep.ASK
        }
    }
}

@Composable
internal fun InquiryPanel(file: ResearchFile, one: ResearchRecord, form: Inquiry,
                          proofs: List<ResearchFile.Proof>, referencesAvailable: Boolean, open: (ResearchFile.Proof) -> Unit) {
    if (!Research.isOnPhone(file.id)) return Meta("本机查证只使用本机研究项目。")
    val statement = one.text("statement")
    ResearchFramework(file, statement, form)
    if (form.editing) return
    Toggle("深度澄清", "", form.clarify) { form.clarify = it; form.step = InquiryStep.ASK }
    Toggle("思辨模式", "", form.challenge) { form.challenge = it; form.step = InquiryStep.ASK }
    Meta("只检索本机已引用的段落，不联网、不调用模型。外部查证尚未接入。")
    Spacer(Modifier.height(12.dp))
    if (form.step == InquiryStep.CLARIFY || form.step == InquiryStep.CHALLENGE) {
        Field(form.question, { form.question = it.take(240) }, "调整查证问题", hint = "输入问题或关键词")
        if (form.question.isBlank()) return Meta("请先填写查证问题。")
    }
    when (form.step) {
        InquiryStep.ASK -> {
            if (form.canReturn) PlainButton("返回上轮查证") { form.back() }
            Field(form.question, { form.question = it.take(240) }, "查证问题", hint = "输入问题或关键词")
            if (form.question.isNotBlank()) PlainButton("查阅本机材料") { form.ask() }
            PlainButton("使用当前判断") { form.question = statement.take(240) }
        }
        InquiryStep.CLARIFY -> {
            BrainLine("先澄清")
            Text("要限定在哪个来源或资料标题中查找？", style = Spark.body)
            Field(form.scope, { form.scope = it.take(120) }, "查证范围", hint = "来源或标题")
            Meta("选择全部材料可跳过范围限制。")
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                PlainButton("全部材料") { form.scope = ""; form.step = if (form.challenge) InquiryStep.CHALLENGE else InquiryStep.RESULTS }
                if (form.scope.isNotBlank()) PlainButton("限定范围") { form.step = if (form.challenge) InquiryStep.CHALLENGE else InquiryStep.RESULTS }
            }
        }
        InquiryStep.CHALLENGE -> {
            BrainLine("反方提问")
            Text("如果只看与这项判断相反的证据，结论还成立吗？", style = Spark.body)
            Meta("选择全部对照可跳过反证筛选。")
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                PlainButton("只看反证") { form.counterOnly = true; form.step = InquiryStep.RESULTS }
                PlainButton("全部对照") { form.counterOnly = false; form.step = InquiryStep.RESULTS }
            }
        }
        InquiryStep.RESULTS -> {
            BrainLine("查证结果", "重新提问") { form.step = InquiryStep.ASK }
            Text(form.question, style = Spark.body)
            Meta(listOf(form.filter.ifBlank { "全部材料" }, if (form.counterOnly) "只看反证" else "全部对照").joinToString(" · "))
            PlainButton("继续追问") { form.followUp() }
            if (!referencesAvailable) Note("部分引用受限，已隐藏原文与摘录。")
            key(file, proofs, form.question, form.filter, form.counterOnly) {
                val hits by produceState<List<ResearchFile.Match>?>(null) {
                    value = file.matchQuotes(one.id, form.question, form.filter, form.counterOnly)
                }
                when {
                    hits == null -> Working("正在查阅…")
                    hits.isNullOrEmpty() -> Meta("待核对，未找到可用的匹配原段。请检查引用或放宽范围。")
                    else -> hits.orEmpty().forEach { hit ->
                        val proof = proofs.firstOrNull { it.link.id == hit.link && it.material?.readable == true }
                        if (proof != null) {
                            BrainLine(proof.material?.title.orEmpty(), "核对原段") { open(proof) }
                            Text(hit.words, style = Spark.body, fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal)
                        }
                    }
                }
            }
        }
    }
}


@Composable
internal fun ResearchFramework(file: ResearchFile, statement: String, form: Inquiry) {
    val preferences = LocalContext.current.getSharedPreferences("research-framework", Context.MODE_PRIVATE)
    var framework by remember(file) { mutableStateOf(preferences.getString(file.id, null)) }
    if (form.editing) {
        LimitedField(form.draft.orEmpty(), { form.draft = it }, "研究框架", "写下要核对的范围", 2000)
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            PlainButton("取消编辑") { form.draft = null; form.back() }
            PlainButton("保存框架") {
                // The text that stood there before anything was written is no framework of the project.
                framework = form.draft.orEmpty().trim().takeIf { it.isNotEmpty() && (framework != null || it != statement) }
                preferences.edit().putString(file.id, framework).apply()
                form.draft = null
                form.back()
            }
        }
        return
    }
    BrainLine("研究框架", "编辑") { form.draft = form.draft ?: framework ?: statement; form.editing = true }
    Text(framework ?: statement, style = Spark.body)
}
