package dev.sparkcloud.spark2

import android.os.Build
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.MobileSession.Pairing
import dev.sparkcloud.spark2.core.PairingLink
import dev.sparkcloud.spark2.core.ServiceMode

/** The steps after a code was read: agree, compare the digits, wait for the computer. */
@Composable
fun PairingScreen(session: MobileSession, pairing: Pairing) {
    val context = LocalContext.current
    var label by remember { mutableStateOf(Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL) }
    var remember by remember { mutableStateOf(false) }
    var stopping by remember { mutableStateOf(false) }
    // Going back must not withdraw a request by accident.
    BackHandler { if (pairing.isBusy) stopping = true else session.cancelPairing() }
    Sheet("配对", if (pairing is Pairing.Failed) "关闭" else "取消", session::cancelPairing) {
        when (pairing) {
            is Pairing.Confirm -> {
                Confirmation(session, pairing.link, label, { label = it }, remember) { remember = it }
                PrimaryButton(if (pairing.link.service == ServiceMode.PERSONAL) "配对并同步" else "配对") { session.confirmPairing(label, remember) }
            }
            is Pairing.Sending -> Working(if (pairing.link.service == ServiceMode.PERSONAL) "正在联系 Mac…" else "正在联系服务…")
            is Pairing.Uncertain -> {
                Note("没有收到${if (pairing.link.service == ServiceMode.PERSONAL) " Mac " else "服务"}的答复，配对可能已经送达。请重试，不用重新扫码。")
                PrimaryButton("重试") { session.confirmPairing(label, remember) }
            }
            is Pairing.Waiting -> {
                Heading("核对数字")
                val digits = pairing.status.digits.orEmpty()
                Text(digits, Modifier.fillMaxWidth().clip(RoundedCornerShape(14.dp)).background(Spark.colors.soft).padding(vertical = 12.dp)
                    .semantics { contentDescription = digits.toList().joinToString(" ") },
                     fontSize = 56.sp, lineHeight = 68.sp, fontWeight = FontWeight.Medium, fontFamily = FontFamily.Monospace, textAlign = TextAlign.Center)
                Text("到${if (pairing.status.service == ServiceMode.PERSONAL.key) " Mac 上" else "电脑上"}确认显示的数字和这里一致，再点「允许」。数字不同就点「拒绝」。")
                Working("${timeText(pairing.status.expires)}前有效")
            }
            is Pairing.Failed -> {
                Heading("没有完成配对")
                Text(pairing.message)
                PrimaryButton("知道了", run = session::cancelPairing)
            }
        }
    }
    if (stopping && pairing.isBusy) {
        Question({ stopping = false }, { PlainButton("取消配对", Spark.colors.warm, session::cancelPairing) },
                    dismissButton = { PlainButton("继续等待") { stopping = false } },
                    title = { Text("取消这次配对？") }, text = { Text("再次配对需要重新生成二维码。") })
    }
}

@Composable
private fun Confirmation(session: MobileSession, link: PairingLink, label: String, rename: (String) -> Unit,
                         remember: Boolean, keep: (Boolean) -> Unit) {
    val connection by session.connection.collectAsStateWithLifecycle()
    val isMac = link.service == ServiceMode.PERSONAL
    Heading(if (isMac) "和你的 Mac 同步？" else "连接 ${link.service.title}？")
    Panel {
        Fact("地址", link.route.hosts.joinToString("\n"))
        Fact("证书", if (link.route.certificate == null) "由系统核对的公开证书" else "只接受二维码写明的那一张")
    }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Meta("设备名")
        Field(label, rename, "设备名")
        Meta(if (isMac) "Mac 上会显示这个名字。" else "电脑上会显示这个名字。")
    }
    if (isMac && session.mac?.state?.collectAsStateWithLifecycle()?.value?.isPaired == true) Note("配对成功后，会换掉现在配对的 Mac，手机上的内容从此和新的这台同步。")
    if (isMac) Meta("Mac 资料库里的文章、划线笔记和研究项目会同步到这部手机，手机上收集和改过的也会传回 Mac。凭据加密后存在这部手机上，超过30天没有联系需要重新配对。")
    else {
        Toggle("在这台设备上保持连接", "凭据加密后存在这台设备上，30天内有效。不打开时，退出 App 后需要重新配对。", remember, change = keep)
        connection?.let { Note("配对成功后，会断开现在的 ${it.service.title}。") }
    }
}

@Composable
fun Fact(name: String, value: String) = Column(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(2.dp)) {
    Meta(name)
    Text(value)
}

@Composable
fun Toggle(title: String, detail: String, on: Boolean, enabled: Boolean = true, change: (Boolean) -> Unit) = Row(
    Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(on, enabled, Role.Switch, onValueChange = change),
    Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
) {
    Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
        Text(title)
        if (detail.isNotEmpty()) Meta(detail)
    }
    Switch(on, null, enabled = enabled)
}

@Composable
fun Field(text: String, change: (String) -> Unit, name: String, modifier: Modifier = Modifier, hint: String? = null,
          style: TextStyle = Spark.body, keyboard: KeyboardOptions = KeyboardOptions.Default, lines: Int = 1, locked: Boolean = false, isSecret: Boolean = false, actions: KeyboardActions = KeyboardActions.Default, trailing: (@Composable () -> Unit)? = null,
          leading: (@Composable () -> Unit)? = null, ground: Color = Spark.colors.soft, shape: Shape = RoundedCornerShape(14.dp)) =
    TextField(text, change, modifier.fillMaxWidth().semantics { contentDescription = name }, singleLine = lines == 1, maxLines = lines, textStyle = style,
              placeholder = hint?.let { { Text(it, color = Spark.colors.muted) } }, trailingIcon = trailing, leadingIcon = leading, visualTransformation = if (isSecret) PasswordVisualTransformation() else VisualTransformation.None,
              keyboardOptions = if (isSecret) KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Password) else keyboard, keyboardActions = actions, readOnly = locked,
              shape = shape,
              colors = TextFieldDefaults.colors(
                  focusedContainerColor = ground, unfocusedContainerColor = ground,
                  focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent))
