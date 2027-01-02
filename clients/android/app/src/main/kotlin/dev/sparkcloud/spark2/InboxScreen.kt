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
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Inbox
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.WebAddress
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun InboxScreen(session: MobileSession, place: Place) {
    val inbox = session.inbox ?: return
    val connection by session.connection.collectAsStateWithLifecycle()
    val rows by inbox.rows.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var selected by rememberSaveable { mutableStateOf<String?>(null) }
    val row = rows.firstOrNull { it.id == selected }
    var adding by rememberSaveable { mutableStateOf(false) }
    var loadedDraft by rememberSaveable { mutableStateOf<String?>(null) }
    var draft by remember(row, connection) { mutableStateOf<Inbox.Draft?>(null) }
    var title by rememberSaveable { mutableStateOf("") }
    var text by rememberSaveable { mutableStateOf("") }
    var address by rememberSaveable { mutableStateOf("") }
    var preview by remember(connection, selected) { mutableStateOf<Inbox.Preview?>(null) }
    var working by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    val back = {
        when {
            adding -> adding = false
            selected != null -> { selected = null; loadedDraft = null }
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

    LaunchedEffect(inbox, connection) {
        try { inbox.refresh() }
        catch (stopped: CancellationException) { throw stopped }
        catch (_: Exception) { problem = "收件箱暂时读不出来。" }
    }
    LaunchedEffect(row, connection) {
        row?.takeIf { it.readable }?.let {
            try {
                val loaded = inbox.draft(it) ?: return@LaunchedEffect
                draft = loaded
                val version = "${it.id}:${it.revision}"
                if (loadedDraft != version) {
                    title = loaded.title
                    text = loaded.body
                    loadedDraft = version
                }
            } catch (stopped: CancellationException) { throw stopped }
            catch (_: Exception) { problem = "草稿或附件暂时读不出来。" }
        }
    }
    var exportId by rememberSaveable { mutableStateOf<String?>(null) }
    var exportRevision by rememberSaveable { mutableIntStateOf(0) }
    val export = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { uri ->
        val id = exportId
        val revision = exportRevision
        exportId = null
        if (uri != null && id != null) act {
            inbox.refresh()
            val value = checkNotNull(inbox.rows.value.firstOrNull { it.id == id && it.revision == revision })
            inbox.export(value) { checkNotNull(context.contentResolver.openOutputStream(uri)) }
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
                            !row.readable -> "提交记录暂不可读"
                            row.target == "local" -> "已收录到本机"
                            row.sent -> "已提交"
                            row.pending -> "待核对回执"
                            else -> "本机草稿"
                        })
                        if (draft != null && row.readable && !row.sent && !row.pending) {
                            Field(title, { title = it }, "标题", hint = "标题")
                            Field(text, { text = it }, "正文", hint = "正文", lines = 5)
                            if (title != draft?.title || text != draft?.body) PlainButton("保存草稿") {
                                act { inbox.edit(row, title.trim(), text) }
                            }
                        }
                        draft?.let { item ->
                            if (item.files.isNotEmpty()) Meta(item.files.joinToString("、") { it.name })
                            PlainButton("导出正文和附件") { exportId = row.id; exportRevision = row.revision; export.launch("Spark-inbox.zip") }
                            if (!working && row.readable && !row.sent && !row.pending) PlainButton("存进本机资料库") {
                                act { inbox.keepLocally(row) }
                            }
                        }
                        val service = connection
                        val unchanged = row.pending || (title == draft?.title && text == draft?.body)
                        if (service != null && row.readable && !row.sent && unchanged && !working) {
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
                            Meta(if (!choice.readable) "请稍后重试" else if (choice.sent) "已提交" else if (choice.pending) "待核对回执" else "本机草稿")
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
                terms.remaining <= 0 -> "今天的任务次数已用完。"
                !allowed -> "当前服务条件不支持手机提交。"
                else -> "只取字幕，结果仅自己可见。剩余${terms.remaining}次。" +
                    (terms.ownModel?.let { "${SparkText.spaced("使用", listOfNotNull(terms.provider, it).joinToString(" / "))}，费用由模型服务商向你收取。" } ?: "无需付费模型。")
            })
        })
    }
}
