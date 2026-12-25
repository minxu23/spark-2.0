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
import androidx.compose.foundation.gestures.detectTapGestures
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
import androidx.compose.foundation.lazy.items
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
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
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
import dev.sparkcloud.spark2.core.Digest
import dev.sparkcloud.spark2.core.Highlight
import dev.sparkcloud.spark2.core.Kin
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingFlag
import dev.sparkcloud.spark2.core.ReadingRecord
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ReadingStyle
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.SitePages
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

/** Where the contents lead that are no headings of the text. Each one is followed once. */
internal class Goal(val kind: Kind) { enum class Kind { SUMMARY, TEXT, NOTES, RELATED } }

/** Which of the texts is on the screen: what was edited or what was said, and that of this phone or of the service. It is there only when there are several. */
@Composable
internal fun VersionCapsule(/** Null when there is only the edited text. */ isSaid: Boolean?, say: (Boolean) -> Unit, versions: List<Connection.Version>, now: ShelfItem.Key, turn: (ShelfItem.Key) -> Unit,
                            /** What a paper consists of, and what leads there. Its text is what the page shows. */ parts: List<Pair<String, () -> Unit>> = emptyList(), isApart: Boolean = false) {
    if (isSaid == null && versions.isEmpty() && parts.isEmpty()) return
    // There both stand beside each other, and only the others are in the menu.
    if (isApart && isSaid != null) return Row(verticalAlignment = Alignment.CenterVertically) {
        Segments(listOf(false, true), isSaid, { if (it) "文字记录" else "整理稿" }, say)
        if (versions.isNotEmpty() || parts.isNotEmpty()) VersionCapsule(null, say, versions, now, turn, parts)
    }
    var open by remember { mutableStateOf(false) }
    Box {
        Row(Modifier.clip(CircleShape).clickable(role = Role.Button, onClickLabel = "换一个版本") { open = true }.heightIn(min = 48.dp).padding(vertical = 8.dp).floating(5.dp).heightIn(min = 32.dp).padding(horizontal = 14.dp),
            Arrangement.spacedBy(5.dp), Alignment.CenterVertically) {
            Text(if (isSaid != null) (if (isSaid) "文字记录" else "整理稿") else if (parts.isNotEmpty()) "原文" else (versions.firstOrNull { it.key == now } ?: versions[0]).title, style = Spark.meta, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Icon(painterResource(R.drawable.down), null, Modifier.size(13.dp), Spark.colors.muted)
        }
        DropdownMenu(open, { open = false }, containerColor = Spark.colors.bar) {
            @Composable
            fun entry(title: String, isChosen: Boolean, run: () -> Unit) = DropdownMenuItem({ Text(title, fontWeight = if (isChosen) FontWeight.SemiBold else FontWeight.Normal) }, { open = false; run() }, Modifier.semantics { selected = isChosen },
                trailingIcon = if (isChosen) ({ Icon(painterResource(R.drawable.check), null, Modifier.size(18.dp), Spark.colors.accent) }) else null)
            if (isSaid != null) {
                entry("整理稿", !isSaid) { say(false) }
                entry("文字记录", isSaid) { say(true) }
                if (versions.isNotEmpty()) HorizontalDivider(color = Spark.colors.rule)
            }
            if (parts.isNotEmpty()) {
                parts.forEach { (title, run) -> entry(title, title == "原文", run) }
                if (versions.isNotEmpty()) HorizontalDivider(color = Spark.colors.rule)
            }
            versions.forEach { one -> entry(one.title, one.key == now) { turn(one.key) } }
        }
    }
}

@Composable
internal fun StarButton(connection: Connection, page: ReaderPage) {
    val stamp by page.host.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    val isStarred = remember(page, stamp, changes) { connection.merged(page.listed).starred == true }
    if (connection.canChoose(page.listed)) IconButton({ connection.set(ReadingFlag.STARRED, !isStarred, page.key) }, Modifier.size(48.dp)) {
        Icon(painterResource(if (isStarred) R.drawable.star_on else R.drawable.star), if (isStarred) "取消星标" else "加星标", Modifier.size(22.dp), if (isStarred) Spark.colors.accent else Spark.colors.ink)
    }
}

@Composable
internal fun StyleButton(run: () -> Unit) = Box(Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = run).semantics { contentDescription = "阅读与外观" }, Alignment.Center) {
    // The letters are a picture here, and do not grow with the others.
    Text("Aa", Modifier.clearAndSetSemantics {}, fontSize = 18.sp / LocalDensity.current.fontScale, fontWeight = FontWeight.SemiBold, maxLines = 1)
}

/** The three things that are needed while reading. Everything else is behind 「更多操作」. */
@Composable
internal fun ToolBar(connection: Connection, page: ReaderPage, /** Null where the text has no parts. */ middle: String?, style: () -> Unit, contents: () -> Unit, modifier: Modifier) {
    val bottom = maxOf(WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding(), 12.dp)
    Row(modifier.widthIn(max = 562.dp).fillMaxWidth().padding(start = 21.dp, end = 21.dp, bottom = bottom), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Box(Modifier.floating(9.dp)) { StyleButton(style) }
        if (middle != null) Box(Modifier.floating(9.dp).clip(CircleShape).clickable(role = Role.Button, onClickLabel = "打开目录", onClick = contents).heightIn(min = 48.dp).padding(horizontal = 22.dp), Alignment.Center) {
            Text(middle, style = Spark.note, fontWeight = FontWeight.SemiBold, maxLines = 1)
        }
        if (connection.canChoose(page.listed)) Box(Modifier.floating(9.dp)) { StarButton(connection, page) } else Box(Modifier.size(48.dp))
    }
}

/** What can be done with a highlight that was tapped. */
@Composable
internal fun MarkCapsule(joined: ReaderPage.Joined, canNote: Boolean, modifier: Modifier, note: () -> Unit, copy: () -> Unit, remove: () -> Unit) =
    Row(modifier.floating(9.dp).pointerInput(Unit) { detectTapGestures {} }.semantics { liveRegion = LiveRegionMode.Polite }.padding(horizontal = 6.dp), verticalAlignment = Alignment.CenterVertically) {
        @Composable
        fun entry(name: String, run: () -> Unit) = Box(Modifier.clip(CircleShape).clickable(role = Role.Button, onClick = run).heightIn(min = 48.dp).padding(horizontal = 14.dp), Alignment.Center) {
            Text(name, color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.SemiBold)
        }
        if (canNote) entry(if (joined.note.isEmpty()) "写批注" else "看批注", note)
        if (joined.quote != null) entry("拷贝", copy)
        if (canNote) entry("取消划线", remove)
    }

internal fun digestStyle(look: ReadingLook, font: FontFamily?) = TextStyle(fontSize = look.size.sp, lineHeight = (look.size * look.body.line).sp, fontFamily = font)

/** The line above the summary. It has no way to fold one that is short. */
@Composable
internal fun DigestBar(/** Null when it cannot be folded. */ isOpen: Boolean?, turn: () -> Unit) =
    Row((if (isOpen == null) Modifier else Modifier.clickable(role = Role.Button, onClickLabel = if (isOpen) "收起摘要" else "展开摘要", onClick = turn)).fillMaxWidth().heightIn(min = BAR), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        Heading("摘要", Spark.note.copy(fontWeight = FontWeight.SemiBold))
        if (isOpen != null) Row(horizontalArrangement = Arrangement.spacedBy(4.dp), verticalAlignment = Alignment.CenterVertically) {
            Text(if (isOpen) "收起" else "展开", color = Spark.colors.accent, style = Spark.note, fontWeight = FontWeight.SemiBold)
            Icon(painterResource(R.drawable.down), null, Modifier.size(14.dp).rotate(if (isOpen) 180f else 0f), Spark.colors.accent)
        }
    }

/** One sentence and four lines of what follows. */
@Composable
internal fun FoldedDigest(digest: Digest, style: TextStyle, open: () -> Unit) = Column(Modifier.fillMaxWidth().clickable(onClickLabel = "展开摘要", onClick = open), Arrangement.spacedBy(10.dp)) {
    digest.sentence?.let { Text(it, style = style, fontWeight = FontWeight.SemiBold) }
    if (digest.rest.isNotEmpty()) Text(digest.rest, style = style, maxLines = 4, overflow = TextOverflow.Ellipsis)
}

/** Over the lower half of the page. */
@Composable
internal fun HalfSheet(title: String, close: () -> Unit, content: @Composable () -> Unit) = Themed(Spark.colors.onSheet) {
    Box(Modifier.fillMaxSize(), Alignment.BottomCenter) {
        Column(Modifier.fillMaxWidth().fillMaxHeight(0.5f).pointerInput(Unit) {}.background(Spark.colors.paper).navigationBarsPadding()) {
            HorizontalDivider(color = Spark.colors.rule)
            Row(Modifier.fillMaxWidth().padding(horizontal = 21.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Text(title, Modifier.semantics { heading() }, fontWeight = FontWeight.SemiBold)
                PlainButton("完成", run = close)
            }
            content()
        }
    }
}

/** The chapters of an article, or what was marked in it. */
@Composable
internal fun Contents(state: ReaderPage.State, language: Bilingual.Language, hasRelated: Boolean, go: (Goal) -> Unit, show: (ReadingSection, Int, Int) -> Unit, notes: (() -> Unit)?) = Column(Modifier.padding(horizontal = 21.dp)) {
    var marks by rememberSaveable { mutableStateOf(false) }
    val joined = state.joined
    if (notes != null) Segments(listOf(false, true), marks, { if (it) "划线 ${joined.size}" else "章节" }) { marks = it }
    @Composable
    fun line(title: String, detail: String? = null, indent: Int = 0, run: () -> Unit) = Column(Modifier.clickable(role = Role.Button, onClick = run)) {
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(start = 14.dp * indent, top = 8.dp, bottom = 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            Text(title, Modifier.weight(1f), maxLines = 3, overflow = TextOverflow.Ellipsis)
            detail?.let { Meta(it) }
        }
        HorizontalDivider(color = Spark.colors.rule)
    }
    val headings = remember(state, language) { state.text.outline(language) }
    val top = headings.minOfOrNull { it.level } ?: 1
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = 21.dp)) {
        if (!marks) {
            if (state.digest != null) item { line("摘要") { go(Goal(Goal.Kind.SUMMARY)) } }
            if (headings.isEmpty()) item { line("正文") { go(Goal(Goal.Kind.TEXT)) } }
            itemsIndexed(headings) { index, one -> line(one.title, "第 ${index + 1} 节", (one.level - top).coerceIn(0, 3)) { show(state.text.section, one.block, 0) } }
            if (notes != null) item { line("读后感和笔记") { go(Goal(Goal.Kind.NOTES)) } }
            if (hasRelated) item { line("相关推荐") { go(Goal(Goal.Kind.RELATED)) } }
        } else {
            if (joined.isEmpty()) item { Meta("还没有划线。长按正文里的文字，选「划线」或「写笔记」。", Modifier.padding(vertical = 16.dp)) }
            items(joined) { one ->
                val spot = state.spots[one.parts[0].id]
                line((one.quote ?: "找不到这处原文") + if (one.note.isEmpty()) "" else "\n" + one.note) { if (spot != null) show(one.last.section, spot.path[0], spot.start) else notes?.invoke() }
            }
            if (notes != null) item { PlainButton("全部笔记", run = notes) }
        }
    }
}

/** Below the last paragraph: what stays from the article, and what to read next. */
@Composable
internal fun ReadingEnd(page: ReaderPage, state: ReaderPage.State, notes: () -> Unit, ask: (() -> Unit)?) = Column(Modifier.padding(top = 36.dp).heightIn(min = 1.dp)) {
    @Composable
    fun line(title: String, icon: Int? = null, run: () -> Unit) = Column(Modifier.clickable(role = Role.Button, onClick = run)) {
        HorizontalDivider(color = Spark.colors.rule)
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            if (icon != null) Icon(painterResource(icon), null, Modifier.size(20.dp), Spark.colors.ink)
            Text(title, Modifier.weight(1f), style = Spark.row)
            Icon(painterResource(R.drawable.chevron), null, Modifier.size(18.dp), Spark.colors.muted)
        }
    }
    if (page.canNote) {
        val reflection = state.record.reflection
        if (reflection.isEmpty()) line("写读后感", R.drawable.pen, notes) else {
            HorizontalDivider(color = Spark.colors.rule)
            Row(Modifier.fillMaxWidth().padding(top = 12.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) { Heading("读后感"); PlainButton("修改", run = notes) }
            Text(reflection, Modifier.padding(bottom = 16.dp), style = Spark.row)
        }
        val all = state.joined
        if (all.isNotEmpty()) {
            HorizontalDivider(color = Spark.colors.rule)
            val written = all.count { it.note.isNotEmpty() }
            Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = notes).padding(top = 12.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Heading("笔记")
                Meta("${all.size} 处划线" + if (written > 0) "，$written 条批注" else "")
            }
            all.take(SHOWN).forEach { one ->
                Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { val spot = state.spots[one.parts[0].id]; if (spot != null) page.go(one.last.section, spot.path[0], spot.start) else notes() }.padding(vertical = 10.dp), Arrangement.spacedBy(4.dp)) {
                    Text(one.quote ?: "找不到这处原文", style = Spark.note, maxLines = 4, overflow = TextOverflow.Ellipsis)
                    if (one.note.isNotEmpty()) Text(one.note, color = Spark.colors.muted, style = Spark.note, maxLines = 3, overflow = TextOverflow.Ellipsis)
                }
            }
            if (all.size > SHOWN) PlainButton("全部 ${all.size} 处", run = notes)
        }
    }
    if (ask != null) line("追问这一篇", run = ask)
    HorizontalDivider(color = Spark.colors.rule)
}

/** What to read next. The contents lead straight to it. */
@Composable
internal fun Recommended(kin: List<Kin>, open: (ShelfItem.Key) -> Unit) = Column {
    Box(Modifier.padding(top = 24.dp, bottom = 4.dp)) { Heading("相关推荐") }
    kin.forEach { one ->
        Column(Modifier.fillMaxWidth().clickable(role = Role.Button) { open(one.item.key) }.padding(top = 13.dp)) {
            Text(one.item.title, style = Spark.row, fontWeight = FontWeight.SemiBold, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Text("同样涉及" + one.words.joinToString("、"), Modifier.padding(top = 3.dp), Spark.colors.muted, style = Spark.note)
            Meta(listOfNotNull(one.item.category, one.item.source, shortDay(one.item.updated)).filter { it.isNotEmpty() }.distinct().joinToString("，"), Modifier.padding(top = 6.dp, bottom = 14.dp))
            HorizontalDivider(color = Spark.colors.rule)
        }
    }
}

/** More of them would push away what follows. */
private const val SHOWN = 6

@Composable
internal fun <T> Segments(all: List<T>, now: T, title: (T) -> String, choose: (T) -> Unit) =
    Row(Modifier.clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).selectableGroup()) {
        all.forEach { one ->
            val chosen = one == now
            Box(Modifier.heightIn(min = 48.dp).selectable(chosen, role = Role.Tab) { choose(one) }.padding(3.dp)
                    .clip(RoundedCornerShape(6.dp)).background(if (chosen) Spark.colors.segment else Spark.colors.side)
                    .heightIn(min = 42.dp).padding(horizontal = 18.dp), Alignment.Center) {
                Text(title(one), color = if (chosen) Spark.colors.accent else Spark.colors.muted, fontWeight = if (chosen) FontWeight.SemiBold else FontWeight.Medium)
            }
        }
    }

/** The articles that a report of this phone was made of. */
@Composable
internal fun ReportSources(page: ReaderPage, place: Place) {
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
internal fun Clipping(connection: Connection, page: ReaderPage, place: Place) {
    val clipper = connection.clipper ?: return
    val id = page.item.id
    val states by clipper.states.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    LaunchedEffect(page) { clipper.look(id) }
    val now = states[id] ?: return
    val original = page.state.collectAsStateWithLifecycle().value.original
    // The text came in while the page was open.
    LaunchedEffect(now.step, now.fetching) { if (now.step == Clipper.State.Step.READY && !now.fetching) page.open() }
    when (now.step) {
        Clipper.State.Step.READING -> Working("正在取正文…")
        Clipper.State.Step.WAITING -> Note(now.reason ?: SitePages.notice(original) ?: if (original == null) "还没有取出 PDF 里的文字。" else "联网后会自动取这个网页的正文。", "现在就取") { scope.launch { clipper.retry(id) } }
        Clipper.State.Step.FAILED -> {
            Note(now.reason ?: "没有取到正文。", "重试") { scope.launch { clipper.retry(id) } }
            clipper.proof(original)?.let { PlainButton("打开网页验证") { place.over = Place.Over.Proof(page, it) } }
        }
        Clipper.State.Step.READY -> if (now.fetching) Working("正在存图片…") else now.pictures?.let { Note(it) }
    }
}

