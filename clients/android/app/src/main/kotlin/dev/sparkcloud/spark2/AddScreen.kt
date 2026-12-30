package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LinkText
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.NoteDraft
import dev.sparkcloud.spark2.core.SparkText
import kotlinx.coroutines.launch

/** 「收录」: a web page, a note or files of the phone. */
@Composable
fun AddScreen(connection: Connection, place: Place, note: NoteDraft) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var incoming by remember { mutableStateOf<Incoming?>(null) }
    var link by rememberSaveable { mutableStateOf("") }
    /** The address of the form that is open. */
    var asked by rememberSaveable { mutableStateOf<String?>(null) }
    var words by remember { mutableStateOf(note.text) }
    var problem by remember { mutableStateOf<String?>(null) }
    var saving by remember { mutableStateOf(false) }
    val close = {
        place.over = null
        // Files that are still being read must not come up the next time.
        place.picked = null
    }
    val back = {
        incoming = null
        asked = null
    }
    LaunchedEffect(asked) { asked?.let { if (incoming?.address != it) incoming = Incoming.of(it, "", emptyList(), context) } }
    // They arrive in the window, because Spark may be ended while the person chooses.
    LaunchedEffect(place.picked) {
        val uris = place.picked ?: return@LaunchedEffect
        incoming = Incoming.of("", "", uris, context)
        asked = null
        place.picked = null
    }
    BackHandler { if (incoming != null) back() else close() }
    val linkFocus = remember { FocusRequester() }
    val noteFocus = remember { FocusRequester() }
    LaunchedEffect(Unit) {
        when (place.want) { Place.Want.LINK -> linkFocus.requestFocus(); Place.Want.NOTE -> noteFocus.requestFocus(); else -> Unit }
        place.want = null
    }
    val chosen = incoming
    Sheet("收录", "关闭", close) {
        if (chosen != null) {
            CollectForm(connection, chosen, close = back) { close(); tell(context, if (chosen.address != null) "已存进本机资料库，正在取正文" else "已存进本机资料库") }
            return@Sheet
        }
        if (place.picked != null) { Working("正在读取文件…"); return@Sheet }
        problem?.let { Note(it) }
        Part {
            Text("网页", fontWeight = FontWeight.SemiBold)
            Field(link, { link = it; problem = null }, "网页地址", Modifier.focusRequester(linkFocus), hint = "https://…", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
            PlainButton("收录网页", if (link.isBlank()) Spark.colors.muted else Spark.colors.accent) {
                if (link.isBlank()) return@PlainButton
                val address = LinkText.typed(link)
                if (address == null) problem = "没有看懂这个地址。请粘贴完整的网页链接。"
                else asked = address
            }
        }
        Part {
            Text("随手记", fontWeight = FontWeight.SemiBold)
            Field(words, {
                words = it
                problem = if (note.set(it)) null else "正在写的内容没有存进这台手机，请先不要离开。"
            }, "随手记", Modifier.focusRequester(noteFocus), hint = "想到什么写什么，第一行会作为标题", lines = 14, locked = saving)
            PlainButton(if (saving) "正在存…" else "存下", if (!SparkText.hasVisibleText(words) || saving) Spark.colors.muted else Spark.colors.accent) {
                if (!SparkText.hasVisibleText(words) || saving) return@PlainButton
                saving = true
                scope.launch {
                    try {
                        connection.collect(Clip(NoteDraft.title(words).ifEmpty { "随手记" }, text = words))
                        note.set("")
                        close()
                        tell(context, "已存进本机资料库")
                    } catch (failed: LocalLibrary.Problem) {
                        problem = failed.words
                        saving = false
                    }
                }
            }
        }
        Part {
            Text("文件", fontWeight = FontWeight.SemiBold)
            Meta("图片和 PDF 作为附件，文本和 Markdown 成为正文；单独一份 PDF 会取出文字，记成论文。一次最多32个，合计不超过 10 MB。")
            PlainButton("选择文件") { place.pick() }
        }
        Meta("在浏览器或其他应用里点「分享」，再选「Spark」，也能存进来。")
    }
}

@Composable
private fun Part(content: @Composable ColumnScope.() -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(8.dp), content = content)

/** Changes the title and the text. */
@Composable
fun EditorScreen(connection: Connection, id: String, saved: (String) -> Unit, page: ReaderPage? = null, service: Connection? = null, close: () -> Unit) {
    val paired by (LocalContext.current.applicationContext as SparkApp).session.connection.collectAsStateWithLifecycle()
    val editor = remember(id, connection, page, service, paired.takeIf { page != null || service != null }) {
        when {
            page != null -> page.serviceEditor()
            service != null -> service.serviceDraftEditor(id)
            else -> connection.editor(id)
        }
    }
    if (editor == null) {
        LaunchedEffect(Unit) { close() }
        return
    }
    val state by editor.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var leaving by remember { mutableStateOf(false) }
    var unshare by remember { mutableStateOf(false) }
    LaunchedEffect(editor) { editor.open() }
    LaunchedEffect(state.saved) { state.saved?.let(saved) }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { editor.keep() }
    DisposableEffect(editor) { onDispose { editor.keep() } }
    val leave = { if (editor.isChanged) leaving = true else close() }
    BackHandler(onBack = leave)
    Sheet("编辑", "取消", leave, if (!state.ready || state.conflict || state.sourceMissing) null else ({
        // Above the keyboard, whatever the length of the text.
        PlainButton(if (state.saving) "正在保存…" else "保存", if (state.saving) Spark.colors.muted else Spark.colors.accent) { if (!state.saving) { if (state.shared) unshare = true else scope.launch { editor.save() } } }
    })) {
        state.problem?.let { Note(it) }
        if (!state.ready) { if (state.problem == null) Working("正在读取…"); return@Sheet }
        if (state.attachmentWarning) Note("草稿未备份附件。若服务原文被删除或附件改变，重启后可能只能恢复正文。")
        if (state.resumed) Note("这是上次没有保存的修改。", "放弃，重新读取") { editor.discard(); scope.launch { editor.open() } }
        if (state.sourceMissing) {
            PlainButton(if (state.copyNeedsTextOnly) "只另存正文到本机" else "将草稿另存到本机") {
                scope.launch { editor.saveCopy(textOnly = state.copyNeedsTextOnly) }
            }
        }
        if (state.conflict && !state.sourceMissing) Panel {
            Text("这篇在你编辑时有了新内容，没有直接覆盖。可以把你的修改另存一篇，或放弃修改看最新内容。")
            state.baseRevision?.let { Meta("草稿基于服务版本 $it") }
            state.latest?.let { latest ->
                Meta("服务当前版本 ${latest.rev} · ${latest.title}")
                Text(latest.body)
            }
            if (state.copyNeedsTextOnly) {
                PlainButton("只另存正文到本机") { scope.launch { editor.saveCopy(textOnly = true) } }
            } else {
                PlainButton("另存为新的一篇") { scope.launch { editor.saveCopy() } }
            }
            PlainButton("放弃我的修改", Spark.colors.warm) { editor.discard(); scope.launch { editor.open() } }
        }
        Field(state.title, { editor.change(title = it) }, "标题", hint = "标题", locked = state.saving)
        Field(state.body, { editor.change(body = it) }, "正文", hint = "正文，支持 Markdown", lines = 18, locked = state.saving)
    }
    if (unshare) Question({ unshare = false }, {
        PlainButton("停止共享并保存") { unshare = false; scope.launch { editor.save(confirmUnshare = true) } }
    }, { PlainButton("返回") { unshare = false } }, { Text("保存后停止共享？") }, {
        Text("保存修改后，此版本仅你可见。")
    })
    if (leaving) Question({ leaving = false }, { PlainButton("留着，下次继续") { leaving = false; if (editor.keep()) close() } },
                             dismissButton = { PlainButton("放弃修改", Spark.colors.warm) { leaving = false; editor.discard(); close() } },
                             title = { Text("修改还没有保存") }, text = { Text("可以留着草稿，下次编辑这篇时接着改。") })
}

@Composable
fun TrashScreen(connection: Connection, place: Place) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<LocalLibrary.Trashed>?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf<LocalLibrary.Trashed?>(null) }
    var round by remember { mutableIntStateOf(0) }
    val close = { place.over = null }
    BackHandler(onBack = close)
    LaunchedEffect(round) { try { items = connection.trash() } catch (failed: LocalLibrary.Problem) { problem = failed.words } }
    Sheet("废纸篓", "关闭", close) {
        problem?.let { Note(it) }
        val now = items
        if (now == null) { if (problem == null) Working("正在读取…"); return@Sheet }
        if (now.isEmpty()) Meta("废纸篓是空的。") else Meta("这里的内容不会自动删除，搜索和书架里看不到。")
        now.forEach { item ->
            Panel {
                Text(item.title, fontWeight = FontWeight.Medium)
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    PlainButton("恢复") { scope.launch { problem = connection.setArchived(item.id, false); if (problem == null) tell(context, "已恢复到书架"); round += 1 } }
                    PlainButton("彻底删除", Spark.colors.warm) { deleting = item }
                }
            }
        }
    }
    deleting?.let { item ->
        Question({ deleting = null }, { PlainButton("彻底删除", Spark.colors.warm) { deleting = null; scope.launch { problem = connection.deleteForever(item.id); round += 1 } } },
                    dismissButton = { PlainButton("取消") { deleting = null } },
                    title = { Text("彻底删除「${item.title.take(40)}」？") }, text = { Text("正文、附件、划线和笔记都会从这台手机上删除，不能恢复。") })
    }
}
