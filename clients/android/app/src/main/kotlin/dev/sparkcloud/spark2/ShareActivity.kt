package dev.sparkcloud.spark2

import android.content.res.Configuration
import android.graphics.BitmapFactory
import java.io.IOException
import java.io.ByteArrayInputStream
import android.media.ExifInterface
import android.graphics.Matrix
import android.graphics.Bitmap
import android.os.Bundle
import android.text.format.Formatter
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.CompositionLocalProvider
import androidx.activity.compose.BackHandler
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.text
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.NamedFile
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.SitePages
import dev.sparkcloud.spark2.core.WebAddress
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** 「Spark」 in the share sheet of the system. It stores on this phone, and the text of a page is read right after. As `ShareSheet.swift`. */
class ShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        dress()
        val library = (application as SparkApp).session.openLibrary() ?: return finish()
        setContent {
            Dressed(::dress) {
                var shared by remember { mutableStateOf<Incoming?>(null) }
                /** Set once it is stored, with whether the page still has to be read. */
                var saved by rememberSaveable { mutableStateOf<Boolean?>(null) }
                LaunchedEffect(Unit) { shared = Incoming.from(intent, this@ShareActivity) }
                LaunchedEffect(saved) { if (saved != null) { delay(1200); finish() } }
                Box(Modifier.fillMaxSize().clickable(remember { MutableInteractionSource() }, null, onClick = ::finish).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)), Alignment.BottomCenter) {
                    Column(Modifier.widthIn(max = 562.dp).fillMaxWidth().clip(RoundedCornerShape(topStart = 30.dp, topEnd = 30.dp)).background(Spark.colors.paper)
                               .clickable(remember { MutableInteractionSource() }, null) {}.imePadding().navigationBarsPadding()
                               .padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 20.dp), Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
                        Box(Modifier.size(36.dp, 5.dp).clip(CircleShape).background(Spark.colors.rule))
                        val done = saved
                        val now = shared
                        when {
                            done != null -> Receipt(done)
                            now == null -> {
                                SheetHead("Spark", ::finish)
                                Box(Modifier.fillMaxWidth().heightIn(min = 180.dp), Alignment.Center) { Working("正在读取…") }
                                SaveButton("保存", false) {}
                            }
                            else -> CollectForm(library, now, close = ::finish, name = "Spark", pinned = true) {
                                (application as SparkApp).session.stored()
                                saved = now.linkOnly
                            }
                        }
                    }
                }
            }
        }
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        dress()
    }
}

/** Says for a moment that it is stored. */
@Composable
private fun Receipt(isReading: Boolean) = Column(Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 26.dp).semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
                                               Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
    Box(Modifier.size(64.dp).background(Spark.colors.accent, CircleShape), Alignment.Center) {
        Icon(painterResource(R.drawable.check), null, Modifier.size(30.dp), onAccent())
    }
    Text("已保存到这台手机", fontWeight = FontWeight.Medium)
    if (isReading) Meta("正在取网页的正文。")
}

/** White on the accent, and dark where the accent is light. */
@Composable
internal fun onAccent() = if (Spark.colors.isDark) Color(0xFF14213D) else Color.White

/** 「取消」 and the name in the middle. */
@Composable
private fun SheetHead(name: String, close: () -> Unit) = Box(Modifier.fillMaxWidth()) {
    Box(Modifier.align(Alignment.CenterStart)) { PlainButton("取消", run = close) }
    Text(name, Modifier.align(Alignment.Center).padding(horizontal = 56.dp).semantics { heading() }, style = Spark.body.copy(fontWeight = FontWeight.Medium))
}

/** The one button that is filled. */
@Composable
internal fun SaveButton(words: String, enabled: Boolean, run: () -> Unit) =
    Box(Modifier.fillMaxWidth().heightIn(min = 52.dp).alpha(if (enabled) 1f else 0.4f).clip(RoundedCornerShape(16.dp)).background(Spark.colors.accent)
            .clickable(enabled, role = Role.Button, onClick = run), Alignment.Center) {
        Text(words, color = onAccent(), style = Spark.body, fontWeight = FontWeight.Medium)
    }

private const val PAPER = "会取出文字，记成论文。第一页印着 arXiv 编号的，会用编号向 arXiv 查作者和日期。"

/** What will be stored, before it is. With [pinned], what was shared scrolls and the buttons stay where they are. */
@Composable
fun CollectForm(library: Connection, incoming: Incoming, close: () -> Unit, name: String? = "收录到 Spark", pinned: Boolean = false, done: (String) -> Unit) =
    // What was written is kept over a new start, but only for the same content.
    key(incoming.address, incoming.text, incoming.files.map { it.name to it.data.size }) { Form(library, incoming, close, name, pinned, done) }

@Composable
private fun Form(library: Connection, incoming: Incoming, close: () -> Unit, name: String?, pinned: Boolean, done: (String) -> Unit) {
    // The same item twice is stored once, also when the first answer is not seen.
    val id = rememberSaveable { java.util.UUID.randomUUID().toString() }
    var title by rememberSaveable { mutableStateOf(incoming.title) }
    var remark by rememberSaveable { mutableStateOf(incoming.remark) }
    var later by rememberSaveable { mutableStateOf(false) }
    var problem by remember(incoming) { mutableStateOf<String?>(null) }
    var saving by remember(incoming) { mutableStateOf(false) }
    var known by remember(library, incoming) { mutableStateOf<ShelfItem?>(null) }
    val scope = rememberCoroutineScope()
    var reading by remember(library, incoming) { mutableStateOf<ShelfItem?>(null) }
    LaunchedEffect(library, incoming, problem) { known = incoming.address?.let { library.known(it) } }
    reading?.let { item ->
        BackHandler { reading = null }
        val page = remember(library, item) { library.page(item) }
        val state by page.state.collectAsState()
        val worker = library.clipper
        val status = worker?.states?.collectAsState()?.value?.get(item.id)
        LaunchedEffect(page) { page.open(); page.loadPictures() }
        LaunchedEffect(status?.step) { if (status?.step == dev.sparkcloud.spark2.core.Clipper.State.Step.READY) page.open() }
        val appearance = (LocalContext.current.applicationContext as SparkApp).appearance
        Column(Modifier.fillMaxWidth()) {
            SheetHead("已存文章") { reading = null }
            if (worker != null && status?.step == dev.sparkcloud.spark2.core.Clipper.State.Step.FAILED)
                Note(status.reason ?: "没有取到正文", "重试") { scope.launch { worker.retry(item.id) } }
            if (state.document == null) Note(state.problem ?: "正在读取…")
            else CompositionLocalProvider(LocalReadingLook provides ReadingLook(appearance.style)) {
                Extracted(page, item.source.orEmpty(), item.title, state)
            }
        }
        return
    }
    val session = (LocalContext.current.applicationContext as SparkApp).session

    Column(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
        if (name != null) SheetHead(name, close)
        Column((if (pinned) Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()) else Modifier).fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
            problem?.let { Note(it) }
            if (incoming.blocked) Note("链接包含私密参数或无法安全保存，请分享选文。")
            else if (incoming.isEmpty) Box(Modifier.fillMaxWidth().heightIn(min = 160.dp), Alignment.Center) { Text("没有可以收录的内容。", color = Spark.colors.muted) }
            else Preview(incoming, title) { title = it }
            when {
                incoming.selection -> Meta("保存选文")
                incoming.linkOnly && known == null -> Meta("从链接读取")
                incoming.files.isNotEmpty() -> Meta("来自分享文件")
                incoming.text.isNotBlank() -> Meta("来自分享文本")
            }
            known?.let { item -> Note("资料库里已有「${item.title}」。", "打开已存文章") { reading = item } }
            if (!incoming.isEmpty && !(incoming.linkOnly && known != null)) {
                Field(remark, { remark = it }, "备注", hint = "备注（可选）", lines = 4, shape = RoundedCornerShape(16.dp))
                Box(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft).padding(horizontal = 16.dp, vertical = 2.dp)) { Toggle("稍后再读", "", later) { later = it } }
            }
        }
        if (incoming.linkOnly && known != null) return@Column
        SaveButton(if (saving) "正在保存…" else if (incoming.selection) "保存选文" else "保存", !incoming.isEmpty && !saving) {
            saving = true
            scope.launch {
                try {
                    done(library.collect(Clip(title.trim().ifEmpty { incoming.title }, incoming.address, incoming.text, remark.trim(), incoming.files, id, incoming.isGuess && title == incoming.title, selection = incoming.selection), later))
                } catch (failed: LocalLibrary.Problem) {
                    problem = failed.words
                    saving = false
                }
            }
        }
        session.inbox?.takeIf { !incoming.isEmpty && !saving }?.let { inbox ->
            PlainButton("放入收件箱") {
                saving = true
                scope.launch {
                    try {
                        inbox.collect(Clip(title.trim().ifEmpty { incoming.title }, incoming.address, incoming.text,
                            remark.trim(), incoming.files, id, selection = incoming.selection))
                        close()
                    } catch (failure: Exception) {
                        if (failure is kotlinx.coroutines.CancellationException) throw failure
                        problem = "没有存入收件箱。请检查本机存储后重试。"
                    } finally {
                        saving = false
                    }
                }
            }
        }
        // With nothing to store there is nothing to say about where it goes.
        if (!incoming.isEmpty) Text(if (session.isPaired) "先存在这台手机上。打开了资料库同步时，也会存到你的服务，只有你能看到。" else "只存在这台手机上，不上传。",
             Modifier.fillMaxWidth().clearAndSetSemantics {}, Spark.colors.muted, style = Spark.meta, textAlign = TextAlign.Center)
    }
}

/** The card with what was shared: what it becomes, its title, where it is from and what it holds. */
@Composable
private fun Preview(incoming: Incoming, title: String, change: (String) -> Unit) =
    Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(20.dp)).background(Spark.colors.soft).padding(16.dp), Arrangement.spacedBy(8.dp)) {
        Text(if (incoming.isPaper) "论文" else "剪藏", color = Spark.colors.accent, style = Spark.meta, fontWeight = FontWeight.Medium)
        BasicTextField(title, change, Modifier.fillMaxWidth().semantics { contentDescription = "标题" }, maxLines = 4,
                       textStyle = Spark.heading.copy(color = Spark.colors.ink), cursorBrush = SolidColor(Spark.colors.accent),
                       decorationBox = { field -> if (title.isEmpty()) Text("标题", color = Spark.colors.muted, style = Spark.heading); field() })
        incoming.address?.let { Origin(it) }
        if (incoming.text.isEmpty()) SitePages.notice(incoming.address)?.let { Meta(it) }
        if (incoming.text.isNotEmpty()) Text(incoming.text.take(600), maxLines = 4, overflow = TextOverflow.Ellipsis)
        Attached(incoming)
        if (incoming.tooLarge > 0) Warning("合计超过10 MB，${incoming.tooLarge}个文件未收录")
        if (incoming.tooMany > 0) Warning("超过32个，${incoming.tooMany}个文件未收录")
        if (incoming.missed > 0) Warning("${incoming.missed}项没读到，未收录")
    }

@Composable
private fun Warning(words: String) = Text(words, color = Spark.colors.warm, style = Spark.meta)

/** The first letter of the site and its name. The whole address is read aloud. */
@Composable
private fun Origin(address: String) {
    val host = remember(address) { (WebAddress.host(address) ?: address).removePrefix("www.") }
    Row(Modifier.clearAndSetSemantics { text = AnnotatedString(address) }, Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        // The box grows with the letters, and a line as high as a letter keeps it in the middle.
        Box(Modifier.size(with(LocalDensity.current) { 22.sp.toDp() }).background(Spark.colors.accent, RoundedCornerShape(6.dp)), Alignment.Center) {
            Text(host.take(1).uppercase(), color = onAccent(), fontSize = 12.sp, lineHeight = 12.sp, fontWeight = FontWeight.Medium)
        }
        Text(host, color = Spark.colors.muted, style = Spark.meta, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
    }
}

private fun isPicture(name: String) = name.substringAfterLast('.', "").lowercase() in listOf("jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "avif")

@Composable
private fun Attached(incoming: Incoming) {
    val context = LocalContext.current
    val pictures = incoming.files.filter { isPicture(it.name) }
    if (pictures.size == incoming.files.size && pictures.isNotEmpty()) {
        // Two rows. The last place says how many more there are.
        val shown = if (pictures.size > 8) 7 else pictures.size
        for (row in (0 until minOf(pictures.size, 8)).chunked(4)) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
            for (at in row) Box(Modifier.weight(1f).aspectRatio(1f).clip(RoundedCornerShape(10.dp)).background(Spark.colors.side), Alignment.Center) {
                if (at < shown) Thumbnail(pictures[at]) else Text("+${pictures.size - shown}", color = Spark.colors.muted, fontWeight = FontWeight.Medium)
            }
            repeat(4 - row.size) { Spacer(Modifier.weight(1f)) }
        }
        Meta("${pictures.size}张图片，合计${Formatter.formatShortFileSize(context, pictures.sumOf { it.data.size.toLong() })}")
    } else {
        for (file in incoming.files) Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.widthIn(min = 44.dp).heightIn(min = 56.dp).background(Spark.colors.paper, RoundedCornerShape(6.dp)).border(1.dp, Spark.colors.rule, RoundedCornerShape(6.dp)), Alignment.Center) {
                Text(file.name.substringAfterLast('.', "").uppercase().take(4), color = Spark.colors.accent, fontSize = 11.sp, fontWeight = FontWeight.Medium)
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(file.name, maxLines = 2, overflow = TextOverflow.MiddleEllipsis)
                Meta(Formatter.formatShortFileSize(context, file.data.size.toLong()))
            }
        }
        if (incoming.isPaper) Meta(PAPER)
    }
}

/** A small picture for the card, read at about its size. */
/** A camera writes how it was held beside the picture, and leaves the picture as the sensor saw it. */
private fun upright(picture: Bitmap, data: ByteArray): Bitmap {
    val turn = try { ExifInterface(ByteArrayInputStream(data)).getAttributeInt(ExifInterface.TAG_ORIENTATION, 1) } catch (_: IOException) { 1 }
    val degrees = when (turn) { 3, 4 -> 180f; 5, 6 -> 90f; 7, 8 -> 270f; else -> 0f }
    val mirrored = turn == 2 || turn == 4 || turn == 5 || turn == 7
    if (degrees == 0f && !mirrored) return picture
    val matrix = Matrix().apply { postRotate(degrees); if (mirrored) postScale(-1f, 1f) }
    return Bitmap.createBitmap(picture, 0, 0, picture.width, picture.height, matrix, true)
}

@Composable
private fun Thumbnail(file: NamedFile) {
    val picture by produceState<ImageBitmap?>(null, file) {
        value = withContext(Dispatchers.IO) {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(file.data, 0, file.data.size, bounds)
            var sample = 1
            while (minOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= 200) sample *= 2
            BitmapFactory.decodeByteArray(file.data, 0, file.data.size, BitmapFactory.Options().apply { inSampleSize = sample })?.let { upright(it, file.data) }?.asImageBitmap()
        }
    }
    picture?.let { Image(it, file.name, Modifier.fillMaxSize(), contentScale = ContentScale.Crop) }
}
