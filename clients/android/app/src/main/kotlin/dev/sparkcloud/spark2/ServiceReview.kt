package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import kotlinx.coroutines.launch

@Composable
internal fun SyncedDiscussions(connection: Connection, place: Place) = key(connection) {
    val list = remember { connection.discussions() }
    val rows by list.state.collectAsStateWithLifecycle()
    var showing by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    Column(Modifier.padding(horizontal = 21.dp)) {
        PlainButton("同步的讨论") { showing = true; scope.launch { list.load() } }
    }
    if (showing) {
        val dismiss = { if (selected != null) selected = null else showing = false }
        Question(dismiss, { PlainButton(if (selected == null) "关闭" else "返回", run = dismiss) },
            title = { Text("同步的讨论") }, text = {
                key(selected) {
                    Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                        val id = selected
                        if (id == null) {
                            rows.problem?.let { Note(it, "重试") { scope.launch { list.load() } } }
                            if (rows.loading) Working("正在读取…")
                            if (rows.value?.isEmpty() == true) Meta("在 Mac 上同步的讨论会显示在这里。")
                            rows.value?.forEach { row -> PlainButton(row.title) { selected = row.target.id } }
                        } else {
                            val detail = remember { connection.discussion(id) }
                            val state by detail.state.collectAsStateWithLifecycle()
                            LaunchedEffect(detail) { detail.load() }
                            if (state.loading) Working("正在读取…")
                            state.problem?.let { Note(it, "重试") { scope.launch { detail.load() } } }
                            state.value?.let { review ->
                                Text(review.content.title)
                                review.content.messages.forEach { message ->
                                    Meta(if (message.role == "user") "我" else "Spark")
                                    Text(message.text)
                                    message.sourceIndices.forEach { index ->
                                        SourceButton(connection, review.sources[index], "原文${index + 1}", place) { showing = false; selected = null }
                                    }
                                }
                                if (review.sources.isNotEmpty()) SectionTitle("引用的原文")
                                review.sources.forEachIndexed { i, source ->
                                    SourceButton(connection, source, "${i + 1}. " + source.quote.orEmpty().take(120), place) { showing = false; selected = null }
                                }
                            }
                        }
                    }
                }
            })
    }
}

@Composable
internal fun ServiceSources(page: ReaderPage, place: Place) {
    val answer by page.history.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var showing by remember(page) { mutableStateOf(false) }
    answer.problem?.let { Note(it, "重试") { scope.launch { page.history.load() } } }
    answer.value?.takeIf { it.rev == page.state.value.document?.rev }?.let { report ->
        if (report.sources.isNotEmpty()) PlainButton("引用的原文 ${report.sources.size} 篇") { showing = !showing }
        if (showing) report.sources.forEachIndexed { i, source ->
            SourceButton(page.host, source, "${i + 1}. " + (source.title ?: "原文"), place)
        }
        report.previous?.takeIf { it.isNotBlank() && it != report.id }?.let {
            SourceButton(page.host, SourceLink(ResourceKind.DOC, it), "看上一版报告", place)
        }
    }
}

@Composable
private fun SourceButton(service: Connection, source: SourceLink, title: String, place: Place, close: (() -> Unit)? = null) {
    val scope = rememberCoroutineScope()
    var busy by remember(source) { mutableStateOf(false) }
    var failed by remember(source) { mutableStateOf(false) }
    if (!source.readable) Meta("原文已不可用")
    else if (busy) Working("正在打开…")
    else PlainButton(title + if (source.state == "changed") "（原文已变更）" else "") {
        busy = true
        scope.launch {
            try {
                val next = service.source(source)
                failed = next == null
                if (next != null && !next.hasEnded && next.key != place.open) {
                    close?.invoke()
                    place.follow(next.key)
                }
            } finally { busy = false }
        }
    }
    if (failed) Meta("原文暂时无法打开。")
}
