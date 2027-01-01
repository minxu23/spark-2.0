package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import kotlinx.coroutines.launch

@Composable
internal fun NoteManagement(connection: Connection) = key(connection) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    connection.store.stamp.collectAsStateWithLifecycle().value
    var busy by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    var message by remember { mutableStateOf<String?>(null) }
    Column {
        Fact(connection.title + " · 笔记与进度", "${connection.store.noted}篇有笔记")
        if (busy) Working("正在准备笔记…") else {
            if (connection.store.noted > 0) PlainButton("导出笔记") {
                busy = true
                scope.launch {
                    try {
                        val text = connection.exportNotes()
                        if (text.isEmpty()) message = "没有可导出的笔记。"
                        else context.lend("Spark笔记.md", text.toByteArray(), true)
                    } finally { busy = false }
                }
            }
            if (connection.store.canClear) PlainButton("删除这台设备上的笔记和进度", Spark.colors.warm) { confirm = true }
        }
        message?.let { Meta(it) }
        androidx.compose.material3.HorizontalDivider(color = Spark.colors.rule)
    }
    if (confirm) Question({ confirm = false }, {
        PlainButton("仅删除本机记录", Spark.colors.warm) {
            confirm = false
            message = connection.clearLocalReading() ?: "已清除本机记录。"
        }
    }, { PlainButton("取消") { confirm = false } }, { Text("删除${connection.title}的本机笔记和进度？") }, {
        Text("将清除这台设备上该资料库的划线、笔记、读后感、批注草稿和阅读进度。未同步的内容无法恢复，请先导出笔记。文章、标签、已读和星标等保留。Mac 和服务上的内容不会删除，之后同步时可能重新出现。")
    })
}

@Composable
internal fun ParagraphPanel(page: ReaderPage, state: ReaderPage.State) {
    val document = state.document ?: return
    key(page, document.rev) { ParagraphContent(page, state, document) }
}

@Composable
private fun ParagraphContent(page: ReaderPage, state: ReaderPage.State, document: ReaderDocument) {
    val notes = page.paragraphNotes
    val previous by notes.earlier.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    var editing by remember { mutableStateOf<ReadingMark?>(null) }
    var restoring by remember { mutableStateOf<EarlierNotes.Item?>(null) }
    var target by remember { mutableStateOf<ReadingMark?>(null) }
    var problem by remember { mutableStateOf<String?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(document.rev) {
        editing = null
        restoring = null
        problem = notes.load()
    }
    if (document.marks.isNotEmpty()) SectionTitle("段落批注")
    for (mark in document.marks) {
        Panel {
            state.quote(mark)?.let { Meta(it.take(300)) }
            Text(mark.note)
            if (notes.writable && !busy) PlainButton("编辑批注") { editing = mark; problem = null }
        }
    }
    val earlier = previous?.takeIf { it.rev == document.rev && notes.writable }?.items.orEmpty()
    if (earlier.isNotEmpty()) SectionTitle("改稿前的批注")
    for (note in earlier) {
        Panel {
            note.quote?.let { Meta(it.take(300)) }
            Text(note.note)
            if (!busy) {
                for (index in note.places) PlainButton(if (note.places.size == 1) "放回原段" else "放到第${index + 1}段") {
                    target = ReadingMark(note.section, index, "")
                    restoring = note
                }
                notes.current?.let { here ->
                    PlainButton("放到正在读的这一段") { target = here; restoring = note }
                }
                PlainButton("删除旧批注", Spark.colors.warm) { target = null; restoring = note }
            }
        }
    }
    if (busy) Working("正在保存批注…")
    if (editing == null) problem?.let { Text(it, color = Spark.colors.warm) }
    restoring?.let { note ->
        val destination = target
        Question({ restoring = null }, {
            PlainButton(if (destination == null) "删除" else "确认放回") {
                restoring = null
                busy = true
                scope.launch {
                    try { problem = notes.restore(note, document.rev, destination) } finally { busy = false }
                }
            }
        }, { PlainButton("取消") { restoring = null } }, { Text(if (destination == null) "删除这条旧批注？" else "确认批注位置") }, {
            Text(if (destination == null) "所有设备上都将删除，无法恢复。" else state.quote(destination).orEmpty().take(300))
        })
    }
    editing?.let { mark ->
        var words by remember(mark) { mutableStateOf(notes.draft(mark, document.rev) ?: mark.note) }
        var deleting by remember { mutableStateOf(false) }
        fun save(text: String) {
            busy = true
            deleting = false
            scope.launch {
                try {
                    problem = notes.change(mark, document.rev, text)
                    if (problem == null) editing = null
                } finally { busy = false }
            }
        }
        Question({ if (!busy) editing = null }, {
            if (!busy && deleting) PlainButton("确认删除", Spark.colors.warm) { save("") }
            else if (!busy && words.isNotBlank() && words != mark.note) PlainButton("保存") { save(words) }
        }, {
            if (!busy) PlainButton("取消") {
                if (deleting) deleting = false else { notes.keep(mark, document.rev, null); editing = null; problem = null }
            }
        }, { Text(if (deleting) "从所有设备删除此批注？" else "编辑批注") }, {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                if (!deleting) {
                    TextField(words, { if (it.codePointCount(0, it.length) <= 2000) { words = it; notes.keep(mark, document.rev, it) } },
                        enabled = !busy, minLines = 3, maxLines = 7, modifier = Modifier.fillMaxWidth())
                    if (!busy) PlainButton("删除批注", Spark.colors.warm) { deleting = true }
                }
                problem?.let { Text(it, color = Spark.colors.warm) }
            }
        })
    }
}

@Composable
internal fun ShelfOfflineEntry(connection: Connection, place: Place, unavailable: Boolean) {
    val app = LocalContext.current.applicationContext as SparkApp
    val online by app.isOnline.collectAsStateWithLifecycle()
    val entries by app.session.offline.entries.collectAsStateWithLifecycle()
    if ((!online || unavailable) && entries.isNotEmpty()) OfflinePanel(app.session, connection, place, shelf = true)
}

@Composable
internal fun OfflinePanel(session: MobileSession, service: Connection, place: Place, shelf: Boolean = false) {
    if (service.isLocal) return
    val active by session.connection.collectAsStateWithLifecycle()
    val remembered by session.remembers.collectAsStateWithLifecycle()
    if (active !== service || !remembered || !service.info.mayWrite) return
    val cache = session.offline
    val enabled by cache.on.collectAsStateWithLifecycle()
    val entries by cache.entries.collectAsStateWithLifecycle()
    val problem by cache.problem.collectAsStateWithLifecycle()
    var show by rememberSaveable(service.info.workspace, service.info.member) { mutableStateOf(false) }
    var available by remember(service) { mutableStateOf(cache.available(service)) }
    LaunchedEffect(service, enabled, entries) {
        available = cache.available(service)
        if (available) {
            val seconds = service.expires - System.currentTimeMillis() / 1000L
            kotlinx.coroutines.delay(seconds.coerceAtLeast(1) * 1000L)
            available = cache.available(service)
        }
    }
    if (shelf && !available) return
    val controls: @Composable () -> Unit = { Panel {
        if (!shelf) Toggle("离线保存我自己的文章", "打开过的服务文章保存在这台设备上，最多200篇、60 MiB。不含他人分享、服务报告和附件。关闭或断开连接会删除副本。",
            enabled, change = { cache.turn(service, it) })
        problem?.let { Meta(it) }
        if (available) {
            PlainButton(if (show && shelf) "收起离线资料" else if (shelf) "离线可读${entries.size}篇" else "已保存${entries.size}篇") { show = !show }
            if (show) entries.forEach { entry ->
                PlainButton(entry.title) {
                    if (cache.available(service)) {
                        val row = ShelfItem(ResourceKind.DOC, entry.id, entry.title, entry.rev, entry.saved, owner = service.info.member)
                        place.show(service.page(row).key)
                    }
                }
            }
        }
    } }
    if (shelf) Inset(controls) else controls()
}
