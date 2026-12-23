package dev.sparkcloud.spark2

import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.MobileSession

@Composable
fun MineScreen(session: MobileSession, connection: Connection, add: () -> Unit) {
    val notice by session.notice.collectAsStateWithLifecycle()
    val remembers by session.remembers.collectAsStateWithLifecycle()
    var leaving by remember { mutableStateOf(false) }
    val expiry = dayText(connection.expires)
    Page(Modifier.statusBarsPadding()) {
        Heading("我的", Spark.title)
        notice?.let { Note(it) }
        if (connection.expiresSoon()) Note("这台设备的授权将在 ${expiry}到期。请在到期前重新配对。", "重新配对", add)
        Panel {
            Fact("服务", connection.service.title)
            Fact("地址", connection.route.hosts.first())
            Fact("工作空间", connection.info.workspace.take(8))
            Fact("身份", connection.info.roleTitle)
            Fact("授权到期", expiry)
        }
        Panel {
            Toggle("在这台设备上保持连接", "打开后，凭据加密存在这台设备上，不会备份或转移到其他手机。文章不会保存在手机上。", remembers, session::setRemember)
        }
        Panel {
            PlainButton("连接其他服务", run = add)
            PlainButton("断开连接", Spark.colors.warm) { leaving = true }
        }
        Meta("这个版本只能阅读。版本 ${BuildConfig.VERSION_NAME}")
    }
    if (leaving) {
        AlertDialog({ leaving = false }, { PlainButton("断开连接", Spark.colors.warm) { leaving = false; session.disconnect() } },
                    dismissButton = { PlainButton("取消") { leaving = false } },
                    title = { Text("断开 ${connection.service.title}？") },
                    text = { Text("服务会解除这台设备的授权。再次使用时需要重新配对，服务上的资料不受影响。") })
    }
}
