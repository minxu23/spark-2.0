package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Inbox
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.WebAddress
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
internal fun InboxScreen(session: MobileSession, place: Place) {
    val inbox = session.inbox ?: return
    val connection by session.connection.collectAsStateWithLifecycle()
    val rows by inbox.rows.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var selected by remember { mutableStateOf<String?>(null) }
    val row = rows.firstOrNull { it.id == selected }
    var adding by remember { mutableStateOf(false) }
    var draft by remember { mutableStateOf<Inbox.Draft?>(null) }
    var title by remember { mutableStateOf("") }
    var text by remember { mutableStateOf("") }
    var address by remember { mutableStateOf("") }
    var preview by remember(connection, selected) { mutableStateOf<Inbox.Preview?>(null) }
    var working by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val back = {
        when {
            adding -> adding = false
            selected != null -> selected = null
            else -> place.over = null
        }
        problem = null
    }
    BackHandler(!working, onBack = back)

    fun act(run: suspend () -> Unit) {
        if (working) return
        working = true
        problem = null
        scope.launch {
            try { run() }
            catch (stopped: CancellationException) { throw stopped }
            catch (_: Exception) {
                problem = "未能完成操作。请检查连接、账户及处理条件，再核对当前状态。"
            } finally { working = false }
        }
    }

    LaunchedEffect(inbox) { act { inbox.refresh() } }
    LaunchedEffect(row?.id, row?.revision) {
        draft = null
        row?.let {
            try {
                draft = inbox.draft(it)
                title = draft?.title.orEmpty()
                text = draft?.body.orEmpty()
            } catch (stopped: CancellationException) { throw stopped }
            catch (_: Exception) { problem = "草稿或附件暂时读不出来。" }
        }
    }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
        val value = draft
        if (uri != null && value != null) act {
            withContext(Dispatchers.IO) {
                val output = checkNotNull(context.contentResolver.openOutputStream(uri))
                ZipOutputStream(output).use { zip ->
                    zip.putNextEntry(ZipEntry("article.md"))
                    zip.write(("# " + value.title + "\n\n" + value.body).toByteArray())
                    zip.closeEntry()
                    value.files.forEachIndexed { index, file ->
                        val name = file.name.substringAfterLast('/').substringAfterLast('\\').ifBlank { "file" }
                        zip.putNextEntry(ZipEntry("attachments/${index + 1}-$name"))
                        zip.write(file.data)
                        zip.closeEntry()
                    }
                }
            }
        }
    }

    SheetFrame("收件箱", if (row != null || adding) "返回" else "关闭", { if (!working) back() }, {
        if (row == null && !adding && !working) PlainButton("新建") {
            title = ""; text = ""; address = ""; adding = true
        }
    }) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            item {
                if (working) Working("正在处理…")
                problem?.let { Note(it) }
            }
            when {
                adding -> item {
                    Panel {
                        Field(title, { title = it }, "标题", hint = "标题")
                        Field(address, { address = it }, "网页或节目链接", hint = "网页或节目链接")
                        Field(text, { text = it }, "正文", hint = "正文", lines = 5)
                        SaveButton("保存草稿", !working && (text.isNotBlank() || WebAddress.host(address) != null)) {
                            act {
                                val url = address.trim().takeIf { it.isNotBlank() }
                                check(url == null || WebAddress.host(url) != null)
                                selected = inbox.collect(Clip(title.trim().ifEmpty { url?.let(WebAddress::host) ?: "随手记" }, url, text.trim()))
                                adding = false
                            }
                        }
                    }
                }
                row != null -> item {
                    Panel {
                        Text(row.title)
                        row.address?.let { Meta(it) }
                        Meta(when {
                            row.sent -> "已提交"
                            row.pending -> "待核对回执"
                            else -> "本机草稿"
                        })
                        if (draft != null && !row.sent && !row.pending) {
                            Field(title, { title = it }, "标题", hint = "标题")
                            Field(text, { text = it }, "正文", hint = "正文", lines = 5)
                            if (title != draft?.title || text != draft?.body) PlainButton("保存草稿") {
                                act { inbox.edit(row, title.trim(), text) }
                            }
                        }
                        draft?.let { item ->
                            if (item.files.isNotEmpty()) Meta(item.files.joinToString("、") { it.name })
                            PlainButton("导出正文和附件") { export.launch("Spark-inbox.zip") }
                        }
                        val service = connection
                        val unchanged = row.pending || (title == draft?.title && text == draft?.body)
                        if (service != null && !row.sent && unchanged && !working) {
                            PlainButton(if (row.pending) "核对回执" else "预览提交为资料") {
                                act { preview = inbox.preview(service, row, episode = false) }
                            }
                            if (!row.pending && row.video != null && service.tasks.available) PlainButton("预览节目任务") {
                                act { preview = inbox.preview(service, row, episode = true) }
                            }
                        }
                    }
                }
                else -> {
                    if (rows.isEmpty() && !working) item { Meta("暂时没有草稿。可新建，或从系统分享菜单放入。") }
                    items(rows, key = { it.id }) { choice ->
                        Panel {
                            PlainButton(choice.title) { preview = null; problem = null; selected = choice.id }
                            Meta(if (choice.sent) "已提交" else if (choice.pending) "待核对回执" else "本机草稿")
                        }
                    }
                }
            }
        }
    }
    preview?.let { offer ->
        val terms = offer.episode
        val allowed = terms == null || terms.acceptable
        Question({ preview = null }, {
            if (allowed && !working) PlainButton("确认提交") {
                val service = connection ?: return@PlainButton
                preview = null
                act { inbox.submit(service, offer) }
            }
        }, { PlainButton("返回") { preview = null } }, { Text(offer.label) }, {
            Text(when {
                terms == null -> "新建一篇只有你能看的资料。"
                !allowed -> "当前服务条件不支持手机提交。"
                else -> "只取字幕，结果仅自己可见。剩余 ${terms.remaining} 次。" +
                    (terms.ownModel?.let { "使用 $it，费用由模型服务商向你收取。" } ?: "无需付费模型。")
            })
        })
    }
}
