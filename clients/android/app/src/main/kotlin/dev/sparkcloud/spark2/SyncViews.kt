package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LibrarySync
import dev.sparkcloud.spark2.core.LibrarySync.Held.Reason
import dev.sparkcloud.spark2.core.MobileSession

/** Whether the question below has to be asked, for lists that leave no gap otherwise. */
@Composable
fun asksForLibrarySync(session: MobileSession): Boolean {
    val sync = session.librarySync.collectAsStateWithLifecycle().value ?: return false
    sync.state.collectAsStateWithLifecycle().value
    return sync.asks
}

/** Asked once for each account, before anything goes from the library of this phone to a service or back. */
@Composable
fun LibrarySyncQuestion(session: MobileSession) {
    if (!asksForLibrarySync(session)) return
    val sync = session.librarySync.collectAsStateWithLifecycle().value ?: return
    val service = session.connection.collectAsStateWithLifecycle().value?.service?.title ?: return
    Panel {
        Text("让这台手机和 $service 保持一致？", fontWeight = FontWeight.SemiBold)
        Text("你收录、改过、整理过的，以及加了星标、稍后再读或笔记的资料，会存到 $service，只有你自己能看到。$service 上你自己的文章也会存到这台手机，先取最近的 ${LibrarySync.LIMIT} 篇，含图片和附件，建议连着无线网络开始。以后联网时自动同步，断开服务后这些资料仍留在本机资料库。")
        Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            PlainButton("开始同步") { sync.turn(true) }
            PlainButton("分开存放") { sync.turn(false) }
        }
    }
}

/** The switch, what is going on, and the articles that wait for a decision. */
@Composable
fun LibrarySyncPanel(session: MobileSession) {
    val sync = session.librarySync.collectAsStateWithLifecycle().value ?: return
    val service = session.connection.collectAsStateWithLifecycle().value?.service?.title ?: return
    if (!sync.isPossible) return
    val state by sync.state.collectAsStateWithLifecycle()
    if (sync.asks) return
    var asked by remember { mutableStateOf<LibrarySync.Held?>(null) }
    Panel {
        state.problem?.let { Text(it, color = Spark.colors.warm) }
        Toggle("本机资料库与 $service 同步", "", state.isOn, change = sync::turn)
        if (state.isOn) {
            if (state.isWorking) Working(if (state.all > 0) "正在同步，${state.done} / ${state.all} 篇" else "正在同步…") else {
                state.last?.let { Fact("上次同步", "${dayText(it)} ${timeText(it)}") }
                PlainButton("立即同步") { session.work { sync.run(whole = true) } }
            }
            state.held.forEach { held ->
                HorizontalDivider(color = Spark.colors.rule)
                Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(held.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    when (held.reason) {
                        Reason.SHARED -> {
                            Meta("这篇在 $service 上共享给了别人。同步你在这里的改动会停止共享。")
                            PlainButton("停止共享并同步") { asked = held }
                        }
                        Reason.SHARED_AND_DELETED -> {
                            Meta("你在这里删除了这篇，但它在 $service 上还共享给别人。")
                            PlainButton("在 $service 上也删除", Spark.colors.warm) { asked = held }
                        }
                        Reason.REFUSED -> Meta(held.words)
                        Reason.NOTES -> Meta("两边都改过同一条笔记，合起来超过了长度上限。请先删短其中一条。")
                    }
                }
            }
        }
        Meta("你收录的、改过的、整理过的，以及加了星标、稍后再读或笔记的资料会同步。订阅带来而没有动过的只留在这台手机上。报告和别人共享给你的不会存到这里。两边都改过同一篇时，两份都保留。模型密钥不会同步。")
    }
    asked?.let { held ->
        val isDeleted = held.reason == Reason.SHARED_AND_DELETED
        AlertDialog({ asked = null }, { PlainButton(if (isDeleted) "停止共享并移到废纸篓" else "停止共享并同步", Spark.colors.warm) { asked = null; session.work { sync.allow(held) } } }, containerColor = Spark.colors.paper,
                    dismissButton = { PlainButton("取消") { asked = null } },
                    title = { Text(if (isDeleted) "在 $service 上也删除「${held.title}」？" else "停止共享「${held.title}」？") },
                    text = { Text(if (isDeleted) "它会移到 $service 的废纸篓，其他人也看不到了。" else "其他人将看不到这篇。需要时可以在 Mac 或网页版重新共享。") })
    }
}

/** Notes were written while Spark said that they stay on this phone, or for another service, so nothing leaves before the person agrees. */
@Composable
fun NoteSyncQuestion(service: Connection) {
    service.store.syncs.collectAsStateWithLifecycle().value
    service.store.stamp.collectAsStateWithLifecycle().value
    if (!service.sync.asks) return
    Panel {
        Text("现在可以在你的设备之间同步", fontWeight = FontWeight.SemiBold)
        Text("这台手机上有 ${service.store.noted} 篇的划线和笔记。同步后会存到 ${service.service.title}，用同一个账号的手机和平板都能接着读，其他成员看不到。")
        Row(horizontalArrangement = Arrangement.spacedBy(24.dp)) {
            PlainButton("开始同步") { service.sync.turn(true) }
            PlainButton("只留在这台手机") { service.sync.turn(false) }
        }
    }
}

/** Notes, choices and places on the pages of a service. */
@Composable
fun NoteSyncPanel(service: Connection) {
    val syncs by service.store.syncs.collectAsStateWithLifecycle()
    service.store.stamp.collectAsStateWithLifecycle().value
    val trouble by service.store.problem.collectAsStateWithLifecycle()
    val problem by service.sync.problem.collectAsStateWithLifecycle()
    if (!service.sync.isPossible || service.sync.asks) return
    Panel {
        (trouble ?: problem)?.let { Text(it, color = Spark.colors.warm) }
        Toggle("笔记和阅读位置在我的设备之间同步", if (syncs == true) "划线、笔记、读后感、星标、已读和读到的位置会存到 ${service.service.title}，只有你自己能看到。没有网络时先存在这台手机上，连上后再同步。"
               else "新的划线、笔记、星标、已读和读到的位置只存在这台手机上，以前同步过的仍在服务上。", syncs == true, change = service.sync::turn)
        val waiting = service.sync.waiting
        if (syncs == true && waiting > 0) Fact("还没有同步", "$waiting 篇")
    }
}
