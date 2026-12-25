package dev.sparkcloud.spark2

import android.content.res.Configuration
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.SitePages
import kotlinx.coroutines.launch

/** 「收录到 Spark」 in the share sheet of the system. It stores on this phone, and the text of a page is read right after. */
class ShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        dress()
        val library = (application as SparkApp).session.openLibrary() ?: return finish()
        setContent {
            Dressed(::dress) {
                var shared by remember { mutableStateOf<Incoming?>(null) }
                LaunchedEffect(Unit) { shared = Incoming.from(intent, this@ShareActivity) }
                Box(Modifier.fillMaxSize().clickable(remember { MutableInteractionSource() }, null, onClick = ::finish).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal)), Alignment.BottomCenter) {
                    Column(Modifier.widthIn(max = 562.dp).fillMaxWidth().clip(RoundedCornerShape(topStart = 20.dp, topEnd = 20.dp)).background(Spark.colors.paper)
                               .clickable(remember { MutableInteractionSource() }, null) {}.imePadding().navigationBarsPadding()
                               .verticalScroll(rememberScrollState()).padding(21.dp), Arrangement.spacedBy(14.dp)) {
                        val now = shared
                        if (now == null) Working("正在读取…") else CollectForm(library, now, close = ::finish) {
                            (application as SparkApp).session.stored()
                            Toast.makeText(this@ShareActivity, if (now.address != null && now.text.isEmpty()) "已存进本机资料库，正在取正文" else "已存进本机资料库", Toast.LENGTH_SHORT).show()
                            finish()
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

private const val PAPER = "会取出文字，记成论文。第一页印着 arXiv 编号的，会用编号向 arXiv 查作者和日期。"

/** What will be stored, before it is. */
@Composable
fun CollectForm(library: Connection, incoming: Incoming, close: () -> Unit, done: (String) -> Unit) =
    // What was written is kept over a new start, but only for the same content.
    key(incoming.address, incoming.text, incoming.files.map { it.name to it.data.size }) { Form(library, incoming, close, done) }

@Composable
private fun Form(library: Connection, incoming: Incoming, close: () -> Unit, done: (String) -> Unit) {
    // The same item twice is stored once, also when the first answer is not seen.
    val id = rememberSaveable { java.util.UUID.randomUUID().toString() }
    var title by rememberSaveable { mutableStateOf(incoming.title) }
    var remark by rememberSaveable { mutableStateOf(incoming.remark) }
    var later by rememberSaveable { mutableStateOf(false) }
    var problem by remember(incoming) { mutableStateOf<String?>(null) }
    var saving by remember(incoming) { mutableStateOf(false) }
    var known by remember(incoming) { mutableStateOf<ShelfItem?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(incoming) { known = incoming.address?.let { library.known(it) } }

    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        PlainButton("取消", run = close)
        Text("收录到 Spark", style = Spark.body.copy(fontWeight = androidx.compose.ui.text.font.FontWeight.SemiBold))
        PlainButton(if (saving) "正在存…" else "存下", if (incoming.isEmpty || saving) Spark.colors.muted else Spark.colors.accent) {
            if (incoming.isEmpty || saving) return@PlainButton
            saving = true
            scope.launch {
                try {
                    done(library.collect(Clip(title.trim().ifEmpty { incoming.title }, incoming.address, incoming.text, remark.trim(), incoming.files, id, incoming.isGuess && title == incoming.title), later))
                } catch (failed: LocalLibrary.Problem) {
                    problem = failed.words
                    saving = false
                }
            }
        }
    }
    problem?.let { Note(it) }
    if (incoming.isEmpty) Note("没有可以收录的内容。")
    known?.let { Note("资料库里已有「${it.title}」，来自同一个网页。仍可再存一份。") }
    Field(title, { title = it }, "标题", hint = "标题")
    incoming.address?.let { Meta(it) }
    if (incoming.text.isEmpty()) SitePages.notice(incoming.address)?.let { Meta(it) }
    if (incoming.isPaper) Meta(PAPER)
    if (incoming.text.isNotEmpty()) Text(incoming.text.take(600), maxLines = 5, overflow = TextOverflow.Ellipsis, color = Spark.colors.muted)
    incoming.files.forEach { Meta("${it.name}　${maxOf(1, it.data.size / 1024)} KB") }
    if (incoming.tooLarge > 0) Note("有 ${incoming.tooLarge} 个文件放不下，不会收录。一次合计不超过 10 MB。")
    if (incoming.tooMany > 0) Note("有 ${incoming.tooMany} 个文件不会收录。一次最多 32 个。")
    if (incoming.missed > 0) Note("有 ${incoming.missed} 项没有读到，不会收录。")
    Field(remark, { remark = it }, "备注", hint = "备注（可选）", lines = 4)
    Toggle("稍后再读", "", later) { later = it }
    Meta(if (session.isPaired) "先存在这台手机上。打开了资料库同步时，也会存到你的服务，只有你能看到。" else "只存在这台手机上，不上传。", Modifier.clearAndSetSemantics {})
}
