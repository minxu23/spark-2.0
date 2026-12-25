package dev.sparkcloud.spark2

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.accessibility.AccessibilityManager
import android.webkit.MimeTypeMap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.navigationBarsPadding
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
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import dev.sparkcloud.spark2.core.ArticleFacts
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Clipper
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Highlight
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingRecord
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ReadingStyle
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.confirmPlace
import dev.sparkcloud.spark2.core.firstPoints
import dev.sparkcloud.spark2.core.leave
import java.io.File
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

@Composable
fun ReaderScreen(connection: Connection, page: ReaderPage, place: Place, covered: Boolean, back: () -> Unit) = key(page) {
    val state by page.state.collectAsStateWithLifecycle()
    // The text may lie on the service, while the lists are those of this phone.
    val host = page.host
    val scope = rememberCoroutineScope()
    val open: () -> Unit = { scope.launch { page.open() } }
    var outline by remember { mutableStateOf(false) }
    var styling by rememberSaveable { mutableStateOf(false) }
    val appearance = (LocalContext.current.applicationContext as SparkApp).appearance
    BackHandler(!covered) { if (styling) styling = false else back() }
    val notes = { if (place.isRoomy) place.beside = !place.beside else place.over = Place.Over.Notes(page) }
    // Also when the app comes back, because the article may have been changed or withdrawn.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { open() }
    val session = (LocalContext.current.applicationContext as SparkApp).session
    val owner = LocalLifecycleOwner.current
    // Another device may write about it meanwhile.
    LaunchedEffect(owner) { owner.repeatOnLifecycle(Lifecycle.State.RESUMED) { host.sync.watch(page) } }
    // Who only glanced at it did not read it.
    if (host.isLocal) LaunchedEffect(owner, state.document != null) { owner.repeatOnLifecycle(Lifecycle.State.RESUMED) { delay(ReadingRecord.STAY * 1000); page.stayed() } }
    DisposableEffect(page) {
        page.isOpen = true
        onDispose {
            page.isOpen = false
            session.work { page.leave() }
        }
    }
    // The editor may have stored a new text while it covered this page.
    LaunchedEffect(covered) { if (!covered) page.open() }
    LaunchedEffect(state.asksNotes, covered) { if (state.asksNotes && !covered) { page.openedNotes(); if (place.isRoomy) place.beside = true else place.over = Place.Over.Notes(page) } }
    LaunchedEffect(state.asksWords, covered) { state.asksWords?.let { if (!covered) { page.openedWords(); place.over = Place.Over.Words(page, it) } } }
    // Until the person chooses again, because a passage was asked for that the choice hides.
    var showsBoth by remember { mutableStateOf(false) }
    val language = if (showsBoth) Bilingual.Language.BOTH else appearance.language
    val choose: (Bilingual.Language) -> Unit = { appearance.language = it; showsBoth = false }
    val dark = isNight()
    val style = appearance.style
    val colors = colors(appearance.palette, style.sheet, dark)
    if (!covered && !place.isRoomy && colors.isDark != dark) BarsOver(colors.isDark, dark, styling)
    Themed(colors) {
        CompositionLocalProvider(LocalReadingLook provides ReadingLook(style)) {
            Column(Modifier.fillMaxSize().background(Spark.colors.paper).statusBarsPadding()) {
                Row(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = 9.dp), verticalAlignment = Alignment.CenterVertically) {
                    BackButton(back)
                    val changes by connection.changes.collectAsStateWithLifecycle()
                    val versions = remember(page, changes) { connection.versions(page.key) }
                    Box(Modifier.weight(1f).horizontalScroll(rememberScrollState()), Alignment.Center) {
                        Row(horizontalArrangement = Arrangement.spacedBy(9.dp), verticalAlignment = Alignment.CenterVertically) {
                            if (versions.isNotEmpty()) Versions(versions, page.key, place::turn)
                            if (state.sections.size > 1) Drafts(state, page)
                        }
                    }
                    if (state.document != null) {
                        IconButton({ styling = !styling }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.text_size), "阅读与外观", tint = Spark.colors.accent) }
                        if (page.canNote) IconButton(notes, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.notes), "笔记", tint = Spark.colors.accent) }
                        Actions(connection, page, state, place, { outline = true }, back)
                    }
                }
                val problem = state.problem
                Box(Modifier.weight(1f).fillMaxWidth()) {
                    when {
                        state.document != null -> key(state.section) {
                            Article(host, page, state, place, language, choose, { showsBoth = true }, { id, made -> place.over = Place.Over.Mark(page, id, made) }, notes, open)
                        }
                        problem != null -> Page { Note(problem, "重试", open) }
                        else -> Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
                    }
                }
            }
        }
    }
    // In the colours of Spark, over the lower half, so that the text above shows every change.
    if (styling) Box(Modifier.fillMaxSize(), Alignment.BottomCenter) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.5f).pointerInput(Unit) {}.background(Spark.colors.paper).navigationBarsPadding()) {
            HorizontalDivider(color = Spark.colors.rule)
            Row(Modifier.fillMaxWidth().padding(horizontal = 21.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text("阅读与外观", Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold)
                PlainButton("完成") { styling = false }
            }
            Page { StyleChoices(appearance) }
        }
    }
    if (outline) Question({ outline = false }, { PlainButton("关闭") { outline = false } }, title = { Text("目录") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            state.outline(language).forEach { heading ->
                Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button) { outline = false; page.go(state.section, heading.block) }
                        .padding(start = 14.dp * (heading.level - 1).coerceIn(0, 3)), Alignment.CenterStart) { Text(heading.title) }
            }
        }
    })
}

/** The signs of the system stand on the paper of the article and must be seen there. */
@Composable
private fun BarsOver(night: Boolean, dark: Boolean, onlyTop: Boolean) {
    val view = LocalView.current
    DisposableEffect(view, night, dark, onlyTop) {
        val bars = (view.context as? Activity)?.window?.let { WindowCompat.getInsetsController(it, view) }
        bars?.isAppearanceLightStatusBars = !night
        if (!onlyTop) bars?.isAppearanceLightNavigationBars = !night
        onDispose {
            bars?.isAppearanceLightStatusBars = !dark
            bars?.isAppearanceLightNavigationBars = !dark
        }
    }
}

@Composable
private fun Actions(connection: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, outline: () -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    var menu by remember { mutableStateOf(false) }
    var listening by rememberSaveable { mutableStateOf(false) }
    val host = page.host
    val clipper = host.clipper?.takeIf { page.item.kind == ResourceKind.DOC }
    Box {
        IconButton({ menu = true }, Modifier.size(48.dp)) { Icon(painterResource(R.drawable.more), "更多操作", tint = Spark.colors.accent) }
        DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.soft) {
            @Composable
            fun entry(name: String, run: () -> Unit) = DropdownMenuItem({ Text(name) }, { menu = false; run() })
            if (state.outline.size > 1) entry("目录", outline)
            if (page.item.kind == ResourceKind.DOC) entry("附件") { place.over = Place.Over.Files(page) }
            state.original?.let { entry("打开原网页") { context.browse(it) } }
            if (clipper != null) {
                if (page.hasWebPictures) entry("把图片存到手机") { session.work { clipper.fetchPictures(page.item.id); page.open() } }
                entry("编辑") { place.over = Place.Over.Edit(page.item.id) }
            }
            if (clipper != null && session.episodes != null && state.current.isNotEmpty()) entry("追问…") { place.over = Place.Over.Ask(page.item.id) }
            if (clipper != null) session.episodes?.let { EpisodeActions(page, it, place, { listening = true }) { menu = false } }
            if (!host.isLocal && host.canChoose) {
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.listed), place) { menu = false }
            }
            // What others own is not handed on from here.
            if (host.isLocal) {
                entry("分享文章") { state.document?.let { context.share(it.title, state.original?.let { link -> "${it.title}\n$link" } ?: "${it.title}\n\n${it.body}") } }
                if (state.notesText.isNotEmpty()) entry("分享笔记") { context.share(state.document?.title.orEmpty(), state.notesText) }
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.item), place, archived = back) { menu = false }
            }
        }
        if (listening) session.episodes?.let { episodes -> ListenQuestion(episodes.state.collectAsStateWithLifecycle().value.offers[page.item.id], { listening = false }) { language -> session.work { episodes.start(page.item.id, state.document?.title ?: page.item.title, language) } } }
    }
}

@Composable
private fun Drafts(state: ReaderPage.State, page: ReaderPage) = Segments(state.sections, state.section, {
    when {
        it == ReadingSection.SUMMARY -> "小结"
        page.item.kind == ResourceKind.JOB -> "整理稿"
        else -> "正文"
    }
}, page::show)

/** The same article as this phone and as the service has it. */
@Composable
private fun Versions(all: List<Connection.Version>, now: ShelfItem.Key, turn: (ShelfItem.Key) -> Unit) = Box {
    var open by remember { mutableStateOf(false) }
    Row(Modifier.clip(CircleShape).clickable(role = Role.Button, onClickLabel = "换一个版本") { open = true }.heightIn(min = 44.dp).padding(vertical = 6.dp).clip(CircleShape).background(Spark.colors.side).heightIn(min = 32.dp).padding(horizontal = 14.dp),
        Arrangement.spacedBy(5.dp), Alignment.CenterVertically) {
        Text(all.firstOrNull { it.key == now }?.title ?: all[0].title, style = Spark.meta, fontWeight = FontWeight.SemiBold)
        Icon(painterResource(R.drawable.down), null, Modifier.size(13.dp), Spark.colors.muted)
    }
    DropdownMenu(open, { open = false }, containerColor = Spark.colors.soft) { OrderItems(all, all.firstOrNull { it.key == now }, { it?.title.orEmpty() }) { open = false; it?.let { turn(it.key) } } }
}

@Composable
private fun <T> Segments(all: List<T>, now: T, title: (T) -> String, choose: (T) -> Unit) =
    Row(Modifier.clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).selectableGroup()) {
        all.forEach { one ->
            val chosen = one == now
            Box(Modifier.heightIn(min = 48.dp).selectable(chosen, role = Role.Tab) { choose(one) }.padding(3.dp)
                    .clip(RoundedCornerShape(6.dp)).background(if (chosen) Spark.colors.soft else Spark.colors.side)
                    .heightIn(min = 42.dp).padding(horizontal = 18.dp), Alignment.Center) {
                Text(title(one), color = if (chosen) Spark.colors.accent else Spark.colors.muted, fontWeight = if (chosen) FontWeight.SemiBold else FontWeight.Medium)
            }
        }
    }

/** Whether a screen reader is on. It reads and marks one paragraph after the other, so there each stays a view of its own. */
@Composable
private fun isSpoken(): Boolean {
    val manager = LocalContext.current.getSystemService(AccessibilityManager::class.java)
    var on by remember { mutableStateOf(manager.isTouchExplorationEnabled) }
    DisposableEffect(manager) {
        val watch = AccessibilityManager.TouchExplorationStateChangeListener { on = it }
        manager.addTouchExplorationStateChangeListener(watch)
        onDispose { manager.removeTouchExplorationStateChangeListener(watch) }
    }
    return on
}

/** What the text was laid out for. Another one moves everything, and the page goes back to its place. */
private data class Layout(val look: ReadingLook, val language: Bilingual.Language, val isSpoken: Boolean, val width: Int, val fonts: Int, val scale: Float, val rev: Int?, val jumps: Int)

@Composable
private fun Article(connection: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, wanted: Bilingual.Language, choose: (Bilingual.Language) -> Unit, showBoth: () -> Unit,
                    mark: (String, List<String>) -> Unit, notes: () -> Unit, open: () -> Unit) = BoxWithConstraints(Modifier.fillMaxSize()) {
    val section = state.section
    val context = LocalContext.current
    val app = context.applicationContext as SparkApp
    val session = app.session
    val look = LocalReadingLook.current
    val density = LocalDensity.current
    val language = if (state.bilingual == null) Bilingual.Language.BOTH else wanted
    val spoken = isSpoken()
    var jumps by remember { mutableIntStateOf(0) }
    LaunchedEffect(state.jump) {
        state.jump?.takeIf { it.section == section }?.let {
            if (state.visible(it.row, language) != it.row) showBoth()
            jumps += 1
            page.followed(it)
        }
    }
    val layout = Layout(look, language, spoken, constraints.maxWidth, app.appearance.fonts.added.size, density.density * density.fontScale, state.document?.rev, jumps)
    // The list can only go to the beginning of a row, so one begins where the person was.
    val start = remember(layout) { page.place(section)?.let { state.visible(it, language) } }
    val shown = remember(layout, state.lines) { state.shown(language, start, spoken) }
    // The title is the first row, so every other one sits one further down.
    fun rowOf(line: Int?) = if (line == null || line < 0) 0 else shown.indexOfLast { it.lines.first() <= line } + 1
    val rows = rememberLazyListState(rowOf(start))
    var settled by remember { mutableStateOf(layout) }
    val focus = LocalFocusManager.current
    LaunchedEffect(layout) {
        if (settled != layout) {
            // The list would come back to a text in which something was selected.
            focus.clearFocus(force = true)
            rows.scrollToItem(rowOf(start))
            settled = layout
        }
    }
    // Where the texts of each row begin. Nothing observes it.
    val tops = remember { mutableMapOf<Int, Tops>() }
    val line = with(density) { (look.size * 1.5f).sp.roundToPx() }
    val now = rememberUpdatedState(shown)
    val isSettled = rememberUpdatedState(settled == layout)
    LaunchedEffect(rows, line) {
        snapshotFlow {
            val info = rows.layoutInfo
            // The first text that can still be read.
            val item = info.visibleItemsInfo.lastOrNull { it.offset <= line } ?: return@snapshotFlow null
            if (isSettled.value) item.index to item.offset else null
        }.collect { found ->
            val (index, offset) = found ?: return@collect
            val row = now.value.getOrNull(index - 1)
            // Below the last row comes the end of the article.
            if (index > now.value.size) return@collect
            val pieces = row?.pieces
            page.keepPlace(section, when {
                row == null -> -1
                pieces == null -> row.lines.first()
                else -> pieces[(tops[index - 1]?.find()?.indexOfLast { it + offset <= line } ?: 0).coerceIn(pieces.indices)].line
            })
        }
    }
    // Only once the person has moved, because a short article shows its end at once.
    LaunchedEffect(rows, state.document?.rev) {
        snapshotFlow { rows.isScrollInProgress }.first { it }
        snapshotFlow { rows.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0 }.first { it > now.value.size }
        page.reachedEnd()
    }
    LaunchedEffect(state.document?.rev) { page.loadPictures() }
    var footnote by remember { mutableStateOf<String?>(null) }
    var formula by remember { mutableStateOf<String?>(null) }
    var undo by remember { mutableStateOf<List<String>?>(null) }
    LaunchedEffect(undo) { if (undo != null) { delay(if (spoken) 15_000 else 5_000); undo = null } }
    val touch = remember(page) {
        val links: (String) -> Unit = { context.browse(it) }
        BlockTouch(TextTouch({ ranges, writes ->
            val before = page.state.value.highlights.mapTo(mutableSetOf()) { it.id }
            val ids = page.highlight(ranges)
            val new = ids.filter { it !in before }
            if (ids.isEmpty()) tell(context, "没有存下这处划线，请重新选择。") else if (writes) mark(ids.last(), new) else if (new.isNotEmpty()) undo = new
        }, { mark(page.state.value.joined(it)?.last?.id ?: it, emptyList()) }, links, { footnote = it }) { formula = it }, links) { place.over = Place.Over.File(page, it) }
    }
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    val column = Modifier.widthIn(max = look.style.width.dp).fillMaxWidth()
    val margin = look.style.margin.dp
    LazyColumn(Modifier.fillMaxSize(), rows, PaddingValues(start = margin, end = margin, bottom = 60.dp + bottom), horizontalAlignment = Alignment.CenterHorizontally) {
        item {
            Column(column.padding(top = 16.dp, bottom = 24.dp), Arrangement.spacedBy(10.dp)) {
                val document = state.document
                val title = look.title(1.42f)
                SelectionContainer {
                    Heading(document?.title ?: page.item.title, Spark.article.copy(
                        color = if (title.tone == Look.Tone.ACCENT) Spark.colors.accent else Spark.colors.ink, fontSize = title.size.sp, lineHeight = (title.size * 1.4f).sp,
                        fontFamily = if (title.font == ReadingStyle.SYSTEM) null else FontFamily(app.appearance.fonts.typeface(title.font))))
                }
                val facts = state.facts
                val row by produceState(page.item, page) { if (page.item.category == null) connection.row(page.item.key)?.let { value = it } }
                Meta(listOfNotNull(row.source?.ifEmpty { null } ?: row.category?.ifEmpty { null } ?: row.kind.title, facts.author?.takeIf { it != row.source },
                                   facts.published?.let(::dayText) ?: ("更新于 " + dayText(document?.updated ?: page.item.updated)), facts.seconds?.let(ArticleFacts::duration)).joinToString(" · "))
                if (state.bilingual != null) Segments(Bilingual.Language.entries, language, { it.title }, choose)
                state.problem?.let { Note(it, "重试", open) }
                Trouble(page)
                if (connection.isLocal && page.item.kind == ResourceKind.DOC) {
                    Clipping(connection, page)
                    session.episodes?.let { EpisodeBar(page, it, place) }
                    ReportSources(page, place)
                }
                if (state.current.isEmpty()) Note("这份资料没有可读的文字。")
            }
        }
        itemsIndexed(shown) { index, row ->
            Box(column) {
                val pieces = row.pieces
                val one = state.lines.getOrNull(row.lines.first())
                val part = one?.part
                val path = remember(row) { listOf(one?.block ?: 0) }
                when {
                    pieces != null -> RunView(pieces, page, state, touch) { if (it == null) tops -= index else tops[index] = it }
                    one == null -> Unit
                    part != null -> PartView(part, path, page, state, touch)
                    else -> {
                        val body = if (language == Bilingual.Language.CHINESE) state.bilingual?.body(one.block) else null
                        // The translation alone is the text and no quote. Its highlights know it by the same path.
                        if (body != null) Column { body.forEachIndexed { place, inner -> BlockView(inner, path + place, page, state, touch) } }
                        else state.current.getOrNull(one.block)?.let { BlockView(it, path, page, state, touch) }
                    }
                }
            }
        }
        // The end of a summary is not the end of the article.
        item { Box(column.heightIn(min = 1.dp)) { if (page.canNote && section == state.sections.lastOrNull()) ReadingEnd(state, notes, if (connection.isLocal && page.item.kind == ResourceKind.DOC && session.episodes != null) ({ place.over = Place.Over.Ask(page.item.id) }) else null) } }
    }
    undo?.let { ids ->
        Row(Modifier.align(Alignment.BottomCenter).padding(bottom = 12.dp + bottom).clip(CircleShape).background(Spark.colors.soft).semantics { liveRegion = LiveRegionMode.Polite }.padding(start = 18.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text("已划线")
            Box(Modifier.heightIn(min = 48.dp).clickable(role = Role.Button) { page.removeHighlights(ids); undo = null }.padding(horizontal = 18.dp), Alignment.Center) {
                Text("撤销", color = Spark.colors.accent, fontWeight = FontWeight.SemiBold)
            }
        }
    }
    formula?.let { tex ->
        Question({ formula = null }, { PlainButton("关闭") { formula = null } }, title = { Text("公式") }, text = { FormulaView(tex, Modifier) })
    }
    footnote?.let { label ->
        Question({ footnote = null }, { PlainButton("关闭") { footnote = null } }, title = { Text("注释 $label") },
                    text = { SelectionContainer(Modifier.verticalScroll(rememberScrollState())) { Text(state.footnote(label)?.let(ArticleText::plain) ?: "文中没有这条注释。") } })
    }
}

/** Below the last paragraph: what stays from the article, and the way to its notes. */
@Composable
private fun ReadingEnd(state: ReaderPage.State, open: () -> Unit, ask: (() -> Unit)?) = Column(Modifier.padding(top = 36.dp), Arrangement.spacedBy(12.dp)) {
    HorizontalDivider(color = Spark.colors.rule)
    val reflection = state.record.reflection
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Spark.colors.soft).clickable(role = Role.Button, onClick = open).padding(16.dp), Arrangement.spacedBy(6.dp)) {
        Text(if (reflection.isEmpty()) "写读后想法" else "读后想法", fontWeight = FontWeight.SemiBold)
        Text(reflection.ifEmpty { "这篇读完，最想记住的是什么" }, color = if (reflection.isEmpty()) Spark.colors.muted else Spark.colors.ink)
    }
    val all = state.joined
    val notes = all.count { it.note.isNotEmpty() }
    if (all.isNotEmpty()) Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(role = Role.Button, onClick = open), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Text("这篇的笔记")
        Text("${all.size} 处划线" + if (notes > 0) "，$notes 条笔记" else "", color = Spark.colors.muted)
    }
    if (ask != null) PlainButton("追问这一篇", run = ask)
}

/** The articles that a report of this phone was made of. */
@Composable
private fun ReportSources(page: ReaderPage, place: Place) {
    val library = (LocalContext.current.applicationContext as SparkApp).session.library ?: return
    var sources by remember { mutableStateOf(emptyList<LocalLibrary.Source>()) }
    var open by rememberSaveable { mutableStateOf(false) }
    LaunchedEffect(page, open) { sources = library.sources(page.item.id) }
    if (sources.isEmpty()) return
    PlainButton("用到的原文 ${sources.size} 篇") { open = true }
    if (open) Question({ open = false }, { PlainButton("关闭") { open = false } }, title = { Text("用到的原文") }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            sources.forEach { source ->
                val title = source.title
                Box(Modifier.fillMaxWidth().heightIn(min = 48.dp).clickable(title != null, "打开这一篇", Role.Button) { open = false; place.follow(ShelfItem.Key(ResourceKind.DOC, source.id)) }.padding(vertical = 8.dp), Alignment.CenterStart) {
                    Text(title ?: "已经不在资料库里", color = if (title == null) Spark.colors.muted else Spark.colors.ink)
                }
            }
        }
    })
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
fun MarkScreen(page: ReaderPage, id: String, made: List<String>, close: () -> Unit) {
    val context = LocalContext.current
    val state by page.state.collectAsStateWithLifecycle()
    val present = state.record.highlights.firstOrNull { it.id == id }
    // Another device may take it away while somebody writes here. Then writing on brings it back.
    val highlight = remember(id, present) { present } ?: remember(id) { page.state.value.record.highlights.firstOrNull { it.id == id } }
    val joined = state.joinedUpTo(id)
    // What was marked in one go belongs together, also after a first word of the note.
    val ids = remember(id) { joined?.ids ?: listOf(id) }
    val quote = remember(id) { joined?.quote ?: highlight?.quote }
    val words = rememberWords(id, present?.note ?: highlight?.note.orEmpty())
    Writing(page)
    var deleting by remember(id) { mutableStateOf(false) }
    val leave = {
        // These were made only for the note that was not written.
        if (words.text.isBlank()) page.removeHighlights(made)
        close()
    }
    BackHandler(onBack = leave)
    Sheet("划线", "完成", leave) {
        if (highlight == null) return@Sheet
        quote?.let { Text(it.take(600), Modifier.background(Spark.colors.mark)) }
        Trouble(page)
        if (id in state.moved) Moved(page, id)
        else trouble(state, present)?.let { Text(it, color = Spark.colors.warm) }
        LimitedField(words.text, { words.type(it); page.setNote(id, it) }, "笔记", "写下想法", Highlight.NOTE_LIMIT)
        quote?.let { PlainButton("复制文字") { context.copy(it) } }
        PlainButton("删除划线", Spark.colors.warm) { if (words.text.isBlank()) { page.removeHighlights(ids); close() } else deleting = true }
        if (deleting) Question({ deleting = false }, { PlainButton("删除", Spark.colors.warm) { deleting = false; page.removeHighlights(ids); close() } },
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
fun NotesScreen(page: ReaderPage, isBeside: Boolean = false, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val reflection = rememberWords(page, state.record.reflection)
    var isFocused by remember(page) { mutableStateOf(false) }
    // Beside the article it stands there for as long as somebody reads, and what others write has to arrive.
    if (!isBeside || isFocused) Writing(page)
    var editing by remember(page) { mutableStateOf<String?>(null) }
    editing?.let { return MarkScreen(page, it, emptyList()) { editing = null } }
    BackHandler(onBack = close)
    Sheet("笔记", "关闭", close) {
        Trouble(page)
        Box(Modifier.onFocusChanged { isFocused = it.hasFocus }) { LimitedField(reflection.text, { reflection.type(it); page.setReflection(it) }, "读后想法", "读后想法", ReadingRecord.REFLECTION_LIMIT) }
        if (state.highlights.isEmpty()) Meta("还没有划线。长按正文里的文字，选「划线」或「写笔记」。")
        state.joined.forEach { joined ->
            val highlight = joined.last
            val spot = state.spots[highlight.id]
            val first = state.spots[joined.parts[0].id]
            Panel {
                Text(joined.quote ?: "这处划线在新的正文里没有找到。", Modifier.background(Spark.colors.mark))
                if (highlight.note.isNotEmpty()) Text(highlight.note)
                if (spot == null) Meta("正文改过，找不到这处的位置。")
                if (highlight.id in state.moved) Moved(page, highlight.id) else trouble(state, highlight)?.let { Text(it, color = Spark.colors.warm, style = Spark.meta) }
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    if (first != null) PlainButton("看原文") { page.go(highlight.section, first.path.first(), first.start); close() }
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

fun Context.copy(text: String) {
    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText(null, text.take(100_000)))
    // Newer systems show it themselves.
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) tell(this, "已复制")
}

/** Opens one attachment in the app for it, or [sends] it to one. The other app may read this file and nothing else. */
fun Context.lend(name: String, data: ByteArray, sends: Boolean = false) = (applicationContext as SparkApp).session.work {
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
    val address = FileProvider.getUriForFile(this, "$packageName.files", file)
    if (sends) start(Intent.createChooser(Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, address).apply { clipData = ClipData.newRawUri(null, address) }
                                              .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), "没有可以分享的应用。")
    else start(Intent(Intent.ACTION_VIEW).setDataAndType(address, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
          "手机上没有能打开这种附件的应用。")
}
