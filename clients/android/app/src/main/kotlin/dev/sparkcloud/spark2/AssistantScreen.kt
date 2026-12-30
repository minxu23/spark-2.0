package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Assistant
import dev.sparkcloud.spark2.core.Episodes
import dev.sparkcloud.spark2.core.rewriteBrief
import dev.sparkcloud.spark2.core.ModelChoice
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Which model writes the summaries. The key is stored encrypted and not shown again. [saved] runs after a choice was saved. */
@Composable
fun AssistantScreen(place: Place, assistant: Assistant, saved: () -> Unit, close: () -> Unit) {
    val state by assistant.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var provider by remember { mutableStateOf(assistant.state.value.choice?.provider ?: ModelChoice.Provider.OPEN_ROUTER) }
    var model by remember { mutableStateOf(assistant.entered(provider).model) }
    var base by remember { mutableStateOf(assistant.entered(provider).base) }
    var key by remember { mutableStateOf("") }
    var note by remember { mutableStateOf<Assistant.Test?>(null) }
    var test by remember { mutableStateOf<Job?>(null) }
    var removing by remember { mutableStateOf(false) }
    var briefModel by remember { mutableStateOf(assistant.briefModel(provider)) }
    var rewriting by remember { mutableStateOf(false) }
    var briefNote by remember { mutableStateOf<String?>(null) }
    val session = session
    val entry = ModelChoice(provider, model, base)
    val isSame = key.isEmpty() && state.choice == entry && assistant.briefModel(provider) == briefModel.trim()

    /** An answer about what stood here before would mislead. */
    fun changed() {
        note = null
        test?.cancel()
        test = null
    }
    fun fill(new: ModelChoice.Provider) {
        changed()
        provider = new
        val known = assistant.entered(new)
        model = known.model
        base = known.base
        key = ""
        briefModel = assistant.briefModel(new)
    }

    BackHandler(onBack = close)
    PreferencePage(place, "助手与模型", "关闭", close, {
        PlainButton("保存", if (isSame) Spark.colors.muted else Spark.colors.accent) {
            if (isSame) return@PlainButton
            changed()
            // Saving the model again would stop what is being written, also when only the model of the brief changed.
            val unchanged = key.isEmpty() && state.choice == entry
            val problem = (if (unchanged) null else assistant.save(entry, key)) ?: if (assistant.setBriefModel(briefModel, provider)) null else assistant.state.value.problem ?: "设置没有存下。"
            if (problem == null) fill(provider)
            note = Assistant.Test(problem == null, problem ?: "已保存。")
            if (problem == null) saved()
        }
    }, enabled = key.isEmpty() && test == null && !removing && !rewriting && (isSame || state.choice == null && model.isBlank() && base.isBlank())) {
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Heading("模型服务")
            Pills(ModelChoice.Provider.entries.map { it to it.title }, provider) { if (it != provider) fill(it) }
            if (provider == ModelChoice.Provider.COMPATIBLE)
                Field(base, { base = it; changed() }, "接口地址", hint = "接口地址，如 https://api.deepseek.com/v1", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
            val hasKey = provider in state.keyed
            Field(key, { key = it; changed() }, "密钥", hint = if (hasKey) "密钥已保存，要换就重新填" else "密钥", isSecret = true)
            if (hasKey) PlainButton("删除密钥", Spark.colors.warm) { removing = true }
            Meta("密钥加密存在这台手机上，不会同步，也不会备份。费用由你在模型服务的账号支付。")
        }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Heading("默认模型")
            Field(model, { model = it; changed() }, "模型名", hint = "模型名", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
            // The names of OpenRouter carry their maker.
            Pills(provider.suggestions.map { it to it.substringAfterLast('/') }, model) { model = it; changed() }
            Meta("小结、翻译、提问和复盘都用这个模型，今日简报在下面另选。用到时，会把相关文章的正文、笔记或节目的文字稿发给这个模型服务。Spark 不会自动换成别的。")
        }
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (test != null) Working("正在测试…") else PlainButton("测试一下") {
                note = null
                test = scope.launch {
                    note = assistant.test(entry, key)
                    test = null
                }
            }
            (note?.words ?: state.problem)?.let { SelectionContainer { Text(it, color = if (note?.works == true) Spark.colors.ink else Spark.colors.warm) } }
            Meta("测试会发一句很短的话，不含你的资料。")
        }
        val hasChoice = state.choice != null
        Toggle("自动整理新节目", if (hasChoice) "关闭时，点「整理」才会调用模型。打开后，订阅收到有字幕或文字稿的新节目就会整理，每一期都会产生费用。不会下载音频。" else "先选好模型并保存，才能打开。",
               state.isAutomatic && hasChoice, hasChoice, assistant::setAutomatic)
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Heading("今日简报")
            Toggle("每天写今日简报", "", state.writesBriefs, true, assistant::setWritesBriefs)
            val episodes = session.episodes
            if (state.writesBriefs) {
                Field(briefModel, { briefModel = it; briefNote = null }, "写简报的模型名", hint = "写简报的模型名", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
                if (provider.briefSuggestions.isNotEmpty()) Pills(provider.briefSuggestions.map { it to it.substringAfterLast('/') }, briefModel) { briefModel = it; briefNote = null }
                if (episodes != null) {
                    val work by episodes.state.collectAsStateWithLifecycle()
                    val status = episodes.briefStatus(work, state)
                    if (rewriting || status == Episodes.BriefStatus.Writing) Working("正在写今日简报…")
                    else PlainButton("重写今天的简报", if (episodes.canRewriteBrief(work, state) && isSame) Spark.colors.accent else Spark.colors.muted) {
                        if (!episodes.canRewriteBrief(work, state) || !isSame) return@PlainButton
                        rewriting = true
                        briefNote = null
                        // It goes on when this page is left.
                        session.work {
                            briefNote = session.rewriteBrief()
                            rewriting = false
                        }
                    }
                    (briefNote ?: when (status) {
                        is Episodes.BriefStatus.Waiting -> "稍后再写，${status.why}"
                        is Episodes.BriefStatus.Failed -> "没写成，${status.why}"
                        else -> null
                    })?.let { Text(it, color = Spark.colors.warm) }
                }
            }
            Meta("每天早上5点以后第一次打开 Spark 时写一份，一天最多一份，没有新内容就不写。重写会再调用一次模型，原来那份留在资料库里。用上面的服务和密钥，模型另选，改了模型要点「保存」。会把最近新增内容的标题和摘要、随手记、最近的划线和批注，以及研究项目的名称发给这个模型，别人分享的不发。")
        }
    }
    if (removing) Question({ removing = false }, { PlainButton("删除", Spark.colors.warm) { removing = false; assistant.removeKey(provider); fill(provider) } },
                              dismissButton = { PlainButton("取消") { removing = false } }, title = { Text("删除 ${provider.title} 的密钥？") }, text = { Text("以后要用这个服务，需要重新填写。") })
}

/** A few choices beside each other, over as many lines as they need. */
@Composable
fun <T> Pills(choices: List<Pair<T, String>>, chosen: T, choose: (T) -> Unit) =
    FlowRow(Modifier.selectableGroup(), Arrangement.spacedBy(8.dp)) {
        choices.forEach { (value, name) ->
            val on = value == chosen
            Box(Modifier.heightIn(min = 48.dp).selectable(on, role = Role.RadioButton) { choose(value) }.padding(vertical = 5.dp)
                    .chip(on).heightIn(min = 38.dp).padding(horizontal = 14.dp), Alignment.Center) {
                Text(name, color = if (on) Spark.colors.accent else Spark.colors.ink, fontWeight = if (on) FontWeight.Medium else FontWeight.Normal)
            }
        }
    }
