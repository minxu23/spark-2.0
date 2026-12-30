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

internal class Inquiry {
    var step by mutableStateOf(InquiryStep.ASK)
    var question by mutableStateOf("")
    var scope by mutableStateOf("")
    var clarify by mutableStateOf(false)
    var challenge by mutableStateOf(false)
    var counterOnly by mutableStateOf(false)
    var editing by mutableStateOf(false)
    var draft by mutableStateOf<String?>(null)
    fun ask() {
        counterOnly = false
        step = when {
            clarify -> InquiryStep.CLARIFY
            challenge -> InquiryStep.CHALLENGE
            else -> InquiryStep.RESULTS
        }
    }
    fun back() {
        if (editing) editing = false
        else step = when {
            step == InquiryStep.RESULTS && challenge -> InquiryStep.CHALLENGE
            step != InquiryStep.CLARIFY && clarify -> InquiryStep.CLARIFY
            else -> InquiryStep.ASK
        }
    }
}

@Composable
internal fun InquiryPanel(file: ResearchFile, one: ResearchRecord, form: Inquiry,
                          proofs: List<ResearchFile.Proof>, open: (ResearchFile.Proof) -> Unit) {
    if (!Research.isOnPhone(file.id)) return Meta("本机查证只使用本机研究项目。")
    val preferences = LocalContext.current.getSharedPreferences("research-framework", Context.MODE_PRIVATE)
    var framework by remember(file, one.id) { mutableStateOf(preferences.getString(file.id, null)) }
    val statement = one.text("statement")
    if (form.editing) {
        LimitedField(form.draft.orEmpty(), { form.draft = it }, "研究框架", "写下要核对的范围", 2000)
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            PlainButton("取消编辑") { form.editing = false }
            PlainButton("保存框架") {
                framework = form.draft.orEmpty().trim().ifBlank { null }
                preferences.edit().putString(file.id, framework).apply()
                form.editing = false
                form.step = InquiryStep.ASK
            }
        }
        return
    }
    BrainLine("研究框架", "编辑") { form.draft = form.draft ?: framework ?: statement; form.editing = true }
    Text(framework ?: statement, style = Spark.body)
    Toggle("深度澄清", "", form.clarify) { form.clarify = it; form.step = InquiryStep.ASK }
    Toggle("思辨模式", "", form.challenge) { form.challenge = it; form.step = InquiryStep.ASK }
    Meta("只检索本机已引用的段落，不联网、不调用模型。")
    Spacer(Modifier.height(12.dp))
    when (form.step) {
        InquiryStep.ASK -> {
            Field(form.question, { form.question = it.take(240) }, "查证问题", hint = "输入问题或关键词")
            if (form.question.isNotBlank()) PlainButton("查阅本机材料") { form.ask() }
            PlainButton("使用当前判断") { form.question = statement.take(240) }
        }
        InquiryStep.CLARIFY -> {
            BrainLine("先澄清")
            Text("要限定在哪个来源或资料标题中查找？", style = Spark.body)
            Field(form.scope, { form.scope = it.take(120) }, "查证范围", hint = "来源或标题")
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                PlainButton("全部材料") { form.scope = ""; form.step = if (form.challenge) InquiryStep.CHALLENGE else InquiryStep.RESULTS }
                if (form.scope.isNotBlank()) PlainButton("限定范围") { form.step = if (form.challenge) InquiryStep.CHALLENGE else InquiryStep.RESULTS }
            }
        }
        InquiryStep.CHALLENGE -> {
            BrainLine("反方提问")
            Text("如果只看与这项判断相反的证据，结论还成立吗？", style = Spark.body)
            Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
                PlainButton("只看反证") { form.counterOnly = true; form.step = InquiryStep.RESULTS }
                PlainButton("全部对照") { form.counterOnly = false; form.step = InquiryStep.RESULTS }
            }
        }
        InquiryStep.RESULTS -> {
            BrainLine("查证结果", "重新提问") { form.step = InquiryStep.ASK }
            Text(form.question, style = Spark.body)
            if (proofs.any { it.material?.readable != true }) Note("部分引用受限，已隐藏原文与摘录。")
            key(file, proofs, form.question, form.scope, form.counterOnly) {
                val hits by produceState<List<ResearchFile.Match>?>(null) {
                    value = file.matchQuotes(one.id, form.question, form.scope, form.counterOnly)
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
