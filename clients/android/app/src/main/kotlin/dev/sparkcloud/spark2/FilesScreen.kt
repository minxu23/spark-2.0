package dev.sparkcloud.spark2

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color as Paint
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.ColorMatrix
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.runtime.saveable.rememberSaveable
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.webkit.MimeTypeMap
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.annotation.RequiresApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculateCentroid
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.derivedStateOf
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ReaderPage
import java.io.File
import java.io.IOException
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/** The files that came with an article. */
@Composable
fun FilesScreen(page: ReaderPage, open: (String) -> Unit, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    BackHandler(onBack = close)
    LaunchedEffect(page, state.document?.rev) {
        if (state.document == null) page.open()
        page.loadFiles()
    }
    Sheet("附件", "关闭", close) {
        when {
            state.pictures == ReaderPage.Pictures.FAILED -> Note("附件没有取到。", "重试") { scope.launch { page.loadFiles() } }
            state.pictures != ReaderPage.Pictures.READY -> Working("正在读取附件…")
            state.files.isEmpty() -> Meta("这篇没有附件。")
            else -> Column {
                state.files.keys.sorted().forEach { name ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable(role = Role.Button) { open(name) }.padding(vertical = 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                        Text(name, Modifier.weight(1f))
                        Meta(bytesText(state.files[name]?.size?.toLong() ?: 0))
                    }
                    HorizontalDivider(color = Spark.colors.rule)
                }
            }
        }
    }
}

/** One file over the article: a picture or a PDF. Everything else goes to the app for it. */
private val pdfRailThreshold = 650.dp

@Composable
fun FileScreen(page: ReaderPage, name: String, readText: (() -> Unit)?, close: () -> Unit) {
    val state by page.state.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    BackHandler(onBack = close)
    LaunchedEffect(page, state.document?.rev) {
        if (state.document == null) page.open()
        page.loadFiles()
    }
    val data = state.files[name]
    val type = remember(name) { MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream" }
    val nightPdf = Spark.colors.isDark && Spark.colors.isCloudPalette && data != null && isPDF(name, data)
    var original by rememberSaveable(name, page.item.id) { mutableStateOf(false) }
    val keeper = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument(type)) { place ->
        if (place != null && data != null) scope.launch { tell(context, if (context.keep(data, place)) "已存到手机" else "没有存下，请检查剩余空间。") }
    }
    val brainPdf = Spark.colors.isCloudPalette && name.endsWith(".pdf", true)
    BoxWithConstraints(Modifier.fillMaxSize().pointerInput(Unit) {}.background(if (brainPdf) Spark.colors.paper else Spark.colors.side).safeDrawingPadding()) {
        val wide = maxWidth >= pdfRailThreshold
        Column(Modifier.fillMaxSize()) {
            if (brainPdf && wide) {
                Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = Blue.margin),
                    verticalAlignment = Alignment.CenterVertically) { BrainBrand() }
            }
            Row(Modifier.fillMaxWidth().padding(horizontal = Blue.margin), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                PlainButton("关闭", run = close)
                Text(name, Modifier.weight(1f).semantics { heading() }, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (nightPdf) PlainButton(if (original) "夜间" else "原色") { original = !original }
                if (readText != null && name.endsWith(".pdf", true)) PlainButton("文字稿", run = readText)
            }
            Box(Modifier.weight(1f).fillMaxWidth(), Alignment.Center) {
                when {
                    data != null -> if (isPDF(name, data)) Pages(page, name, data, nightPdf && !original) else Picture(data)
                    state.pictures == ReaderPage.Pictures.FAILED -> Inset { Note("附件没有取到。", "重试") { scope.launch { page.loadFiles() } } }
                    state.pictures == ReaderPage.Pictures.READY || state.problem != null -> Inset { Note("这个附件缺失或已损坏。") }
                    else -> Working("正在读取附件…")
                }
            }
            if (data != null) Row(Modifier.fillMaxWidth(), Arrangement.SpaceEvenly) {
                PlainButton("分享") { context.lend(name, data, sends = true) }
                PlainButton("存到手机") { try { keeper.launch(name.substringAfterLast('/')) } catch (_: android.content.ActivityNotFoundException) { tell(context, "这台手机没有可以选择位置的应用。") } }
                PlainButton("用其他应用打开") { context.lend(name, data) }
            }
        }
    }
}

/** A file that is only in memory and stays there. It goes to no other app. */
@Composable
fun PrivateFileScreen(page: ReaderPage, name: String, data: ByteArray, close: () -> Unit) {
    BackHandler(onBack = close)
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.side).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 21.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            PlainButton("关闭", run = close)
            Text(name, Modifier.weight(1f).semantics { heading() }, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Box(Modifier.weight(1f).fillMaxWidth(), Alignment.Center) { if (isPDF(name, data)) Pages(page, name, data, night = false) else Picture(data, "手机上还不能预览这种文件。") }
    }
}

private fun isPDF(name: String, data: ByteArray) = name.lowercase().endsWith(".pdf") || data.size > 4 && String(data, 0, 4, Charsets.ISO_8859_1) == "%PDF"

private suspend fun Context.keep(data: ByteArray, place: Uri): Boolean = withContext(Dispatchers.IO) {
    try { contentResolver.openOutputStream(place, "wt")?.use { it.write(data) } != null } catch (_: IOException) { false } catch (_: SecurityException) { false }
}

/** Where a picture was moved to, and how large it is. */
private class Stand { var scale by mutableFloatStateOf(1f); var move by mutableStateOf(Offset.Zero) }

@Composable
private fun Picture(data: ByteArray, unknown: String = "手机上还不能预览这种文件。可以用其他应用打开。") {
    var shown by remember(data) { mutableStateOf<Bitmap?>(null) }
    var damaged by remember(data) { mutableStateOf(false) }
    LaunchedEffect(data) {
        shown = withContext(Dispatchers.Default) { if (Pictures.size(data) == null) null else Pictures.shown(data) }
        damaged = shown == null
    }
    val picture = shown
    if (damaged) return Inset { Note(unknown) }
    if (picture == null) return Working("正在读取附件…")
    val stand = remember(data) { Stand() }
    BoxWithConstraints(Modifier.fillMaxSize().clipToBounds()) {
        val width = constraints.maxWidth.toFloat()
        val height = constraints.maxHeight.toFloat()
        val fit = min(width / picture.width, height / picture.height)
        /** Keeps the edges of the picture at the edges of the screen. */
        fun place(scale: Float, move: Offset) {
            stand.scale = scale.coerceIn(1f, 8f)
            val x = max(0f, (picture.width * fit * stand.scale - width) / 2)
            val y = max(0f, (picture.height * fit * stand.scale - height) / 2)
            stand.move = Offset(move.x.coerceIn(-x, x), move.y.coerceIn(-y, y))
        }
        Image(picture.asImageBitmap(), "图片，双击放大", Modifier.fillMaxSize()
            .pointerInput(picture, width, height) { detectTapGestures(onDoubleTap = { at ->
                val middle = Offset(width / 2, height / 2)
                // A long picture grows to the width of the screen, where its words can be read.
                val large = max(2.5f, width / (picture.width * fit))
                if (stand.scale > 1.01f) place(1f, Offset.Zero) else place(large, (middle - at) * (large - 1))
            }) }
            .pointerInput(picture, width, height) {
                awaitEachGesture {
                    awaitFirstDown(requireUnconsumed = false)
                    do {
                        val event = awaitPointerEvent()
                        val zoom = event.calculateZoom()
                        if (event.changes.size > 1 || stand.scale > 1f) {
                            val from = event.calculateCentroid(useCurrent = false).takeIf { it.isSpecifiedPoint() } ?: Offset.Zero
                            val away = from - Offset(width / 2, height / 2) - stand.move
                            val before = stand.scale
                            val after = (before * zoom).coerceIn(1f, 8f)
                            place(after, stand.move + event.calculatePan() - away * (after / before - 1))
                            event.changes.forEach { if (it.positionChanged()) it.consume() }
                        }
                    } while (event.changes.any { it.pressed })
                }
            }
            .graphicsLayer { scaleX = stand.scale; scaleY = stand.scale; translationX = stand.move.x; translationY = stand.move.y }, contentScale = ContentScale.Fit)
    }
}

private fun Offset.isSpecifiedPoint() = !x.isNaN() && !y.isNaN()

/** The renderer of the system opens one page at a time. */
private class Paper(private val file: ParcelFileDescriptor, private val renderer: PdfRenderer) {
    private val turn = Mutex()
    private var isOpen = true
    val count = renderer.pageCount

    suspend fun size(index: Int): Pair<Int, Int>? = page(index) { it.width to it.height }

    suspend fun draw(index: Int, width: Int): Bitmap? = page(index) { page ->
        val height = (width.toDouble() * page.height / max(1, page.width)).roundToInt().coerceAtLeast(1)
        val fits = min(1.0, sqrt(12_000_000.0 / (width.toDouble() * height)))
        try {
            Bitmap.createBitmap(max(1, (width * fits).toInt()), max(1, (height * fits).toInt()), Bitmap.Config.ARGB_8888).also {
                it.eraseColor(Paint.WHITE)
                page.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            }
        } catch (_: OutOfMemoryError) { null }
    }

    private suspend fun <T> page(index: Int, use: (PdfRenderer.Page) -> T?): T? = withContext(Dispatchers.IO) {
        turn.withLock { if (!isOpen) null else try { renderer.openPage(index).use(use) } catch (_: RuntimeException) { null } }
    }

    suspend fun close() = withContext(Dispatchers.IO + NonCancellable) {
        turn.withLock { if (isOpen) { isOpen = false; renderer.close(); file.close() } }
    }

    companion object {
        class Locked : Exception()

        @RequiresApi(Build.VERSION_CODES.R)
        private fun memory(data: ByteArray): ParcelFileDescriptor {
            val file = try { Os.memfd_create("page", 0) } catch (problem: ErrnoException) { throw IOException(problem) }
            try {
                var written = 0
                while (written < data.size) written += Os.write(file, data, written, data.size - written)
                Os.lseek(file, 0, OsConstants.SEEK_SET)
                return ParcelFileDescriptor.dup(file)
            } catch (problem: ErrnoException) { throw IOException(problem) } finally { Os.close(file) }
        }

        /** The system wants a file, which has no name any more once it is open. */
        suspend fun open(context: Context, data: ByteArray): Paper? = withContext(Dispatchers.IO) {
            var held: ParcelFileDescriptor? = null
            try {
                // Newer systems keep such a file in memory.
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) held = memory(data)
                else {
                    val file = File.createTempFile("page", ".pdf", context.cacheDir)
                    try {
                        file.writeBytes(data)
                        held = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                    } finally { file.delete() }
                }
                PdfRenderer(held!!).takeIf { it.pageCount > 0 }?.let { Paper(held, it) }
            } catch (_: SecurityException) { held?.close(); throw Locked() } catch (_: IOException) { held?.close(); null }
        }
    }
}

@Composable
private fun Pages(page: ReaderPage, name: String, data: ByteArray, night: Boolean) {
    val context = LocalContext.current
    val session = (context.applicationContext as SparkApp).session
    var paper by remember(data) { mutableStateOf<Paper?>(null) }
    var problem by remember(data) { mutableStateOf<String?>(null) }
    LaunchedEffect(data) {
        try { paper = Paper.open(context, data); if (paper == null) problem = "这个 PDF 打不开，可能已损坏。" }
        catch (_: Paper.Companion.Locked) { problem = "这个 PDF 设了密码，请用其他应用打开。" }
    }
    DisposableEffect(data) { onDispose { paper?.let { session.work { it.close() } } } }
    problem?.let { return Inset { Note(it) } }
    val now = paper ?: return Working("正在打开…")
    val rows = rememberLazyListState(page.page(name).coerceIn(0, now.count - 1))
    val scope = rememberCoroutineScope()
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= pdfRailThreshold
        var openWide by rememberSaveable(name, page.item.id) { mutableStateOf(true) }
        var openNarrow by rememberSaveable(name, page.item.id) { mutableStateOf(false) }
        val directory = if (wide) openWide else openNarrow
        fun directory(show: Boolean) { if (wide) openWide = show else openNarrow = show }
        val current by remember(rows) { derivedStateOf { rows.firstVisibleItemIndex } }
        fun goToPage(index: Int) {
            if (!wide) directory(false)
            scope.launch { rows.scrollToItem(index.coerceIn(0, now.count - 1)) }
        }
        LaunchedEffect(rows, current) { page.keepPage(name, current) }
        BackHandler(directory && !wide) { directory(false) }
        Column(Modifier.fillMaxSize()) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                PlainButton(if (directory) "收起目录" else "目录") { directory(!directory) }
                if (current > 0) PlainButton("上一页") { goToPage(current - 1) }
                else Meta("上一页")
                Meta("${current + 1} / ${now.count}")
                if (current + 1 < now.count) PlainButton("下一页") { goToPage(current + 1) }
                else Meta("下一页")
            }
            Box(Modifier.fillMaxSize()) {
                val menu: @Composable (Modifier) -> Unit = { modifier ->
                    val directoryRows = rememberLazyListState(current)
                    LaunchedEffect(current, directoryRows) {
                        if (directoryRows.layoutInfo.visibleItemsInfo.none { it.index == current }) directoryRows.scrollToItem(current)
                    }
                    LazyColumn(modifier.padding(horizontal = 20.dp), state = directoryRows) {
                        items(now.count) { index ->
                            SideLine("第 ${index + 1} 页", isNow = current == index) { goToPage(index) }
                        }
                    }
                }
                Row(Modifier.fillMaxSize()) {
                    Column(Modifier.weight(1f)) {
                        if (!wide && directory) menu(Modifier.fillMaxWidth().heightIn(max = 180.dp))
                        RenderPages(now, rows, night)
                    }
                    if (wide && directory) {
                        androidx.compose.material3.VerticalDivider(color = Spark.colors.rule)
                        menu(Modifier.width(detailRailWidth))
                    }
                }
            }
        }
    }
}

@Composable
private fun RenderPages(now: Paper, rows: LazyListState, night: Boolean) {
    // Invert luminance, retaining chroma for plots. Never change the source or the cached bitmap.
    val tint = remember(night) {
        if (!night) null else ColorFilter.colorMatrix(ColorMatrix(floatArrayOf(
            .45f, -1.1f, -.11f, 0f, 232f,
            -.33f, -.32f, -.11f, 0f, 232f,
            -.33f, -1.1f, .67f, 0f, 236f,
            0f, 0f, 0f, 1f, 0f
        )))
    }
    var zoom by rememberSaveable { mutableFloatStateOf(1f) }
    val side = rememberScrollState()
    // Where the left edge belongs, so that what lies between the fingers stays there.
    var edge by rememberSaveable { mutableFloatStateOf(0f) }
    LaunchedEffect(zoom) {
        // The pages must have their new width first.
        withFrameNanos {}
        side.scrollTo(edge.roundToInt())
    }
    val sizes = remember(now) { mutableMapOf<Int, Float>() }
    var previousWidth by rememberSaveable { mutableFloatStateOf(0f) }
    BoxWithConstraints(Modifier.fillMaxSize().onSizeChanged { size ->
        if (size.width > 0) {
            if (previousWidth > 0f && previousWidth != size.width.toFloat()) {
                val scale = size.width / previousWidth
                rows.requestScrollToItem(rows.firstVisibleItemIndex, (rows.firstVisibleItemScrollOffset * scale).roundToInt())
                edge = side.value * scale
                side.dispatchRawDelta(edge - side.value)
            }
            previousWidth = size.width.toFloat()
        }
    }) {
        val width = maxWidth * zoom
        val pixels = with(LocalDensity.current) { maxWidth.roundToPx() }
        LazyColumn(Modifier.fillMaxSize().pointerInput(Unit) {
            awaitEachGesture {
                awaitFirstDown(requireUnconsumed = false)
                var isPinching = false
                do {
                    val event = awaitPointerEvent()
                    // One finger goes on moving the pages.
                    if (event.changes.count { it.pressed } > 1) {
                        if (!isPinching) { isPinching = true; edge = side.value.toFloat() }
                        val before = zoom
                        zoom = (before * event.calculateZoom()).coerceIn(1f, 4f)
                        val grown = zoom / before
                        val middle = event.calculateCentroid()
                        if (grown != 1f && middle != Offset.Unspecified) {
                            edge = ((edge + middle.x) * grown - middle.x).coerceAtLeast(0f)
                            rows.requestScrollToItem(rows.firstVisibleItemIndex, ((rows.firstVisibleItemScrollOffset + middle.y) * grown - middle.y).roundToInt())
                        }
                        event.changes.forEach { it.consume() }
                    }
                } while (event.changes.any { it.pressed })
            }
        }.horizontalScroll(side).width(width), rows, contentPadding = androidx.compose.foundation.layout.PaddingValues(bottom = (maxHeight - 48.dp).coerceAtLeast(0.dp)), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            items(now.count) { index ->
                var shape by remember { mutableFloatStateOf(sizes[index] ?: sizes.values.firstOrNull() ?: 0.707f) }
                var shown by remember { mutableStateOf<Bitmap?>(null) }
                // Sharp letters again once the fingers have left, in steps so that not every movement draws.
                val steps = if (zoom > 2.2f) 3 else if (zoom > 1.3f) 2 else 1
                LaunchedEffect(steps, pixels) {
                    now.size(index)?.let { (wide, high) -> shape = wide.toFloat() / max(1, high); sizes[index] = shape }
                    now.draw(index, pixels * steps)?.let { shown = it }
                }
                Box(Modifier.fillMaxWidth().aspectRatio(shape).background(if (night) Spark.colors.paper else androidx.compose.ui.graphics.Color.White), Alignment.Center) {
                    shown?.let { Image(it.asImageBitmap(), "第${index + 1}页，共${now.count}页", Modifier.fillMaxSize(), contentScale = ContentScale.Fit, colorFilter = tint) } ?: Meta("${index + 1}")
                }
            }
        }
    }
}
