package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Assistant
import dev.sparkcloud.spark2.core.ModelChoice
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/** Which model writes the summaries. The key is stored encrypted and not shown again. [saved] runs after a choice was saved. */
@Composable
fun AssistantScreen(assistant: Assistant, saved: () -> Unit, close: () -> Unit) {
    val state by assistant.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var provider by remember { mutableStateOf(assistant.state.value.choice?.provider ?: ModelChoice.Provider.OPEN_ROUTER) }
    var model by remember { mutableStateOf(assistant.entered(provider).model) }
    var base by remember { mutableStateOf(assistant.entered(provider).base) }
    var key by remember { mutableStateOf("") }
    var note by remember { mutableStateOf<Assistant.Test?>(null) }
    var test by remember { mutableStateOf<Job?>(null) }
    var removing by remember { mutableStateOf(false) }
    val entry = ModelChoice(provider, model, base)
    val isSame = key.isEmpty() && state.choice == entry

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
    }

    BackHandler(onBack = close)
    Sheet("助手与模型", "关闭", close, {
        PlainButton("保存", if (isSame) Spark.colors.muted else Spark.colors.accent) {
            if (isSame) return@PlainButton
            changed()
            val problem = assistant.save(entry, key)
            if (problem == null) fill(provider)
            note = Assistant.Test(problem == null, problem ?: "已保存。")
            if (problem == null) saved()
        }
    }) {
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
            Meta("小结和整理稿都用这个模型。用到时，会把相关文章的正文或节目的文字稿发给这个模型服务。Spark 不会自动换成别的。")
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
    }
    if (removing) AlertDialog({ removing = false }, { PlainButton("删除", Spark.colors.warm) { removing = false; assistant.removeKey(provider); fill(provider) } }, containerColor = Spark.colors.paper,
                              dismissButton = { PlainButton("取消") { removing = false } }, title = { Text("删除 ${provider.title} 的密钥？") }, text = { Text("以后要用这个服务，需要重新填写。") })
}

/** A few choices beside each other, over as many lines as they need. */
@Composable
private fun <T> Pills(choices: List<Pair<T, String>>, chosen: T, choose: (T) -> Unit) =
    FlowRow(Modifier.selectableGroup(), Arrangement.spacedBy(8.dp)) {
        choices.forEach { (value, name) ->
            val on = value == chosen
            Box(Modifier.heightIn(min = 48.dp).selectable(on, role = Role.RadioButton) { choose(value) }.padding(vertical = 5.dp).clip(RoundedCornerShape(8.dp))
                    .background(if (on) Spark.colors.control else Spark.colors.soft).heightIn(min = 38.dp).padding(horizontal = 12.dp), Alignment.Center) {
                Text(name, color = if (on) Spark.colors.onControl else Spark.colors.ink, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal)
            }
        }
    }
