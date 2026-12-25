package dev.sparkcloud.spark2

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.webkit.MimeTypeMap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import dev.sparkcloud.spark2.core.ArticleFacts
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.Clipper
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Highlight
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingRecord
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.confirmPlace
import dev.sparkcloud.spark2.core.firstPoints
import dev.sparkcloud.spark2.core.leave
import java.io.File
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun ReaderScreen(connection: Connection, page: ReaderPage, place: Place, covered: Boolean, back: () -> Unit) = key(page) {
    val state by page.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val open: () -> Unit = { scope.launch { page.open() } }
    var outline by remember { mutableStateOf(false) }
    BackHandler(!covered, back)
    // Also when the app comes back, because the article may have been changed or withdrawn.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { open() }
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val owner = LocalLifecycleOwner.current
    // Another device may write about it meanwhile.
    LaunchedEffect(owner) { owner.repeatOnLifecycle(Lifecycle.State.RESUMED) { connection.sync.watch(page) } }
    DisposableEffect(page) {
        page.isOpen = true
        onDispose {
            page.isOpen = false
            session.work { page.leave() }
        }
    }
    // The editor may have stored a new text while it covered this page.
    LaunchedEffect(covered) { if (!covered) page.open() }
    LaunchedEffect(state.asksNotes, covered) { if (state.asksNotes && !covered) { page.openedNotes(); place.over = Place.Over.Notes(page) } }
    LaunchedEffect(state.asksWords, covered) { state.asksWords?.let { if (!covered) { page.openedWords(); place.over = Place.Over.Words(page, it) } } }
    Column(Modifier.fillMaxSize().background(Spark.colors.paper).statusBarsPadding()) {
        Box(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = 9.dp), Alignment.Center) {
            Box(Modifier.align(Alignment.CenterStart)) { BackButton(back) }
            if (state.sections.size > 1) Drafts(state, page)
            if (state.document != null) Row(Modifier.align(Alignment.CenterEnd)) {
                if (page.canNote) IconButton({ place.over = Place.Over.Notes(page) }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.notes), "笔记", tint = Spark.colors.accent) }
                Actions(connection, page, state, place, { outline = true }, back)
            }
        }
        val problem = state.problem
        when {
            state.document != null -> key(state.section) { Article(connection, page, state, place, { id, isNew -> place.over = Place.Over.Mark(page, id, isNew) }, open) }
            problem != null -> Page { Note(problem, "重试", open) }
            else -> Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
    if (outline) AlertDialog({ outline = false }, { PlainButton("关闭") { outline = false } }, containerColor = Spark.colors.paper, title = { Text("目录") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            state.outline.forEach { heading ->
                Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) { outline = false; page.go(state.section, heading.block) }
                        .padding(start = 14.dp * (heading.level - 1).coerceIn(0, 3)), Alignment.CenterStart) { Text(heading.title) }
            }
        }
    })
}

@Composable
private fun Actions(connection: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, outline: () -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    var menu by remember { mutableStateOf(false) }
    var listening by rememberSaveable { mutableStateOf(false) }
    val clipper = connection.clipper?.takeIf { connection.isLocal && page.item.kind == ResourceKind.DOC }
    Box {
        IconButton({ menu = true }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.more), "更多操作", tint = Spark.colors.accent) }
        DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.soft) {
            @Composable
            fun entry(name: String, run: () -> Unit) = DropdownMenuItem({ Text(name) }, { menu = false; run() })
            if (state.outline.size > 1) entry("目录", outline)
            state.original?.let { entry("打开原网页") { context.browse(it) } }
            if (clipper != null) {
                if (page.hasWebPictures) entry("把图片存到手机") { session.work { clipper.fetchPictures(page.item.id); page.open() } }
                entry("编辑") { place.over = Place.Over.Edit(page.item.id) }
            }
            if (clipper != null) session.episodes?.let { EpisodeActions(page, it, place, { listening = true }) { menu = false } }
            if (!connection.isLocal && connection.canChoose) {
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.item)) { menu = false }
            }
            // What others own is not handed on from here.
            if (connection.isLocal) {
                entry("分享文章") { state.document?.let { context.share(it.title, state.original?.let { link -> "${it.title}\n$link" } ?: "${it.title}\n\n${it.body}") } }
                if (state.notesText.isNotEmpty()) entry("分享笔记") { context.share(state.document?.title.orEmpty(), state.notesText) }
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.item), archived = back) { menu = false }
            }
        }
        if (listening) session.episodes?.let { episodes -> ListenQuestion(episodes.state.collectAsStateWithLifecycle().value.offers[page.item.id], { listening = false }) { language -> session.work { episodes.start(page.item.id, state.document?.title ?: page.item.title, language) } } }
    }
}

@Composable
private fun Drafts(state: ReaderPage.State, page: ReaderPage) =
    Row(Modifier.clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).selectableGroup()) {
        state.sections.forEach { section ->
            val chosen = section == state.section
            Box(Modifier.heightIn(min = 48.dp).selectable(chosen, role = Role.Tab) { page.show(section) }.padding(3.dp)
                    .clip(RoundedCornerShape(6.dp)).background(if (chosen) Spark.colors.soft else Spark.colors.side)
                    .heightIn(min = 42.dp).padding(horizontal = 18.dp), Alignment.Center) {
                Text(when {
                    section == ReadingSection.SUMMARY -> "小结"
                    page.item.kind == ResourceKind.JOB -> "整理稿"
                    else -> "正文"
                }, color = if (chosen) Spark.colors.accent else Spark.colors.muted, fontWeight = if (chosen) FontWeight.SemiBold else FontWeight.Medium)
            }
        }
    }

@Composable
private fun Article(connection: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, mark: (String, Boolean) -> Unit, open: () -> Unit) {
    val section = state.section
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    // The title is the first row, so every block sits one further down.
    val rows = rememberLazyListState((page.place(section) ?: -1) + 1)
    var footnote by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(rows) { snapshotFlow { rows.firstVisibleItemIndex }.collect { page.keepPlace(section, it - 1) } }
    // Only once the person has moved, because a short article shows its end at once.
    LaunchedEffect(rows, state.document?.rev) {
        snapshotFlow { rows.isScrollInProgress }.first { it }
        snapshotFlow { !rows.canScrollForward }.first { it }
        page.reachedEnd()
    }
    LaunchedEffect(state.jump) { state.jump?.takeIf { it.section == section }?.let { rows.scrollToItem(it.row + 1); page.followed(it) } }
    LaunchedEffect(state.document?.rev) { page.loadPictures() }
    val touch = remember(page) {
        val links: (String) -> Unit = { context.browse(it) }
        BlockTouch({ path, from ->
            TextTouch({ start, end, writes ->
                val before = page.state.value.highlights.map { it.id }
                val id = page.highlight(path, from + start, from + end)
                if (id == null) tell(context, "没有存下这处划线，请重新选择。") else if (writes) mark(id, id !in before)
            }, { mark(it, false) }, links, { footnote = it })
        }, links) { name, data -> context.lend(name, data) }
    }
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    LazyColumn(Modifier.fillMaxSize(), rows, PaddingValues(start = 21.dp, end = 21.dp, bottom = 60.dp + bottom),
               horizontalAlignment = Alignment.CenterHorizontally) {
        item {
            Column(Modifier.widthIn(max = 666.dp).fillMaxWidth().padding(top = 16.dp, bottom = 24.dp), Arrangement.spacedBy(10.dp)) {
                val document = state.document
                SelectionContainer { Heading(document?.title ?: page.item.title, Spark.title.copy(fontSize = 27.sp, lineHeight = 38.sp)) }
                val facts = state.facts
                Meta(listOfNotNull(page.item.source?.ifEmpty { null } ?: page.item.kind.title, facts.author?.takeIf { it != page.item.source },
                                   facts.published?.let(::dayText) ?: ("更新于 " + dayText(document?.updated ?: page.item.updated)), facts.seconds?.let(ArticleFacts::duration)).joinToString(" · "))
                state.problem?.let { Note(it, "重试", open) }
                Trouble(page)
                if (connection.isLocal && page.item.kind == ResourceKind.DOC) {
                    Clipping(connection, page)
                    session.episodes?.let { EpisodeBar(page, it, place) }
                }
                if (state.current.isEmpty()) Note("这份资料没有可读的文字。")
            }
        }
        itemsIndexed(state.lines) { _, line ->
            val path = remember(line) { listOf(line.block) }
            Box(Modifier.widthIn(max = 666.dp).fillMaxWidth()) {
                val part = line.part
                if (part == null) state.current.getOrNull(line.block)?.let { BlockView(it, path, page, state, touch) } else PartView(part, path, page, state, touch)
            }
        }
    }
    footnote?.let { label ->
        AlertDialog({ footnote = null }, { PlainButton("关闭") { footnote = null } }, containerColor = Spark.colors.paper, title = { Text("注释 $label") },
                    text = { SelectionContainer(Modifier.verticalScroll(rememberScrollState())) { Text(state.footnote(label)?.let(ArticleText::plain) ?: "文中没有这条注释。") } })
    }
}

/** What is still missing of a page that was collected here. */
@Composable
private fun Clipping(connection: Connection, page: ReaderPage) {
    val clipper = connection.clipper ?: return
    val id = page.item.id
    val states by clipper.states.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    LaunchedEffect(page) { clipper.look(id) }
    val now = states[id] ?: return
    // The text came in while the page was open.
    LaunchedEffect(now.step, now.fetching) { if (now.step == Clipper.State.Step.READY && !now.fetching) page.open() }
    when (now.step) {
        Clipper.State.Step.READING -> Working("正在取这个网页的正文…")
        Clipper.State.Step.WAITING -> Note(now.reason ?: "联网后会自动取这个网页的正文。", "现在就取") { scope.launch { clipper.retry(id) } }
        Clipper.State.Step.FAILED -> Note(now.reason ?: "没有取到正文。", "重试") { scope.launch { clipper.retry(id) } }
        Clipper.State.Step.READY -> if (now.fetching) Working("正在存图片…") else now.pictures?.let { Note(it) }
    }
}

/** Why notes are not being kept at the moment. */
@Composable
private fun Trouble(page: ReaderPage) {
    if (!page.canNote) return
    val problem by page.notesProblem.collectAsStateWithLifecycle()
    problem?.let { Note(it) }
}

@Composable
private fun LimitedField(text: String, change: (String) -> Unit, name: String, hint: String, limit: Int) = Column {
    Field(text, { change(it.firstPoints(limit)) }, name, hint = hint, lines = 12)
    val count = text.codePointCount(0, text.length)
    if (count > limit * 9 / 10) Meta("$count/$limit")
}

/** A look at the service brings nothing new into words that somebody is writing. */
@Composable
private fun Writing(page: ReaderPage) = DisposableEffect(page) {
    page.writing += 1
    onDispose { page.writing -= 1 }
}

/** Words that are being written, and that another device may change under them. */
internal class Words(kept: String) {
    var text by mutableStateOf(kept)
        private set
    /** What was typed and has not come back from the store. It arrives late, and must not take away the letters after it. */
    private val typed = ArrayDeque(listOf(kept))

    fun type(new: String) {
        text = new
        typed += new
    }

    /** Everything typed is kept at once, so what was not typed here came from elsewhere, and may hold these words already. */
    fun arrive(kept: String) {
        val place = typed.indexOf(kept)
        if (place >= 0) repeat(place) { typed.removeFirst() } else {
            typed.clear()
            type(kept)
        }
    }
}

@Composable
private fun rememberWords(key: Any?, kept: String): Words {
    val words = remember(key) { Words(kept) }
    LaunchedEffect(words, kept) { words.arrive(kept) }
    return words
}

/** The note of one highlight. Leaving in any way keeps what was written. */
@Composable
fun MarkScreen(page: ReaderPage, id: String, isNew: Boolean, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val present = state.record.highlights.firstOrNull { it.id == id }
    // Another device may take it away while somebody writes here. Then writing on brings it back.
    val highlight = remember(id, present) { present } ?: remember(id) { page.state.value.record.highlights.firstOrNull { it.id == id } }
    val words = rememberWords(id, present?.note ?: highlight?.note.orEmpty())
    Writing(page)
    var deleting by remember(id) { mutableStateOf(false) }
    val leave = {
        // It was made only for the note that was not written.
        if (isNew && words.text.isBlank()) page.removeHighlight(id)
        close()
    }
    BackHandler(onBack = leave)
    Sheet("划线", "完成", leave) {
        if (highlight == null) return@Sheet
        (state.spots[id]?.quote ?: highlight.quote)?.let { Text(it.take(600), Modifier.background(Spark.colors.mark)) }
        Trouble(page)
        if (id in state.moved) Moved(page, id)
        else trouble(state, present)?.let { Text(it, color = Spark.colors.warm) }
        LimitedField(words.text, { words.type(it); page.setNote(id, it) }, "笔记", "写下想法", Highlight.NOTE_LIMIT)
        PlainButton("删除划线", Spark.colors.warm) { if (words.text.isBlank()) { page.removeHighlight(id); close() } else deleting = true }
        if (deleting) AlertDialog({ deleting = false }, { PlainButton("删除", Spark.colors.warm) { deleting = false; page.removeHighlight(id); close() } }, containerColor = Spark.colors.paper,
                                  dismissButton = { PlainButton("取消") { deleting = false } }, title = { Text("删除这处划线？") }, text = { Text("写在这里的笔记会一起删除，不能恢复。") })
    }
}

/** What the person should look at. */
private fun trouble(state: ReaderPage.State, highlight: Highlight?): String? = when {
    highlight == null -> null
    highlight.doubled -> "两台设备都改过这条笔记，两份都留着，请核对。"
    highlight.id in state.stuck -> "这一处没能同步，只在这台手机上。"
    else -> null
}

@Composable
private fun Moved(page: ReaderPage, id: String) {
    Text("原文改过，这一处的位置变了，请核对。", color = Spark.colors.warm, style = Spark.meta)
    PlainButton("位置对，就放在这里") { page.confirmPlace(id) }
}

/** All highlights of one article with a thought about the whole. */
@Composable
fun NotesScreen(page: ReaderPage, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val reflection = rememberWords(page, state.record.reflection)
    Writing(page)
    var editing by remember(page) { mutableStateOf<String?>(null) }
    editing?.let { return MarkScreen(page, it, false) { editing = null } }
    BackHandler(onBack = close)
    Sheet("笔记", "关闭", close) {
        Trouble(page)
        LimitedField(reflection.text, { reflection.type(it); page.setReflection(it) }, "读后想法", "读后想法", ReadingRecord.REFLECTION_LIMIT)
        if (state.highlights.isEmpty()) Meta("还没有划线。长按正文里的文字，选「划线」或「写笔记」。")
        state.highlights.forEach { highlight ->
            val spot = state.spots[highlight.id]
            Panel {
                Text(spot?.quote ?: highlight.quote ?: "这处划线在新的正文里没有找到。", Modifier.background(Spark.colors.mark))
                if (highlight.note.isNotEmpty()) Text(highlight.note)
                if (spot == null) Meta("正文改过，找不到这处的位置。")
                if (highlight.id in state.moved) Moved(page, highlight.id) else trouble(state, highlight)?.let { Text(it, color = Spark.colors.warm, style = Spark.meta) }
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    if (spot != null) PlainButton("看原文") { page.go(highlight.section, spot.path.first(), spot.start); close() }
                    PlainButton(if (highlight.note.isEmpty()) "写笔记" else "改笔记") { editing = highlight.id }
                }
            }
        }
        val marks = state.document?.marks.orEmpty()
        if (marks.isNotEmpty()) SectionTitle("段落批注")
        marks.forEach { mark ->
            Panel {
                state.quote(mark)?.let { Text(it.take(300), color = Spark.colors.muted, maxLines = 4, overflow = TextOverflow.Ellipsis) }
                Text(mark.note)
            }
        }
        if (marks.isNotEmpty()) Meta("段落批注在 Mac 或网页版写下，这里只能看。")
        if (state.notesText.isNotEmpty()) PlainButton("分享全部笔记") { context.share(state.document?.title.orEmpty(), state.notesText) }
    }
}

private fun Context.start(intent: Intent, problem: String) = try { startActivity(intent) } catch (_: ActivityNotFoundException) { tell(this, problem) }

fun Context.browse(address: String) = start(Intent(Intent.ACTION_VIEW, Uri.parse(address)).addCategory(Intent.CATEGORY_BROWSABLE), "没有可以打开网页的应用。")

/** Another app takes about a megabyte at most, and longer texts would end this one. */
fun Context.share(title: String, text: String) {
    if (text.length > 100_000) return tell(this, "文字太长，不能一次分享。")
    start(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, title).putExtra(Intent.EXTRA_TEXT, text), null), "没有可以分享的应用。")
}

/** Opens one attachment in the app for it, which may read this file and nothing else. */
private fun Context.lend(name: String, data: ByteArray) = (applicationContext as SparkApp).session.work {
    val whole = name.substringAfterLast('/').ifEmpty { "file" }
    val ending = whole.substringAfterLast('.', "").take(16)
    // A name in the file system has at most 255 bytes, and a Chinese letter takes three.
    val stem = whole.removeSuffix(".$ending").let { long -> (120 downTo 0 step 5).map(long::firstPoints).first { it.toByteArray().size <= 200 } }
    val file = File(File(cacheDir, "lent"), if (ending.isEmpty()) stem else "$stem.$ending")
    val written = withContext(Dispatchers.IO) {
        try {
            file.parentFile?.run { deleteRecursively(); mkdirs() }
            file.writeBytes(data)
            true
        } catch (_: IOException) { false }
    }
    if (!written) return@work tell(this, "附件没有打开，请检查剩余空间。")
    val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "application/octet-stream"
    start(Intent(Intent.ACTION_VIEW).setDataAndType(FileProvider.getUriForFile(this, "$packageName.files", file), type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
          "手机上没有能打开这种附件的应用。")
}
