package dev.sparkcloud.spark2

import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.font.FontWeight
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.MacSync
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.setSyncsFeeds
import kotlinx.coroutines.launch

/** The sync with the person's own Mac, on the page 「我的」. The words are those of `MacView.swift`. */
@Composable
internal fun MacPanel(session: MobileSession, add: () -> Unit) {
    val mac = session.mac ?: return
    val state by mac.state.collectAsStateWithLifecycle()
    val app = androidx.compose.ui.platform.LocalContext.current.applicationContext as SparkApp
    val usb by app.usb.state.collectAsStateWithLifecycle()
    if (usb != MacAccessory.State.ABSENT) Panel {
        Text("USB 数据线", fontWeight = FontWeight.Medium)
        when (usb) {
            MacAccessory.State.CONNECTED -> {
                Meta("USB 配件已授权。请在 Mac 的「同步到手机和平板」中连接 Fold 7。")
                PlainButton("断开数据线同步") { app.usb.pause() }
            }
            MacAccessory.State.ASKING -> Meta("请在系统提示中允许 Spark 使用 USB 配件。")
            else -> PlainButton("连接数据线") { app.usb.connect() }
        }
    }
    val scope = rememberCoroutineScope()
    var leaving by remember { mutableStateOf(false) }
    var unheard by remember { mutableStateOf(false) }
    // Before the return below: the phone is no longer paired by the time the Mac fails to answer.
    if (unheard) Question({ unheard = false }, { PlainButton("知道了") { unheard = false } }, title = { Text("Mac 没有收到") }, text = { Text("手机这边已经断开。请在 Mac 上的设备列表里移除这部手机。") })
    Panel {
        if (!Spark.colors.isCloudPalette) Text("我的 Mac", fontWeight = FontWeight.Medium)
        if (!state.isPaired) {
            Meta("在 Mac 上的 Spark 打开「与手机和平板同步」，扫那里的二维码。资料库、划线笔记和研究项目会在两边保持一致。" + if (usb == MacAccessory.State.CONNECTED) "可以通过已授权的数据线同步。" else "请连接同一局域网。")
            state.problem?.let { Note(it) }
            PlainButton("扫码连接 Mac", run = add)
            return@Panel
        }
        if (state.name.isNotEmpty()) Meta(state.name)
        Fact("上次同步", state.last?.let { (if (isToday(it)) "今天" else shortDay(it)) + timeText(it) } ?: "还没有完成过")
        val progress = state.progress
        when {
            state.isWaiting -> Working("Mac 正在整理资料库…")
            progress != null -> Working("正在同步 ${progress.first} / ${progress.second}")
            state.isWorking -> Working("正在同步…")
        }
        state.problem?.let { Note(it) }
        if (state.isAway) Meta("现在连不上 Mac。请确认 Mac 上的 Spark 已开启同步，并检查连接。")
        if (state.isAsked) Note("手机上删掉的文章比较多，请到 Mac 上确认。")
        Listed("两边都改过", "手机上的版本保留着，没有被覆盖。", state.held)
        Listed("留在 Mac 上的大文件", "", state.left)
        Listed("没能写回 Mac", "这几篇的改动还只在这部手机上。", state.unsent)
        Toggle("同步订阅", "打开时两边的订阅合成一份，不会删掉哪一边的。之后在一边添加或退订，另一边也会跟着变。地址里带密钥的私人订阅只留在原来的设备上。关掉后两边各自保留现有的订阅。", state.feeds.isOn) { on ->
            mac.setSyncsFeeds(on)
            if (on) session.work { mac.run() }
        }
        state.feeds.problem?.let { Note(it) }
        if (state.feeds.isOn && state.feeds.problem == null) Meta(listOfNotNull("两边都有${state.feeds.shared}个订阅",
            (state.feeds.secretThere + state.feeds.secretHere).takeIf { it > 0 }?.let { "${it}个私人订阅不同步" }, state.feeds.unreadable.takeIf { it > 0 }?.let { "${it}个只有 Mac 能读" }).joinToString("，") + "。")
        PlainButton("立即同步") { if (!state.isWorking) scope.launch { mac.run() } }
        PlainButton("断开这台 Mac", Spark.colors.warm) { leaving = true }
    }
    BatchQueueSection(mac)
    if (state.isPaired && leaving) Question({ leaving = false }, { PlainButton("断开", Spark.colors.warm) { leaving = false; session.work { if (!mac.disconnect()) unheard = true } } },
                          dismissButton = { PlainButton("取消") { leaving = false } }, title = { Text("断开这台 Mac？") }, text = { Text("已经同步到手机上的文章和笔记都留着。再次同步需要重新扫码。") })
}

@Composable
private fun Listed(title: String, about: String, items: List<MacSync.Kept>) {
    if (items.isEmpty()) return
    Fact(title, items.take(5).joinToString("\n") { one -> one.title + if (one.files.isEmpty()) "" else "（${one.files.joinToString("、")}）" } + if (items.size > 5) "\n等${items.size}篇" else "")
    if (about.isNotEmpty()) Meta(about)
}
