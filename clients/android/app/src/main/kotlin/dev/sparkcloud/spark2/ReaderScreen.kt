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
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.gestures.scrollBy
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.BoxWithConstraintsScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBars
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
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
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Brush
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
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.ArticleFacts
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Clipper
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Highlight
import dev.sparkcloud.spark2.core.Kin
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingRecord
import dev.sparkcloud.spark2.core.ReadingRow
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ReadingStyle
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.WebAddress
import dev.sparkcloud.spark2.core.canTag
import dev.sparkcloud.spark2.core.confirmPlace
import dev.sparkcloud.spark2.core.firstPoints
import dev.sparkcloud.spark2.core.fitting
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
    var panel by rememberSaveable { mutableStateOf<Panel?>(null) }
    var goal by remember { mutableStateOf<Goal?>(null) }
    var selectedPair by remember(state.document?.rev) { mutableStateOf<PassagePair?>(null) }
    var quoting by remember(state.document?.rev) { mutableStateOf(false) }
    val kin by produceState(emptyList<Kin>(), page, state.document?.rev) { if (state.document != null) value = connection.related(page) }
    // What was said stands in the place of the text, from this part on. Null shows the text.
    var words by rememberSaveable { mutableStateOf<Int?>(null) }
    val appearance = (LocalContext.current.applicationContext as SparkApp).appearance
    val navigationPalette = Spark.colors
    BackHandler(!covered) { if (panel != null) panel = null else back() }
    val shape = place.shape
    LaunchedEffect(shape) {
        if (shape == Shape.OPEN && panel == Panel.CONTENTS) { panel = null; place.aside = true }
    }
    val turner = remember { Turner() }
    // The chapter at the top, for the contents beside the article.
    var now by remember { mutableStateOf<ReadingPosition?>(null) }
    val contextual = host.relatedScope(page.item) != null
    val railState = remember(place, place.tab, page.item.key) { place.readerRail(page.item) }
    fun side(tab: ContextTab) {
        railState.tab = tab
        if (shape == Shape.OPEN) { place.beside = false; place.aside = true }
        else panel = Panel.CONTENTS
    }
    val write = { panel = null; place.over = Place.Over.Notes(page) }
    val notes = { panel = null; if (contextual && shape in listOf(Shape.OPEN, Shape.PHONE, Shape.WIDE)) side(ContextTab.NOTES) else if (shape == Shape.TABLE) write() else if (place.isRoomy || shape.isInner) place.beside = !place.beside else place.over = Place.Over.Notes(page) }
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
    LaunchedEffect(state.asksNotes, covered) { if (state.asksNotes && !covered) { page.openedNotes(); if (place.isRoomy || shape.isInner) place.beside = true else place.over = Place.Over.Notes(page) } }
    LaunchedEffect(state.asksWords, covered) { state.asksWords?.let { if (!covered) { page.openedWords(); words = it } } }
    // It leads into the text.
    LaunchedEffect(state.jump) { if (state.jump?.isAsked == true) words = null }
    // Until the person chooses again, because a passage was asked for that the choice hides.
    var showsBoth by remember { mutableStateOf(false) }
    val language = if (showsBoth) Bilingual.Language.BOTH else appearance.language
    val choose: (Bilingual.Language) -> Unit = { appearance.language = it; showsBoth = false }
    val dark = isNight()
    val style = appearance.style
    val colors = colors(appearance.palette, style.sheet, dark)
    if (!covered && !place.isRoomy && colors.isDark != dark) BarsOver(colors.isDark, dark, panel != null)
    val episodes = session.episodes?.takeIf { host.isLocal && page.item.kind == ResourceKind.DOC }
    val hasWords = episodes?.state?.collectAsStateWithLifecycle()?.value?.offers?.get(page.item.id)?.hasWords == true
    val said = words?.takeIf { hasWords || it > 0 }
    Themed(colors) {
        CompositionLocalProvider(LocalReadingLook provides ReadingLook(style, tablet = place.shape == Shape.WIDE)) {
            val changes by connection.changes.collectAsStateWithLifecycle()
            val versions = remember(page, changes) { connection.versions(page.key) }
            val version: @Composable () -> Unit = {
                VersionCapsule(if (hasWords) said != null else null, { words = if (it) 0 else null }, versions, page.key, place::turn, state.paper?.let { file ->
                    listOfNotNull(if (state.digest != null) "导读" to { goal = Goal(Goal.Kind.SUMMARY) } else null, "原文" to { goal = Goal(Goal.Kind.TEXT) }, "PDF" to { place.over = Place.Over.File(page, file) })
                }.orEmpty(), isApart = shape.isInner)
            }
            val body: @Composable (Modifier, Paging?) -> Unit = { modifier, paging ->
                val problem = state.problem
                Box(modifier) {
                    val tools: @Composable (ReadingPosition?) -> Unit = {
                        SideEffect { now = it }
                        if (!shape.isInner) ToolBar(connection, page, it?.label, { panel = Panel.STYLE }, { panel = Panel.CONTENTS }, Modifier.align(Alignment.BottomCenter))
                    }
                    when {
                        state.document != null && said != null && episodes != null -> CompositionLocalProvider(LocalRoom provides (if (shape.isInner) 24.dp else 110.dp) + readerBottomInset()) {
                            WordsList(page, episodes, said.takeIf { it > 0 })
                            tools(null)
                        }
                        state.document != null -> Article(connection, page, state, place, language, choose, { showsBoth = true }, { id, made -> place.over = Place.Over.Mark(page, id, made) }, if (shape.isInner) write else notes, open, goal, { goal = null }, kin, covered, turner, paging, { pair, cite -> selectedPair = pair; quoting = cite }, tools)
                        problem != null -> Page { Note(problem, "重试", open) }
                        else -> Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
                    }
                }
            }
            val contents: @Composable () -> Unit = {
                if (state.document != null) ContentsBeside(state, language, now, page.canNote, kin.isNotEmpty(), { words = null; goal = it }) { section, block, start -> words = null; page.go(section, block, start) }
            }
            val written: @Composable () -> Unit = { NotesBeside(page, state, write) { place.over = Place.Over.Mark(page, it, emptyList()) } }
            val showsNotes = place.beside && page.canNote
            val sections: @Composable () -> Unit = {
                if (page.item.singleEpisode && host.isLocal && !page.item.source.isNullOrBlank()) {
                    PodcastActions(place, page.item.source.orEmpty(), reader = true)
                }
                if (state.digest != null && state.paper == null && said == null && state.document != null) {
                    Row(Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()).padding(horizontal = 21.dp),
                        Arrangement.spacedBy(18.dp), Alignment.CenterVertically) {
                        BrainTab("小结", now == ReadingPosition.Summary) { goal = Goal(Goal.Kind.SUMMARY) }
                        BrainTab(if (page.item.category in listOf("播客", "会议")) "整理稿" else "正文", now != ReadingPosition.Summary) { goal = Goal(Goal.Kind.TEXT) }
                        if (shape == Shape.PHONE || shape == Shape.WIDE) {
                            PlainLink("章节目录") { side(ContextTab.CHAPTERS) }
                            if (page.canNote) PlainLink("笔记", notes)
                        }
                    }
                }
            }
            val buttons: @Composable () -> Unit = {
                if (state.document != null) Buttons {
                    if (shape == Shape.TABLE) {
                        PictureButton(R.drawable.up, "上一屏") { turner.turn(-1) }
                        PictureButton(R.drawable.down, "下一屏") { turner.turn(1) }
                    }
                    StyleButton { panel = if (panel == Panel.STYLE) null else Panel.STYLE }
                    if (shape == Shape.OPEN) PictureButton(R.drawable.contents, "目录") { if (place.aside && !showsNotes) place.aside = false else { place.aside = true; place.beside = false } }
                    if (shape == Shape.BOOK) PictureButton(R.drawable.contents, "目录") { panel = if (panel == Panel.CONTENTS) null else Panel.CONTENTS }
                    StarButton(connection, page)
                    if (page.canNote && shape != Shape.TABLE) PictureButton(R.drawable.notes, if (showsNotes) "收起笔记" else "笔记", notes)
                    Actions(connection, page, state, place, notes, back)
                }
            }
            val top = Modifier.fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp).heightIn(min = 48.dp)
            BoxWithConstraints(Modifier.fillMaxSize().background(Spark.colors.paper).statusBarsPadding()) {
                val whole = maxWidth
                val high = maxHeight
                val showDock = navigationPalette.isCloudPalette && (shape == Shape.PHONE || shape == Shape.OPEN) &&
                    high >= 460.dp && WindowInsets.ime.getBottom(LocalDensity.current) == 0
                val readingArea: @Composable (Modifier) -> Unit = { modifier ->
                    CompositionLocalProvider(LocalReaderDock provides showDock) { body(modifier, null) }
                }
                val dock: @Composable () -> Unit = {
                    if (showDock) Themed(navigationPalette) {
                        val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
                        Box(Modifier.fillMaxWidth(), Alignment.Center) {
                            TabBar(place, Modifier.padding(start = 21.dp, end = 21.dp,
                                bottom = dockBottom(shape, true, bottom))) {
                                if (it != place.tab) place.choose(it)
                            }
                        }
                    }
                }
                when (shape) {
                    Shape.PHONE, Shape.WIDE -> Column(Modifier.fillMaxSize()) {
                        Row(top, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                            Buttons { BackButton(back) }
                            Box(Modifier.weight(1f), Alignment.Center) { version() }
                            if (state.document != null) Buttons { Actions(connection, page, state, place, notes, back) } else Box(Modifier.size(48.dp))
                        }
                        sections()
                        readingArea(Modifier.weight(1f).fillMaxWidth())
                        dock()
                    }
                    Shape.OPEN -> Column(Modifier.fillMaxSize()) {
                        Row(top, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                            if (Spark.colors.isCloudPalette && whole >= 700.dp && LocalDensity.current.fontScale <= 1.35f) {
                                BrainBrand()
                            }
                            Buttons { BackButton(back) }
                            Box(Modifier.weight(1f), Alignment.Center) { version() }
                            buttons()
                        }
                        Row(Modifier.weight(1f)) {
                            Column(Modifier.weight(1f).fillMaxHeight()) {
                                sections()
                                readingArea(Modifier.weight(1f).fillMaxWidth())
                                dock()
                            }
                            if (place.aside || showsNotes) {
                                VerticalDivider(color = Spark.colors.rule)
                                val rail = Modifier.width(asideWidth(whole)).fillMaxHeight().padding(horizontal = 12.dp)
                                if (showsNotes) SideColumn(rail, written)
                                else ReaderContext(host, place, page.item, rail, contents, if (page.canNote) written else null)
                            }
                        }
                    }
                    Shape.BOOK -> Column(Modifier.fillMaxSize()) {
                        Row(top, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                            Buttons { BackButton(back) }
                            version()
                            Spacer(Modifier.weight(1f))
                            buttons()
                        }
                        val left = whole * place.crease - GAP / 2
                        if (showsNotes) Row(Modifier.weight(1f)) {
                            body(Modifier.width(left).fillMaxHeight(), null)
                            CreaseLine(isUpright = true)
                            SideColumn(Modifier.weight(1f).fillMaxHeight().padding(start = 8.dp, end = 26.dp), written)
                        } else body(Modifier.weight(1f).fillMaxWidth(), Paging(left))
                    }
                    Shape.TABLE -> Column(Modifier.fillMaxSize()) {
                        // The crease is a part of the whole window, and the bar of the system lies above this column.
                        val above = WindowInsets.statusBars.asPaddingValues().calculateTopPadding()
                        body(Modifier.height((high + above) * place.crease - above - GAP / 2).fillMaxWidth(), null)
                        CreaseLine(isUpright = false)
                        Row(top, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
                            if (Spark.colors.isCloudPalette && whole >= 700.dp && LocalDensity.current.fontScale <= 1.35f) {
                                BrainBrand()
                            }
                            Buttons { BackButton(back) }
                            Box(Modifier.weight(1f), Alignment.Center) { version() }
                            buttons()
                        }
                        Row(Modifier.weight(1f).padding(horizontal = 21.dp), Arrangement.spacedBy(32.dp)) {
                            SideColumn(Modifier.weight(1f).fillMaxHeight(), contents)
                            if (page.canNote) SideColumn(Modifier.weight(1f).fillMaxHeight(), written)
                        }
                    }
                }
            }
        }
    }
    // In the colours of Spark, over the lower half, so that the text above shows every change.
    when (panel) {
        Panel.STYLE -> HalfSheet("阅读与外观", { panel = null }) { Page { StyleChoices(appearance) } }
        Panel.CONTENTS -> if (contextual) {
            BoxWithConstraints(Modifier.fillMaxSize().statusBarsPadding(), contentAlignment = Alignment.CenterEnd) {
                Box(Modifier.matchParentSize().background(androidx.compose.ui.graphics.Color.Black.copy(alpha = 0.28f))
                    .clickable(onClickLabel = "关闭目录") { panel = null })
                val width = minOf(292.dp, (maxWidth - 50.dp).coerceAtLeast(1.dp))
                val rail = Modifier.width(width).fillMaxHeight().background(Spark.colors.paper).pointerInput(Unit) {}.padding(horizontal = 14.dp)
                val outline: @Composable () -> Unit = {
                    ContentsBeside(state, language, now, page.canNote, kin.isNotEmpty(), {
                        panel = null; words = null; goal = it
                    }) { section, block, start -> panel = null; words = null; page.go(section, block, start) }
                }
                val written: @Composable () -> Unit = {
                    NotesBeside(page, state, write) { panel = null; place.over = Place.Over.Mark(page, it, emptyList()) }
                }
                ReaderContext(host, place, page.item, rail, outline, if (page.canNote) written else null) { panel = null }
            }
        } else HalfSheet("目录", { panel = null }) {
            val outline: @Composable () -> Unit = { Contents(state, language, kin.isNotEmpty(), { panel = null; words = null; goal = it }, { section, block, start -> panel = null; page.go(section, block, start) }, if (page.canNote) notes else null) }
            outline()
        }
        null -> Unit
    }
    val pair = selectedPair
    if (pair != null) {
        val dismiss = { selectedPair = null }
        BackHandler(onBack = dismiss)
        CapturePanel(if (quoting) "引用到复盘" else "查看原话", dismiss) {
            Meta(page.item.title)
            if (!quoting) Text(pair.original, style = Spark.body, fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal)
            Text(pair.translation, style = Spark.body, fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal)
            if (!quoting) {
                PlainLink("回到对应段落") { dismiss(); page.go(state.text.section, pair.block) }
                if (research != null && host.isLocal) PlainLink("引用到复盘") { quoting = true }
            } else {
                val passage = remember(pair, state.document?.rev) {
                    val length = pair.translation.codePointCount(0, pair.translation.length)
                    page.selected(listOf(ReaderPage.Range(listOf(pair.translatedBlock, 0), 0, length)), state.text.section)
                        ?.takeIf { it.words == pair.translation }
                }
                if (passage == null) Note("原段已变动，请回到正文重新选择。")
                else SaveButton("选择研究主题", true) {
                    dismiss()
                    place.over = Place.Over.Gather(page, state.text.section, passage)
                }
            }
        }
    }

}

private data class PassagePair(val block: Int, val translatedBlock: Int, val original: String, val translation: String)

private fun ReaderPage.State.pairAt(block: Int): PassagePair? {
    val mapping = bilingual ?: return null
    val original = mapping.visible(block, Bilingual.Language.ORIGINAL)
    val translated = mapping.visible(original, Bilingual.Language.CHINESE)
    if (original == translated) return null
    val source = current.getOrNull(original)?.kind as? ArticleBlock.Kind.Paragraph ?: return null
    val quote = current.getOrNull(translated)?.kind as? ArticleBlock.Kind.Quote ?: return null
    val target = quote.blocks.singleOrNull()?.kind as? ArticleBlock.Kind.Paragraph ?: return null
    return PassagePair(original, translated, ArticleText.plain(source.text), ArticleText.plain(target.text))
}

private enum class Panel { STYLE, CONTENTS }

/** The signs of the system stand on the paper of the article and must be seen there. */
@Composable
internal fun BarsOver(night: Boolean, dark: Boolean, onlyTop: Boolean) {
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
private fun Actions(connection: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, notes: () -> Unit, back: () -> Unit) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    var menu by remember { mutableStateOf(false) }
    var listening by rememberSaveable { mutableStateOf(false) }
    val host = page.host
    val clipper = host.clipper?.takeIf { page.item.kind == ResourceKind.DOC }
    Box {
        PictureButton(R.drawable.more, "更多操作") { menu = true }
        DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
            @Composable
            fun entry(name: String, run: () -> Unit) = DropdownMenuItem({ Text(name) }, { menu = false; run() })
            if (page.canNote) entry("笔记", notes)
            if (page.canTag) entry("标签") { place.over = Place.Over.Tags(page) }
            if (page.item.kind == ResourceKind.DOC) entry("附件") { place.over = Place.Over.Files(page) }
            // A video plays in the app or the browser that the person has for it.
            state.original?.let { if (WebAddress.video(it) != null) entry("在浏览器打开视频") { context.browse(it) } else {
                // A page of the home network is for the browser alone.
                val inside = WebAddress.encrypted(it)
                if (inside == null) entry("在浏览器打开原网页") { context.browse(it) } else entry("原网页") { place.over = Place.Over.Web(page, inside) }
            } }
            if (clipper != null) {
                if (page.hasWebPictures) entry("存下网页里的图片") { session.work { clipper.fetchPictures(page.item.id); page.open() } }
                entry("编辑标题和正文") { place.over = Place.Over.Edit(page.item.id) }
            }
            if (page.canEditServiceArticle) entry("编辑服务文章") { place.over = Place.Over.Edit(page.item.id, page) }
            if (clipper != null && session.episodes != null && state.current.isNotEmpty()) entry("追问…") { place.over = Place.Over.Ask(page.item.id) }
            if (clipper != null) session.episodes?.let { EpisodeActions(page, it, { listening = true }) { menu = false } }
            if (!host.isLocal && host.canChoose) {
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.listed), place, archived = back) { menu = false }
            }
            publicSquare?.let { square ->
                val there = remember(menu) { square.own(page) }
                if (there != null) {
                    HorizontalDivider(color = Spark.colors.rule)
                    if (there.kind == ResourceKind.DOC) entry("推荐到广场…") { square.draft.recommend(there.id); place.over = Place.Over.Publish() }
                    if (square.hasMarks) entry("公开划线") { place.over = Place.Over.PublicMarks(page, there) }
                }
            }
            // What others own is not handed on from here.
            if (host.isLocal) {
                entry(if (state.original == null) "分享文章" else "分享原网页") { state.document?.let { context.share(it.title, state.original?.let { link -> "${it.title}\n$link" } ?: "${it.title}\n\n${it.body}") } }
                if (state.notesText.isNotEmpty()) entry("分享笔记") { context.share(state.document?.title.orEmpty(), state.notesText) }
                HorizontalDivider(color = Spark.colors.rule)
                ItemActions(connection, connection.merged(page.item), place, archived = back) { menu = false }
            }
        }
        if (listening) session.episodes?.let { episodes -> ListenQuestion(episodes.state.collectAsStateWithLifecycle().value.offers[page.item.id], { listening = false }) { language -> session.work { episodes.start(page.item.id, state.document?.title ?: page.item.title, language) } } }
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
private fun Article(lists: Connection, page: ReaderPage, state: ReaderPage.State, place: Place, wanted: Bilingual.Language, choose: (Bilingual.Language) -> Unit, showBoth: () -> Unit,
                    mark: (String, List<String>) -> Unit, notes: () -> Unit, open: () -> Unit, goal: Goal?, reached: () -> Unit, kin: List<Kin>, covered: Boolean, turner: Turner, /** Two pages beside each other that are turned, not scrolled. */ paging: Paging?, showPair: (PassagePair, Boolean) -> Unit, tools: @Composable (ReadingPosition?) -> Unit) = BoxWithConstraints(Modifier.fillMaxSize()) {
    val connection = page.host
    val text = remember(state) { state.text }
    val digest = state.digest
    val front = remember(state) { state.front }
    val context = LocalContext.current
    val app = context.applicationContext as SparkApp
    val session = app.session
    val look = LocalReadingLook.current
    val density = LocalDensity.current
    val language = if (text.bilingual == null) Bilingual.Language.BOTH else wanted
    val spoken = isSpoken()
    var jumps by remember { mutableIntStateOf(0) }
    val column = Modifier.widthIn(max = look.style.width.dp).fillMaxWidth()
    val margin = look.style.margin.dp
    val typeface: (Look) -> FontFamily? = { if (it.font == ReadingStyle.SYSTEM) null else FontFamily(app.appearance.fonts.typeface(it.font)) }
    // Every line of a summary of its own belongs to the summary, also those that the page leaves out.
    fun ReaderPage.State.isFront(line: Int) = digest != null && (section != text.section || lines.getOrNull(line)?.let { isDigest(it.block) } == true)
    // The summary is folded unless it is short anyway, or the person stopped in the middle of it.
    var unfolded by rememberSaveable { mutableStateOf((if (state.section == text.section) text else front ?: text).let { here -> page.place(here.section)?.let { it > 0 && here.isFront(it) } == true }) }
    val measurer = rememberTextMeasurer()
    val isShort = digest != null && remember(digest, look, maxWidth, density.density, density.fontScale) {
        val room = Constraints(maxWidth = with(density) { minOf(maxWidth - margin * 2, look.style.width.dp).roundToPx().coerceAtLeast(1) })
        fun lines(words: String?) = if (words.isNullOrEmpty()) 0 else measurer.measure(words, digestStyle(look, typeface(look.body)), maxLines = 8, constraints = room).lineCount
        // One without words to show folded stands there whole.
        digest.sentence == null && digest.rest.isEmpty() || lines(digest.sentence) + lines(digest.rest) + digest.left <= 6
    }
    val isUnfolded = isShort || unfolded
    LaunchedEffect(state.jump) {
        state.jump?.let {
            val here = if (it.section == text.section) text else front ?: text
            if (here.visible(it.row, language) != it.row) showBoth()
            if (here.isFront(it.row)) unfolded = true
            jumps += 1
            page.followed(it)
        }
    }
    val layout = Layout(look, language, spoken, constraints.maxWidth, app.appearance.fonts.added.size, density.density * density.fontScale, state.document?.rev, jumps)
    // The list can only go to the beginning of a row, so one begins where the person was.
    val start = remember(layout) {
        val here = if (state.section == text.section) text else front ?: text
        page.place(here.section)?.let { here.visible(it, language) }?.let { line -> val table = here.lines.getOrNull(line)?.let { here.current.getOrNull(it.block) }?.kind is ArticleBlock.Kind.Table
            Spot(here.isFront(line), line, if (table && state.jump == null) page.tableFraction else 0f) }
    }
    val startLine = start?.takeIf { !it.inDigest }?.line
    val startBlock = startLine?.let { text.lines.getOrNull(it)?.block }
    val details = remember(page.item.category, text.current) {
        if (page.item.category == "会议") text.meetingDetails() else emptyMap()
    }
    var showDetails by rememberSaveable(page.item.id) { mutableStateOf(false) }
    val canFoldDetails = details.isNotEmpty() && startBlock !in details && details.keys.none(text::containsMarks)
    val clipper = page.host.clipper
    val clipping = if (clipper == null) false else {
        val steps by clipper.states.collectAsStateWithLifecycle()
        steps[page.item.id]?.step?.let { it == Clipper.State.Step.READING } == true
    }
    val hidden = buildSet {
        if (canFoldDetails && !showDetails) addAll(details.keys)
        if (clipping) text.current.forEachIndexed { index, block ->
            if (index != startBlock && !text.containsMarks(index) &&
                (block.kind as? ArticleBlock.Kind.Paragraph)?.text == LocalLibrary.PLACEHOLDER) add(index)
        }
    }
    val shownText = remember(layout, text.lines, hidden) { text.shown(language, startLine, spoken, hidden = hidden) }
    val shownDigest = remember(layout, front?.lines, isUnfolded) { if (isUnfolded) front?.shown(language, start?.takeIf { it.inDigest }?.line, spoken, inDigest = true).orEmpty() else emptyList() }
    val entries = remember(shownText, shownDigest, kin.isEmpty()) {
        buildList {
            add(Entry.Head)
            if (digest != null) {
                add(Entry.Summary)
                shownDigest.forEach { add(Entry.Words(it, inDigest = true)) }
                add(Entry.Line)
            }
            shownText.forEach { add(Entry.Words(it, inDigest = false)) }
            add(Entry.End)
            if (kin.isNotEmpty()) add(Entry.Related)
        }
    }
    fun rowOf(spot: Spot?) = if (spot == null || spot.line < 0) 0 else entries.indexOfLast { it is Entry.Words && it.inDigest == spot.inDigest && it.row.lines.first() <= spot.line }.coerceAtLeast(if (spot.inDigest) 1 else 0)
    val rows = rememberLazyListState(rowOf(start))
    // The line that folds the summary stays at the top for as long as the summary goes on, and nothing may hide below it.
    val holds by remember(entries, isShort, paging == null) { derivedStateOf { paging == null && unfolded && !isShort && digest != null && rows.firstVisibleItemIndex.let { it in 1 until entries.indexOf(Entry.Line) && (it > 1 || rows.firstVisibleItemScrollOffset > 0) } } }
    val bar = with(density) { BAR.roundToPx() }
    suspend fun show(spot: Spot?) {
        val index = rowOf(spot)
        val inset = if (spot?.inDigest == true && index > 1 && !isShort && paging == null) bar else 0
        rows.scrollToItem(index, -inset)
        if (spot != null && spot.fraction > 0f) {
            val size = rows.layoutInfo.visibleItemsInfo.firstOrNull { it.index == index }?.size ?: return
            rows.scrollToItem(index, (size * spot.fraction).toInt() - inset)
        }
    }
    LaunchedEffect(Unit) { if (start?.inDigest == true || (start?.fraction ?: 0f) > 0f) show(start) }
    var settled by remember { mutableStateOf(layout) }
    val focus = LocalFocusManager.current
    LaunchedEffect(layout) {
        if (settled != layout) {
            // The list would come back to a text in which something was selected.
            focus.clearFocus(force = true)
            show(start)
            settled = layout
        }
    }
    // Where the texts of each row begin. Nothing observes it.
    val tops = remember { mutableMapOf<Int, Tops>() }
    val line = with(density) { (look.size * 1.5f).sp.roundToPx() }
    val now = rememberUpdatedState(entries)
    val drafts = rememberUpdatedState(text to front)
    val isSettled = rememberUpdatedState(settled == layout)
    // The block of the text at the top. Null above the text.
    var reading by remember { mutableStateOf<Int?>(null) }
    LaunchedEffect(rows, line, bar) {
        snapshotFlow {
            val info = rows.layoutInfo
            val edge = if (holds) line + bar else line
            // The first text that can still be read.
            val item = info.visibleItemsInfo.lastOrNull { it.offset <= edge } ?: return@snapshotFlow null
            if (isSettled.value) Triple(item.index, item.offset, edge to item.size) else null
        }.collect { found ->
            val (index, offset, bounds) = found ?: return@collect
            val (edge, size) = bounds
            val entry = now.value.getOrNull(index)
            val (whole, summary) = drafts.value
            if (entry == null || entry == Entry.End || entry == Entry.Related || entry == Entry.Line) return@collect
            val row = (entry as? Entry.Words)?.row
            val pieces = row?.pieces
            val inDigest = entry is Entry.Words && entry.inDigest
            val at = when {
                row == null -> -1
                pieces == null -> row.lines.first()
                else -> pieces[(tops[index]?.find()?.indexOfLast { it + offset <= edge } ?: 0).coerceIn(pieces.indices)].line
            }
            reading = if (inDigest) null else whole.lines.getOrNull(at)?.block
            val draft = if (inDigest) summary!! else whole
            val block = draft.lines.getOrNull(at)?.block?.let { draft.current.getOrNull(it) }
            val fraction = if (block?.kind is ArticleBlock.Kind.Table && size > 0)
                (edge - line - offset).toFloat() / size else 0f
            page.keepPlace(draft.section, at, fraction)
        }
    }
    // The contents lead to the notes at the end, and whoever goes there did not read the article.
    val isLed = remember { booleanArrayOf(false) }
    // Only once the person has moved, because a short article shows its end at once.
    LaunchedEffect(rows, state.document?.rev) {
        snapshotFlow { rows.isScrollInProgress }.first { it }
        snapshotFlow { (rows.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= now.value.indexOf(Entry.End) }.first { ends ->
            if (!ends) isLed[0] = false
            ends && !isLed[0]
        }
        page.reachedEnd()
    }
    LaunchedEffect(page, state.document?.rev) {
        page.loadPictures()
        if (page.hasWebPictures) page.host.clipper?.completePictures(page.item.id)
    }
    var footnote by remember { mutableStateOf<Pair<ReadingSection, String>?>(null) }
    var formula by remember { mutableStateOf<String?>(null) }
    var undo by remember { mutableStateOf<Undo?>(null) }
    val picture by page.pictureNotice.collectAsStateWithLifecycle()
    // The highlight that was tapped, by its last part.
    var tapped by remember { mutableStateOf<String?>(null) }
    BackHandler(!covered && tapped != null) { tapped = null }
    LaunchedEffect(rows) { snapshotFlow { rows.isScrollInProgress }.collect { if (it) tapped = null } }
    var lastBody by rememberSaveable(page.item.id, state.document?.rev) { mutableIntStateOf(-1) }
    var lastSummary by rememberSaveable(page.item.id, state.document?.rev) { mutableIntStateOf(-1) }
    // Pixel offsets belong to this layout only. Keep logical lines across reflow.
    var bodyOffset by remember(page.item.id, layout) { mutableIntStateOf(0) }
    var summaryOffset by remember(page.item.id, layout) { mutableIntStateOf(0) }
    LaunchedEffect(goal) {
        when (goal?.kind) {
            Goal.Kind.SUMMARY, Goal.Kind.TEXT -> {
                val summary = goal.kind == Goal.Kind.SUMMARY
                val index = rows.firstVisibleItemIndex
                val current = now.value.getOrNull(index) as? Entry.Words
                if (current != null) {
                    val offset = rows.firstVisibleItemScrollOffset
                    val piece = tops[index]?.find()?.indexOfLast { it <= offset } ?: -1
                    val at = current.row.pieces?.getOrNull(piece)?.line ?: current.row.lines.first()
                    if (current.inDigest) {
                        lastSummary = at
                        summaryOffset = offset
                    } else {
                        lastBody = at
                        bodyOffset = offset
                    }
                }
                if (summary) unfolded = true
                if (current?.inDigest != summary) {
                    val draft = if (summary) front else text
                    val saved = if (summary) lastSummary else lastBody
                    if (draft != null && saved in draft.lines.indices && (!summary || isUnfolded)) {
                        val target = draft.visible(saved, language)
                        val offset = if (target != saved) 0 else if (summary) summaryOffset else bodyOffset
                        rows.scrollToItem(rowOf(Spot(summary, target)), offset)
                    } else if (summary) rows.scrollToItem(if (page.item.category == "播客" || Entry.Summary !in now.value) 0 else 1)
                    else rows.scrollToItem(now.value.indexOfFirst { it is Entry.Words && !it.inDigest }.coerceAtLeast(0))
                }
            }
            Goal.Kind.NOTES, Goal.Kind.RELATED -> {
                isLed[0] = true
                rows.scrollToItem(now.value.lastIndexOf(if (goal?.kind == Goal.Kind.RELATED && Entry.Related in now.value) Entry.Related else Entry.End))
            }
            null -> return@LaunchedEffect
        }
        reached()
    }
    val gathers = research != null
    fun touch(section: ReadingSection): BlockTouch {
        val links: (String) -> Unit = { context.browse(it) }
        return BlockTouch(TextTouch({ ranges, writes ->
            val before = page.state.value.highlights.mapTo(mutableSetOf()) { it.id }
            val ids = page.highlight(ranges, section)
            val new = ids.filter { it !in before }
            if (ids.isEmpty()) tell(context, "没有存下这处划线，请重新选择。") else if (writes) mark(ids.last(), new) else if (new.isNotEmpty()) { tapped = null; undo = Undo("已划线") { page.removeHighlights(new) } }
        }, { id ->
            val shown = page.state.value
            val last = shown.joined(id)?.last ?: shown.record.highlights.firstOrNull { it.id == id }
            // Those with a question open the page that asks it.
            if (last == null || last.doubled || last.id in shown.moved || last.id in shown.stuck) mark(last?.id ?: id, emptyList()) else { undo = null; tapped = last.id }
        }, links, { footnote = section to it }, { formula = it }, if (gathers) ({ ranges -> page.selected(ranges, section)?.let { place.over = Place.Over.Gather(page, section, it) } }) else null), links, { place.over = Place.Over.File(page, it) }, allowPictureRemoval = true)
    }
    val touchText = remember(page, text.section, gathers) { touch(text.section) }
    val touchDigest = remember(page, front?.section, gathers) { touch(front?.section ?: text.section) }
    val bottom = readerBottomInset()
    val foot = maxOf(bottom, 12.dp)
    // On the inner screen of a phone that folds the buttons stand at the top.
    val barHeight = if (place.shape.isInner) 0.dp else 48.dp
    val chapters = remember(text, language) { text.outline(language).map { it.block } }
    // Which chapter stands at the top. It changes rarely, while the list moves all the time.
    val end = remember(entries) { entries.indexOf(Entry.End) }
    val middle by remember(entries, chapters) {
        derivedStateOf {
            val info = rows.layoutInfo
            // Below the text.
            val below = info.visibleItemsInfo.firstOrNull { it.index >= end }
            val entry = entries.getOrNull(rows.firstVisibleItemIndex)
            when {
                rows.canScrollBackward && below != null && below.offset < info.viewportEndOffset / 2 || rows.canScrollBackward && !rows.canScrollForward -> ReadingPosition.End
                entry is Entry.Words && entry.inDigest || (entry == Entry.Head || entry == Entry.Summary) && unfolded -> ReadingPosition.Summary
                chapters.isEmpty() -> ReadingPosition.Body
                else -> ReadingPosition.Chapter(maxOf(1, reading?.let { block -> chapters.count { it <= block } } ?: 1))
            }
        }
    }
    val scope = rememberCoroutineScope()
    val pairRoom = if (text.bilingual != null && paging == null) 52.dp else 0.dp
    val article: @Composable (LazyListState, MutableMap<Int, Tops>, PaddingValues) -> Unit = { list, tops, room -> LazyColumn(Modifier.fillMaxSize().padding(bottom = pairRoom), list, room, horizontalAlignment = Alignment.CenterHorizontally, userScrollEnabled = paging == null) {
        itemsIndexed(entries) { index, entry ->
            Box(column) {
                when (entry) {
                    Entry.Head -> Column(Modifier.padding(top = 20.dp), Arrangement.spacedBy(16.dp)) {
                        val document = state.document
                        val facts = state.facts
                        val row by produceState(page.item, page) { if (page.item.category == null) connection.row(page.item.key)?.let { value = it } }
                        val origin = state.origin
                        Meta(listOfNotNull(row.category?.ifEmpty { null } ?: row.kind.title, origin?.source ?: row.source?.ifEmpty { null }, facts.author,
                                           origin?.published ?: if (origin?.collected == null) plainDay(facts.published ?: document?.updated ?: page.item.updated) else null,
                                           origin?.collected, facts.seconds?.let(ArticleFacts::duration))
                                 .distinct().joinToString("，"))
                        SelectionContainer {
                            Heading(document?.title ?: page.item.title, look.titleStyle())
                        }
                        if (canFoldDetails) {
                            val caption = details.values.filter(String::isNotEmpty).joinToString(" · ")
                            PlainButton(if (showDetails) "收起会议信息" else caption.ifBlank { "查看会议信息" }) { showDetails = !showDetails }
                        }
                        if (text.bilingual != null && paging != null) Segments(Bilingual.Language.entries, language, { it.title }, choose)
                        state.problem?.let { Note(it, "重试", open) }
                        Trouble(page)
                        if (connection.isLocal && page.item.kind == ResourceKind.DOC) {
                            Clipping(connection, page, place)
                            session.episodes?.let { EpisodeBar(page, it, place) }
                            if (page.host.isLocal) ReportSources(page, place)
                        }
                        if (!page.host.isLocal) ServiceSources(page, place)
                        if (text.current.isEmpty()) Note("这份资料没有可读的文字。")
                        HorizontalDivider(Modifier.padding(top = 8.dp, bottom = if (digest == null) 20.dp else 0.dp), color = Spark.colors.rule)
                    }
                    Entry.Summary -> if (digest != null) Column {
                        if (isShort) DigestBar(null) {} else DigestBar(unfolded) { unfolded = !unfolded }
                        if (!isUnfolded) FoldedDigest(digest, digestStyle(look, typeface(look.body))) { unfolded = true }
                    }
                    Entry.Line -> HorizontalDivider(Modifier.padding(top = if (isUnfolded) 6.dp else 22.dp, bottom = 20.dp), color = Spark.colors.rule)
                    is Entry.Words -> RowView(entry.row, if (entry.inDigest) front ?: text else text, page, language, if (entry.inDigest) touchDigest else touchText) { if (it == null) tops -= index else tops[index] = it }
                    Entry.End -> ReadingEnd(page, state, notes, if (connection.isLocal && page.item.kind == ResourceKind.DOC && session.episodes != null) ({ place.over = Place.Over.Ask(page.item.id) }) else null)
                    Entry.Related -> Recommended(kin) { place.follow(it) }
                }
            }
        }
    } }
    if (paging == null) {
        article(rows, tops, PaddingValues(start = margin, end = margin, bottom = foot + barHeight + 36.dp))
        SideEffect { turner.turn = { way -> scope.launch { rows.animateScrollBy(way * (rows.layoutInfo.viewportSize.height - line * 2f).coerceAtLeast(line.toFloat())) } } }
    } else BookPages(paging, rows, tops, layout to entries, state.files.keys to state.pictures, goal, foot, { page.reachedEnd() }, article)
    if (holds) Box(Modifier.fillMaxWidth().background(Spark.colors.paper).padding(horizontal = margin), Alignment.TopCenter) {
        Box(column) { DigestBar(true) { scope.launch { rows.scrollToItem(1) }; unfolded = false } }
    }
    val paired by remember(rows, entries, text.bilingual, covered, paging, foot, barHeight, density) {
        derivedStateOf {
            if (text.bilingual == null || covered || paging != null) null else rows.layoutInfo.visibleItemsInfo.firstNotNullOfOrNull { info ->
                if (info.offset + info.size <= 0 || info.offset >= rows.layoutInfo.viewportEndOffset - barHeight.value * density.density) return@firstNotNullOfOrNull null
                val entry = entries.getOrNull(info.index) as? Entry.Words ?: return@firstNotNullOfOrNull null
                if (entry.inDigest) return@firstNotNullOfOrNull null
                val pieces = entry.row.pieces
                if (pieces == null) text.lines.getOrNull(entry.row.lines.first())?.block?.let { text.pairAt(it) }
                else {
                    val starts = tops[info.index]?.find().orEmpty()
                    val bottom = rows.layoutInfo.viewportEndOffset - (foot + barHeight).value * density.density
                    pieces.indices.firstNotNullOfOrNull { i ->
                        val top = info.offset + (starts.getOrNull(i) ?: 0)
                        val end = info.offset + (starts.getOrNull(i + 1) ?: info.size)
                        if (end > 0 && top < bottom) text.pairAt(pieces[i].block) else null
                    }
                }
            }
        }
    }
    val paper = Spark.colors.paper
    if (!place.shape.isInner) Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(foot + 48.dp + 24.dp).background(Brush.verticalGradient(0f to paper.copy(alpha = 0f), 0.4f to paper)))
    tools(middle)
    if (pairRoom > 0.dp && tapped == null && undo == null && picture == null) {
        Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(bottom = foot + barHeight)
            .background(paper).heightIn(min = pairRoom).horizontalScroll(rememberScrollState()).padding(horizontal = 21.dp),
            Arrangement.spacedBy(20.dp), Alignment.CenterVertically) {
            if (paired != null) PlainButton("查看原话") { paired?.let { showPair(it, false) } }
            else Meta("双语阅读")
            if (paired != null && lists.isLocal && research != null)
                PlainButton("引用到复盘") { paired?.let { showPair(it, true) } }
            Bilingual.Language.entries.forEach { option ->
                BrainTab(option.title, option == language) { choose(option) }
            }
        }
    }
    val above = Modifier.align(Alignment.BottomCenter).padding(horizontal = 21.dp).padding(bottom = foot + barHeight + 12.dp)
    undo?.let { now -> UndoCapsule(now, above) { if (undo === now) undo = null } }
    picture?.let { notice ->
        if (undo == null && tapped == null) {
            val restore: (() -> Unit)? = if (notice.canUndo) ({ session.work { page.restorePicture() } }) else null
            val bar = if (spoken && notice.problem == null) above.semantics { contentDescription = "已删除图片，可以撤销" } else above
            UndoBar(Undo(notice.problem ?: "已删除图片", restore), bar)
        }
        LaunchedEffect(notice) {
            delay(if (notice.problem != null) 6_000L else if (spoken) 30_000L else 10_000L)
            page.forgetRemovedPicture()
        }
    }
    tapped?.let { id ->
        val joined = state.joined(id)
        if (joined == null) LaunchedEffect(id) { tapped = null } else MarkCapsule(joined, page.canNote, above, { tapped = null; mark(joined.last.id, emptyList()) }, { tapped = null; joined.quote?.let(context::copy) }) {
            tapped = null
            val gone = page.removeHighlights(joined.ids)
            if (gone.isNotEmpty()) undo = Undo("已取消划线") { gone.forEach(page::putBack) }
        }
    }
    formula?.let { tex ->
        Question({ formula = null }, { PlainButton("关闭") { formula = null } }, title = { Text("公式") }, text = { FormulaView(tex, Modifier) })
    }
    footnote?.let { (section, label) ->
        Question({ footnote = null }, { PlainButton("关闭") { footnote = null } }, title = { Text(SparkText.spaced("注释", label)) },
                    text = { SelectionContainer(Modifier.verticalScroll(rememberScrollState())) { Text((if (section == text.section) text else front ?: text).footnote(label)?.let(ArticleText::plain) ?: "文中没有这条注释。") } })
    }
}

private val LocalReaderDock = androidx.compose.runtime.staticCompositionLocalOf { false }

@Composable
internal fun readerBottomInset() = if (LocalReaderDock.current) 0.dp
    else WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()

private val PAGE_TOP = 12.dp

/** No article is that long. */
private const val MOST_PAGES = 600

/** How wide the left one of two pages is. */
internal class Paging(val left: Dp)

/** The article as an open book. The right page goes on where the left one ends, and the crease stays free. */
@Composable
private fun BoxWithConstraintsScope.BookPages(paging: Paging, left: LazyListState, tops: MutableMap<Int, Tops>, /** Another one begins anew. */ laid: Any, /** Pictures that came take other room, so the pages are counted again. */ pictures: Any, goal: Goal?, foot: Dp, ends: () -> Unit, article: @Composable (LazyListState, MutableMap<Int, Tops>, PaddingValues) -> Unit) {
    val right = rememberLazyListState()
    val others = remember { mutableMapOf<Int, Tops>() }
    val scope = rememberCoroutineScope()
    val density = LocalDensity.current
    val low = foot + 44.dp
    val high = maxHeight
    val height = with(density) { (maxHeight - low - PAGE_TOP).roundToPx() }
    var first by remember { mutableStateOf<Cut?>(null) }
    var second by remember { mutableStateOf<Cut?>(null) }
    // The beginnings of the pages that were turned over.
    val before = remember(laid, goal, height) { ArrayDeque<Pair<Int, Int>>() }
    LaunchedEffect(left, right, laid, height) {
        snapshotFlow { cut(left.layoutInfo, height) { tops[it]?.lines() } }.collect {
            first = it
            if (it != null && !it.isEnd) right.scrollToItem(it.index, it.offset)
        }
    }
    LaunchedEffect(right, laid, height) { snapshotFlow { cut(right.layoutInfo, height) { others[it]?.lines() } }.collect { second = it } }
    val isLast = first?.isEnd != false || second?.isEnd != false
    val isFirst = !left.canScrollBackward
    var turning by remember { mutableStateOf(false) }
    // Where each page begins, so that a page has its number also when the article was opened in the middle. Another size of the letters counts anew.
    var starts by remember(laid, pictures, height, paging.left, maxWidth) { mutableStateOf<List<Pair<Int, Int>>?>(null) }
    var recounts by remember(laid, pictures, height, paging.left, maxWidth) { mutableIntStateOf(0) }
    val number = starts?.let { all -> all.count { it.first < left.firstVisibleItemIndex || it.first == left.firstVisibleItemIndex && it.second <= left.firstVisibleItemScrollOffset } }
    fun turn(way: Int) {
        if (turning || if (way > 0) isLast else isFirst) return
        turning = true
        scope.launch {
            try {
                if (way > 0) second?.let {
                    before.addLast(left.firstVisibleItemIndex to left.firstVisibleItemScrollOffset)
                    left.scrollToItem(it.index, it.offset)
                } else before.removeLastOrNull()?.let { left.scrollToItem(it.first, it.second) } ?: number?.let {
                    // From the middle of a page, back to the spread that ends with it, so that nothing is left out.
                    val here = left.firstVisibleItemIndex to left.firstVisibleItemScrollOffset
                    starts?.getOrNull((it - if (starts?.getOrNull(it - 1) == here) 3 else 2).coerceAtLeast(0))
                }?.let { left.scrollToItem(it.first, it.second) } ?: run {
                    left.scrollBy(-2f * height)
                    // Not in the middle of a line.
                    val (index, offset) = left.firstVisibleItemIndex to left.firstVisibleItemScrollOffset
                    if (left.canScrollBackward && offset > 0) {
                        withFrameNanos {}
                        tops[index]?.lines()?.firstOrNull { it.top >= offset }?.let { left.scrollToItem(index, it.top) }
                    }
                }
            } finally { turning = false }
        }
    }
    LaunchedEffect(isLast, left.firstVisibleItemIndex) { if (isLast && first != null && left.canScrollBackward) ends() }
    var pulled by remember { mutableFloatStateOf(0f) }
    val far = with(density) { 48.dp.toPx() }
    // A count made before everything was laid out, such as while a font came, shows at once: the page does not end where it said.
    LaunchedEffect(first, starts) {
        val all = starts ?: return@LaunchedEffect
        val end = first?.takeIf { !it.isEnd } ?: return@LaunchedEffect
        val at = all.indexOf(left.firstVisibleItemIndex to left.firstVisibleItemScrollOffset)
        if (at >= 0 && all.getOrNull(at + 1) != end.index to end.offset && recounts < 3) { recounts += 1; starts = null }
    }
    val paper = Spark.colors.paper
    // One pass through the article that nobody sees, under the two pages.
    if (starts == null && height > 0) {
        val count = rememberLazyListState()
        val lines = remember(laid, height) { mutableMapOf<Int, Tops>() }
        Box(Modifier.width(paging.left).fillMaxHeight().padding(top = PAGE_TOP).clipToBounds().alpha(0f).clearAndSetSemantics {}) {
            article(count, lines, PaddingValues(start = 26.dp, end = 10.dp, bottom = high))
        }
        LaunchedEffect(count, lines) {
            val found = mutableListOf(0 to 0)
            count.scrollToItem(0)
            while (found.size < MOST_PAGES) {
                // The lines of a row are known once it was laid out.
                withFrameNanos {}
                withFrameNanos {}
                val next = cut(count.layoutInfo, height) { lines[it]?.lines() }
                if (next == null || next.isEnd) break
                val from = next.index to next.offset
                if (from == found.last()) break
                found += from
                count.scrollToItem(next.index, next.offset)
            }
            starts = found
        }
    }
    Row(Modifier.fillMaxSize().padding(top = PAGE_TOP).draggable(rememberDraggableState { pulled += it }, Orientation.Horizontal, onDragStarted = { pulled = 0f }, onDragStopped = { if (pulled < -far) turn(1) else if (pulled > far) turn(-1) })) {
        @Composable
        fun side(list: LazyListState, tops: MutableMap<Int, Tops>, end: Cut?, isBlank: Boolean, modifier: Modifier, start: Dp, stop: Dp) = Box(modifier.fillMaxHeight().clipToBounds()) {
            // So much room below that also the last lines can stand at the top.
            article(list, tops, PaddingValues(start = start, end = stop, bottom = high))
            val from = if (isBlank) 0 else end?.y ?: height
            Box(Modifier.offset { IntOffset(0, from) }.fillMaxSize().background(paper).pointerInput(Unit) { detectTapGestures {} })
        }
        side(left, tops, first, false, Modifier.width(paging.left), 26.dp, 10.dp)
        CreaseLine(isUpright = true)
        // What does not stand there must not be read out either.
        if (first?.isEnd == true) Spacer(Modifier.weight(1f)) else side(right, others, second, first == null, Modifier.weight(1f), 10.dp, 26.dp)
    }
    Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(start = 14.dp, end = 14.dp, bottom = (foot - 6.dp).coerceAtLeast(0.dp)), Arrangement.SpaceBetween) {
        IconButton({ turn(-1) }, Modifier.size(48.dp), !isFirst) { Icon(painterResource(R.drawable.back), "上一页", Modifier.size(20.dp), if (isFirst) Spark.colors.rule else Spark.colors.ink) }
        // Under each page its number, as in a book.
        for (page in listOf(number, number?.takeIf { first?.isEnd != true }?.plus(1))) Box(Modifier.weight(1f).height(48.dp), Alignment.Center) {
            if (page != null) Text("$page", Modifier.semantics { contentDescription = "第${page}页" }, Spark.colors.muted, style = Spark.meta)
        }
        IconButton({ turn(1) }, Modifier.size(48.dp), !isLast) { Icon(painterResource(R.drawable.chevron), "下一页", Modifier.size(20.dp), if (isLast) Spark.colors.rule else Spark.colors.ink) }
    }
}

/** One row of the text, or of the summary. */
@Composable
internal fun RowView(row: ReadingRow, state: ReaderPage.State, page: ReaderPage, language: Bilingual.Language, touch: BlockTouch, tops: (Tops?) -> Unit) {
    val pieces = row.pieces
    val one = state.lines.getOrNull(row.lines.first())
    val part = one?.part
    val path = remember(row) { listOf(one?.block ?: 0) }
    when {
        pieces != null -> RunView(pieces, page, state, touch, tops)
        one == null -> Unit
        part != null -> PartView(part, path, page, state, touch, tops)
        else -> {
            val body = if (language == Bilingual.Language.CHINESE) state.bilingual?.body(one.block) else null
            // The translation alone is the text and no quote. Its highlights know it by the same path.
            if (body != null) Column { body.forEachIndexed { place, inner -> BlockView(inner, path + place, page, state, touch) } }
            else state.current.getOrNull(one.block)?.let { BlockView(it, path, page, state, touch) }
        }
    }
}

/** What stands below each other on the page. */
private sealed interface Entry {
    data object Head : Entry
    data object Summary : Entry
    class Words(val row: ReadingRow, val inDigest: Boolean) : Entry
    data object Line : Entry
    data object End : Entry
    data object Related : Entry
}

/** How high the line is that folds the summary. */
internal val BAR = 52.dp

/** A line of the text or of the summary. */
private class Spot(val inDigest: Boolean, val line: Int, val fraction: Float = 0f)

/** Why notes are not being kept at the moment. */
@Composable
private fun Trouble(page: ReaderPage) {
    if (!page.canNote) return
    val problem by page.notesProblem.collectAsStateWithLifecycle()
    problem?.let { Note(it) }
}

@Composable
internal fun LimitedField(text: String, change: (String) -> Unit, name: String, hint: String, limit: Int) = Column {
    Field(text, { change(SparkText.fitting(it, text, limit)) }, name, hint = hint, lines = 12)
    val count = text.codePointCount(0, text.length)
    // The words of two devices together may be more than a service takes.
    if (count > limit) Text("$count/$limit，删短后才能同步。", color = Spark.colors.warm, style = Spark.meta)
    else if (count > limit * 9 / 10) Meta("$count/$limit")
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
fun MarkScreen(page: ReaderPage, id: String, made: List<String>, /** Shows what is about to be public. */ publish: () -> Unit, close: () -> Unit) {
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
        quote?.let { Text(it.take(600), Modifier.background(Spark.colors.mark), style = Spark.body, fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal) }
        Trouble(page)
        if (id in state.moved) Moved(page, id)
        else trouble(state, present)?.let { Text(it, color = Spark.colors.warm) }
        LimitedField(words.text, { words.type(it); page.setNote(id, it) }, "笔记", "写下想法", Highlight.NOTE_LIMIT)
        quote?.let { PlainButton("复制文字") { context.copy(it) } }
        val square = publicSquare
        val there = remember(square, page) { square?.own(page) }
        val paragraph = highlight?.let(page::paragraph)
        if (square != null && there != null && paragraph != null) {
            val scope = rememberCoroutineScope()
            var isAsking by remember(id) { mutableStateOf(false) }
            var problem by remember(id) { mutableStateOf<String?>(null) }
            PlainButton(if (isAsking) "正在准备…" else "公开这条…") {
                if (isAsking) return@PlainButton
                isAsking = true
                problem = null
                scope.launch {
                    problem = square.draft.annotate(there, paragraph, words.text.trim())
                    isAsking = false
                    if (problem == null) publish()
                }
            }
            problem?.let { Text(it, color = Spark.colors.warm, style = Spark.meta) }
        }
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
fun NotesScreen(page: ReaderPage, place: Place, isBeside: Boolean = false, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val reflection = rememberWords(page, state.record.reflection)
    var isFocused by remember(page) { mutableStateOf(false) }
    // Beside the article it stands there for as long as somebody reads, and what others write has to arrive.
    if (!isBeside || isFocused) Writing(page)
    var editing by remember(page) { mutableStateOf<String?>(null) }
    editing?.let { return MarkScreen(page, it, emptyList(), { place.over = Place.Over.Publish(place.over) }) { editing = null } }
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
                QuoteRecord(joined.quote, highlight.note)
                if (spot == null) Meta("正文改过，找不到这处的位置。")
                if (highlight.id in state.moved) Moved(page, highlight.id) else trouble(state, highlight)?.let { Text(it, color = Spark.colors.warm, style = Spark.meta) }
                Row(horizontalArrangement = Arrangement.spacedBy(18.dp)) {
                    if (first != null) PlainButton("看原文") { page.go(highlight.section, first.path.first(), first.start); close() }
                    PlainButton(if (highlight.note.isEmpty()) "写笔记" else "改笔记") { editing = highlight.id }
                }
            }
        }
        ParagraphPanel(page, state)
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
