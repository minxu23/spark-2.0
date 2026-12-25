package dev.sparkcloud.spark2

import android.graphics.Bitmap
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Unused
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** What takes room without any use. It is looked for only when the person opens this page, and nothing goes before they say so. */
@Composable
fun CleanupScreen(connection: Connection, close: () -> Unit) {
    val context = LocalContext.current
    val session = session
    var tries by remember { mutableStateOf(0) }
    var found by remember { mutableStateOf<Unused?>(null) }
    var isBroken by remember { mutableStateOf(false) }
    var chosen by remember { mutableStateOf(emptySet<Unused.Picture>()) }
    var remains by remember { mutableStateOf(true) }
    var asking by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(connection, tries) {
        found = null
        found = connection.unused()
        isBroken = found == null
        chosen = found?.pictures.orEmpty().filter { !it.isRecent }.toSet()
    }
    BackHandler { if (!busy) close() }
    SheetFrame("清理", "关闭", { if (!busy) close() }) {
        val now = found
        val hasRemains = (now?.remains ?: 0) > 0 && remains
        val bytes = chosen.sumOf { it.bytes } + if (hasRemains) now!!.remainingBytes else 0
        LazyColumn(Modifier.fillMaxWidth().weight(1f), horizontalAlignment = Alignment.CenterHorizontally) {
            when {
                isBroken -> item { Inset { Note("资料库暂时读不出来。", "重试") { isBroken = false; tries += 1 } } }
                now == null -> item { Inset { Working("正在查找…") } }
                now.pictures.isEmpty() && now.remains == 0 -> item { Inset { Note("没有可以清理的内容。") } }
                else -> {
                    if (now.remains > 0) item("remains") { Wide { Check("残留文件", "${now.remains} 个，${bytesText(now.remainingBytes)}。写入中断时留下的，没有文章用到。", remains) { remains = it } } }
                    if (now.pictures.isNotEmpty()) item("title") {
                        SectionTitle("没有用到的图片") { Meta("${now.pictures.size} 张") }
                        Wide { Meta("所在的文章里没有提到它们。一天内改过的文章不预先勾选。") }
                    }
                    items(now.pictures, { it.article + "/" + it.name }) { one ->
                        Wide { Check(one.title, "${one.name}，${bytesText(one.bytes)}" + if (one.isRecent) "，一天内改过" else "", one in chosen, { Preview(connection, one) }) { on -> chosen = if (on) chosen + one else chosen - one } }
                    }
                }
            }
        }
        if (now != null && (now.pictures.isNotEmpty() || now.remains > 0)) Wide {
            Column(Modifier.padding(vertical = 12.dp)) { PrimaryButton(if (busy) "正在清理…" else "清理（${bytesText(bytes)}）", !busy && (chosen.isNotEmpty() || hasRemains)) { asking = true } }
        }
        if (asking) Question({ asking = false }, {
            PlainButton("删除", Spark.colors.warm) {
                asking = false
                busy = true
                session.work {
                    val (freed, words) = connection.clean(chosen.toList(), hasRemains)
                    busy = false
                    tell(context, listOfNotNull("腾出 ${bytesText(freed)}。", words).joinToString(""))
                    tries += 1
                }
            }
        }, dismissButton = { PlainButton("取消") { asking = false } }, title = { Text(if (chosen.isEmpty()) "删除残留文件？" else "删除 ${chosen.size} 张图片？") },
                             text = { Text("删除后不能恢复。" + if (chosen.isEmpty()) "" else "文章的文字不变。已经同步的文章，服务上的这些图片也会去掉。") })
    }
}

@Composable
private fun Check(title: String, detail: String, on: Boolean, picture: (@Composable () -> Unit)? = null, change: (Boolean) -> Unit) = Column {
    Row(Modifier.fillMaxWidth().toggleable(on, role = Role.Checkbox, onValueChange = change).padding(vertical = 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Icon(painterResource(if (on) R.drawable.picked else R.drawable.unpicked), null, Modifier.size(22.dp), if (on) Spark.colors.accent else Spark.colors.muted)
        picture?.invoke()
        Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) { Text(title, maxLines = 2, overflow = TextOverflow.Ellipsis); Meta(detail) }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
private fun Preview(connection: Connection, of: Unused.Picture) {
    val shown by produceState<Bitmap?>(null, of) {
        val data = connection.picture(of) ?: return@produceState
        value = withContext(Dispatchers.Default) { if (Pictures.size(data) == null) null else Pictures.shown(data) }
    }
    Box(Modifier.size(52.dp).clip(RoundedCornerShape(6.dp)).background(Spark.colors.side)) { shown?.let { Image(it.asImageBitmap(), null, Modifier.size(52.dp), contentScale = ContentScale.Crop) } }
}
