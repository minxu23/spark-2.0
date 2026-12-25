package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.MobileSession

@Composable
fun MineScreen(session: MobileSession, connection: Connection, place: Place, add: () -> Unit) {
    Column(Modifier.fillMaxSize().statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        MainTop("我的")
        Page(Modifier.weight(1f)) { Panels(session, connection, place, add) }
    }
}

@Composable
private fun Panels(session: MobileSession, connection: Connection, place: Place, add: () -> Unit) {
    val notice by session.notice.collectAsStateWithLifecycle()
    val service by session.connection.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val problem by session.restoreProblem.collectAsStateWithLifecycle()
    notice?.let { Note(it) }
    LibrarySyncQuestion(session)
    service?.let { NoteSyncQuestion(it) }
    if (connection.isLocal) LibraryPanel(connection, place) else Panel {
        Text("本机资料库", fontWeight = FontWeight.SemiBold)
        Meta("收录网页、写随手记、更新订阅、整理节目，不联网也能读。")
        PlainButton("打开本机资料库", run = session::showLibrary)
    }
    Panel {
        Text("阅读与外观", fontWeight = FontWeight.SemiBold)
        Meta("字体、字号、行距和颜色。")
        PlainButton("打开") { place.over = Place.Over.Style }
    }
    LibrarySyncPanel(session)
    val now = service
    when {
        now != null -> {
            NoteSyncPanel(now)
            ServicePanel(session, now, connection === now, add)
        }
        restoring -> Panel { Working("正在连接上次的服务…") }
        else -> Panel {
            Text("Spark Team 或 Spark Cloud", fontWeight = FontWeight.SemiBold)
            Meta("连接后可以阅读里面的文章和节目，也可以让本机资料库和它保持一致。同步前会先问你。")
            problem?.let {
                Note(it, "重新连接", session::restore)
                PlainButton("放弃这个连接", Spark.colors.warm) { session.disconnect() }
            }
            PlainButton("扫码连接", run = add)
        }
    }
    Meta("版本 ${BuildConfig.VERSION_NAME}")
}

@Composable
private fun LibraryPanel(connection: Connection, place: Place) {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val trouble by connection.store.problem.collectAsStateWithLifecycle()
    var size by remember { mutableStateOf<LocalLibrary.Size?>(null) }
    LaunchedEffect(connection, stamp) { size = connection.size() }
    trouble?.let { Note(it) }
    Panel {
        Text("本机资料库", fontWeight = FontWeight.SemiBold)
        size?.let { Fact("资料", "${it.count} 篇，占用 ${bytesText(it.bytes)}") }
        if ((size?.damaged ?: 0) > 0) Text("有 ${size?.damaged} 篇暂时读不出来，内容仍在这台手机上。")
        Meta("存在这台手机上，不会随手机备份。卸载 Spark 会一起删除，已经同步到服务的仍在服务上。")
        PlainButton("订阅") { place.over = Place.Over.Feeds }
        PlainButton("助手与模型") { place.over = Place.Over.Assistant() }
        PlainButton("整理任务") { place.over = Place.Over.Jobs }
        PlainButton("废纸篓") { place.over = Place.Over.Trash }
    }
}

fun bytesText(bytes: Long) = if (bytes < 1_048_576) "${(bytes + 1023) / 1024} KB" else "%.1f MB".format(java.util.Locale.CHINA, bytes / 1_048_576.0)

@Composable
private fun ServicePanel(session: MobileSession, service: Connection, isShown: Boolean, add: () -> Unit) {
    val remembers by session.remembers.collectAsStateWithLifecycle()
    var leaving by remember { mutableStateOf(false) }
    val expiry = dayText(service.expires)
    if (service.expiresSoon()) Note("这台设备的授权将在 ${expiry}到期。请在到期前重新配对。", "重新配对", add)
    Panel {
        Text(service.service.title, fontWeight = FontWeight.SemiBold)
        if (!isShown) PlainButton("打开 ${service.service.title}", run = session::showService)
        Fact("地址", service.route.hosts.first())
        Fact("工作空间", service.info.workspace.take(8))
        Fact("身份", service.info.roleTitle)
        Fact("授权到期", expiry)
        Meta(if (service.sync.isPossible) "服务上的文章可以在这里划线、写笔记。要改正文，请先打开资料库同步，在本机资料库里改。" else "这个身份或这个版本的服务只能阅读。")
        Toggle("在这台设备上保持连接", "打开后，凭据加密存在这台设备上，不会备份或转移到其他手机。没有打开资料库同步时，服务上的文章不会保存在手机上。", remembers, change = session::setRemember)
        PlainButton("连接其他服务", run = add)
        PlainButton("断开连接", Spark.colors.warm) { leaving = true }
    }
    if (leaving) {
        Question({ leaving = false }, { PlainButton("断开连接", Spark.colors.warm) { leaving = false; session.disconnect() } },
                    dismissButton = { PlainButton("取消") { leaving = false } },
                    title = { Text("断开 ${service.service.title}？") },
                    text = { Text("服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。已经同步到本机资料库的文章会留在这台手机上。") })
    }
}
