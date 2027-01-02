package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.WebAddress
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
import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.focusProperties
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
        place.over = (place.over as? Place.Over.DetailAdd)?.parent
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
    var composing by rememberSaveable { mutableStateOf(place.want == Place.Want.NOTE) }
    var stored by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) {
        when (place.want) { Place.Want.LINK -> linkFocus.requestFocus(); Place.Want.NOTE -> noteFocus.requestFocus(); else -> Unit }
        place.want = null
    }
    var studyPlaylist by rememberSaveable { mutableStateOf(false) }
    var episodeUrl by rememberSaveable { mutableStateOf("") }
    val direct by rememberSaveable { mutableStateOf(place.want == Place.Want.EPISODE) }
    var episode by rememberSaveable { mutableStateOf(direct) }
    var show by rememberSaveable { mutableStateOf("") }
    var title by rememberSaveable { mutableStateOf("") }
    var preview by rememberSaveable { mutableStateOf(false) }
    val receipt = stored
    if (receipt != null) {
        BackHandler(onBack = close)
        CapturePanel("已收录这一期", close) {
            Text(title, style = Spark.body)
            Meta("已放入「播客 / " + show + "」。正文读取状态可在阅读页查看。")
            SaveButton("阅读这期", true) { close(); place.show(ShelfItem.Key(ResourceKind.DOC, receipt)) }
            PlainLink("查看单集收录") { close(); place.openSingles() }
        }
        return
    }
    if (episode) {
        val leave = { if (!saving) { if (preview) preview = false else if (direct) close() else { episode = false; problem = null } } }
        androidx.activity.compose.BackHandler(onBack = leave)
        CapturePanel(if (preview) "确认收录这一期" else "收录播客单集", leave) {
            problem?.let { Note(it) }
            if (!preview) {
                val subscriptions = session.subscriptions
                val address = episodeUrl
                LaunchedEffect(address) {
                    val video = WebAddress.video(address) ?: return@LaunchedEffect
                    val name = subscriptions?.videoName(video) ?: return@LaunchedEffect
                    if (title.isBlank()) title = name.title
                    if (show.isBlank()) show = name.channel
                }
                Meta("只收录这一期，不会自动订阅节目。")
                Field(episodeUrl, { episodeUrl = it; problem = null }, "单集链接", hint = "https://…")
                Field(show, { show = it }, "节目名称", hint = "填写所属节目")
                Field(title, { title = it }, "单集标题", hint = "填写这一期的标题")
                Toggle("加入「零星学习」", "仅在本机播放列表中归类，不会订阅节目。", studyPlaylist) { studyPlaylist = it }
                SaveButton("预览", true) {
                    val address = LinkText.typed(episodeUrl)
                    if (address == null || !WebAddress.shareable(address) || show.isBlank() || title.isBlank()) problem = "请填写完整的单集网址、节目名称和标题。"
                    else { episodeUrl = address; problem = null; preview = true }
                }
            } else {
                var existing by remember(episodeUrl) { mutableStateOf<ShelfItem?>(null) }
                var checked by remember(episodeUrl) { mutableStateOf(false) }
                val library = session.library
                var retry by remember { mutableStateOf(0) }
                LaunchedEffect(library, episodeUrl, retry) {
                    problem = null
                    try {
                        existing = library?.known(episodeUrl)
                        checked = library != null
                        if (!checked) problem = "资料库尚未打开。"
                    } catch (failed: LocalLibrary.Problem) { problem = failed.words }
                }
                if (!checked) {
                    if (problem == null) Working("正在检查资料库…") else PlainButton("重试") { retry++ }
                    return@CapturePanel
                }
                existing?.let { item ->
                    BrainLine(item.title)
                    Meta("这个链接已经在资料库中。")
                    PlainButton(if (item.category == "播客") "打开已有单集" else "打开已有资料") {
                        close()
                        place.show(item.key)
                    }
                    return@CapturePanel
                }
                BrainLine(title)
                Meta(show)
                Meta(episodeUrl)
                if (studyPlaylist) Meta("播放列表 · 零星学习")
                Meta("只收录这一期，不会订阅节目。标题和节目名采用你的填写内容。")
                SaveButton(if (saving) "正在收录…" else "确认收录", !saving) {
                    if (!saving) {
                        saving = true
                        scope.launch {
                            try {
                                existing = library?.known(episodeUrl)
                                if (existing == null) {
                                    stored = connection.collect(Clip(title.trim(), episodeUrl, podcast = show.trim(), studyPlaylist = studyPlaylist))
                                }
                            } catch (failed: LocalLibrary.Problem) { problem = failed.words }
                            finally { saving = false }
                        }
                    }
                }
            }
        }
        return
    }
    if (composing) {
        val dismiss = { if (!saving) { composing = false; problem = null } }
        BackHandler(onBack = dismiss)
        CapturePanel("随手记", dismiss) {
            problem?.let { Note(it) }
            Field(words, {
                words = it
                problem = if (note.set(it)) null else "正在写的内容没有存进这台手机，请先不要离开。"
            }, "随手记", Modifier.focusRequester(noteFocus).heightIn(min = 112.dp), hint = "此刻的想法", lines = 6, locked = saving)
            SaveButton(if (saving) "正在存…" else "存到书架", SparkText.hasVisibleText(words) && !saving) {
                if (!SparkText.hasVisibleText(words) || saving) return@SaveButton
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
        return
    }
    val chosen = incoming
    Sheet("收录", "关闭", close) {
        if (chosen != null) {
            CollectForm(connection, chosen, close = back) { close(); tell(context, if (chosen.linkOnly) "已存进本机资料库，正在取正文" else "已存进本机资料库") }
            return@Sheet
        }
        if (place.picked != null) { Working("正在读取文件…"); return@Sheet }
        problem?.let { Note(it) }
        Part {
            Text("网页", fontWeight = FontWeight.Medium)
            Field(link, { link = it; problem = null }, "网页地址", Modifier.focusRequester(linkFocus), hint = "https://…", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
            PlainButton("收录网页", if (link.isBlank()) Spark.colors.muted else Spark.colors.accent) {
                if (link.isBlank()) return@PlainButton
                val address = LinkText.typed(link)
                if (address == null) problem = "没有看懂这个地址。请粘贴完整的网页链接。"
                else asked = address
            }
        }
        if (connection.isLocal) PlainButton("收录播客单集") { episode = true; problem = null }
        PlainButton("新建随手记") { composing = true; problem = null }
        PlainButton("添加订阅") { place.want = Place.Want.FEED; place.over = Place.Over.Feeds() }
        Part {
            Text("文件", fontWeight = FontWeight.Medium)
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

@Composable
internal fun CapturePanel(title: String, close: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize().imePadding()) {
        val wide = maxWidth >= 600.dp
        val panel = remember { FocusRequester() }
        LaunchedEffect(panel) {
            androidx.compose.runtime.withFrameNanos { }
            panel.requestFocus()
        }
        Box(Modifier.matchParentSize().background(Color(0x550A101E)).clickable(onClickLabel = "关闭", onClick = close))
        Column(Modifier.align(if (wide) Alignment.Center else Alignment.BottomCenter)
            .focusRequester(panel).focusProperties { onExit = { cancelFocusChange() } }.focusGroup()
            .widthIn(max = if (wide) 510.dp else 560.dp).heightIn(max = if (wide) maxHeight * .91f else (maxHeight - 48.dp).coerceAtLeast(0.dp)).fillMaxWidth().pointerInput(Unit) {}
            .background(Spark.colors.paper, if (wide) RoundedCornerShape(23.dp) else RoundedCornerShape(topStart = 23.dp, topEnd = 23.dp))
            .navigationBarsPadding().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp, vertical = 12.dp),
            Arrangement.spacedBy(12.dp)) {
            BrainLine(title, "关闭", run = close)
            content()
        }
    }
}

@Composable
internal fun ImportPaper(connection: Connection, place: Place, request: Place.Over.PaperImport) {
    val context = LocalContext.current
    val close = { place.over = null }
    BackHandler(onBack = close)
    var issue by remember(request) { mutableStateOf<String?>(null) }
    val library = session.library
    val scope = rememberCoroutineScope()
    var known by remember(request) { mutableStateOf<dev.sparkcloud.spark2.core.ShelfItem?>(null) }
    var incoming by remember(request) { mutableStateOf<Incoming?>(null) }
    LaunchedEffect(request) {
        val uri = request.uri ?: return@LaunchedEffect
        val selected = Incoming.of("", "", listOf(uri), context)
        val file = selected.files.singleOrNull()
        if (!selected.isPaper || file == null || !file.isPdf) {
            issue = "无法读取这份 PDF。请选择不超过 10 MB 的 PDF 文件。"
            return@LaunchedEffect
        }
        try {
            known = library?.existingPaper(file)
            if (known != null) return@LaunchedEffect
            val title = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                try { PdfText.open(context, file.data)?.use { it.title.trim().take(120) } }
                catch (_: java.io.IOException) { null }
                catch (_: RuntimeException) { null }
            }
            if (title == null) issue = "文件已损坏或设有密码，请选择可打开的 PDF。"
            else incoming = Incoming(title.ifBlank { "未命名论文" }, files = selected.files)
        } catch (e: LocalLibrary.Problem) { issue = e.words }
    }
    CapturePanel("导入论文 PDF", close) {
        val selected = incoming
        when {
            !connection.isLocal -> Note("请先打开本机资料库。")
            known != null -> known?.let { row ->
                Text(row.title, style = Spark.body)
                Meta("资料库中已有相同文件。")
                PlainButton("打开已有 PDF") {
                    row.pdfName?.let { place.over = Place.Over.File(connection.page(row), it) }
                }
            }
            selected != null -> CollectForm(connection, selected, close, name = null) { id ->
                scope.launch {
                    val item = connection.row(dev.sparkcloud.spark2.core.ShelfItem.Key(dev.sparkcloud.spark2.core.ResourceKind.DOC, id))
                    if (place.over !== request) return@launch
                    val name = item?.pdfName
                    if (name == null) {
                        incoming = null
                        issue = "论文已收录，暂时无法打开原页。请从书架重试。"
                    } else place.over = Place.Over.File(connection.page(item), name)
                }
            }
            request.uri != null && issue == null -> Working("正在读取文件…")
            else -> {
                Meta("保存原始 PDF 和可提取的文字。导入后打开原页。")
                issue?.let { Note(it) }
                PlainButton("选择 PDF 文件") {
                    try { place.pickPaper() }
                    catch (_: android.content.ActivityNotFoundException) { issue = "未找到文件选择器。" }
                }
            }
        }
    }
}
