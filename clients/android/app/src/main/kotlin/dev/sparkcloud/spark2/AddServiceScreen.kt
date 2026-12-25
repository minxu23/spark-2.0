package dev.sparkcloud.spark2

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts.RequestPermission
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.lifecycle.awaitInstance
import androidx.camera.view.PreviewView
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalClipboard
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.google.zxing.BarcodeFormat
import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.MultiFormatReader
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.ReaderException
import com.google.zxing.common.HybridBinarizer
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ServiceMode
import java.util.concurrent.Executors
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.launch

/** Reads a pairing code with the camera, from the clipboard, or by hand. */
@Composable
fun AddServiceScreen(session: MobileSession, close: () -> Unit) {
    var manual by remember { mutableStateOf(false) }
    if (manual) {
        ManualEntry(session) { manual = false }
        return
    }
    BackHandler(onBack = close)
    val clipboard = LocalClipboard.current
    val scope = rememberCoroutineScope()
    Sheet("连接服务", "取消", close) {
        CameraPart(session::open)
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("不能扫码时", fontWeight = FontWeight.SemiBold)
            Text("在电脑上点「复制配对信息」，传到这台设备后粘贴。", color = Spark.colors.muted)
            PlainButton("粘贴配对信息") {
                scope.launch {
                    val clip = clipboard.getClipEntry()?.clipData
                    session.open((if (clip != null && clip.itemCount > 0) clip.getItemAt(0).text else null)?.toString().orEmpty())
                }
            }
            PlainButton("手动填写地址和配对码") { manual = true }
        }
    }
}

@Composable
private fun CameraPart(found: (String) -> Unit) {
    val context = LocalContext.current
    fun granted() = context.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    var allowed by remember { mutableStateOf(granted()) }
    var refused by remember { mutableStateOf(false) }
    var broken by remember { mutableStateOf(!context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) }
    val ask = rememberLauncherForActivityResult(RequestPermission()) { allowed = it; refused = !it }
    // The answer may have changed in the system settings.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { allowed = granted() }
    when {
        broken -> Note("这台设备没有可用的相机，请用下面的方法。")
        allowed -> {
            Scanner(found) { broken = true }
            Text("对准电脑上的二维码。", color = Spark.colors.muted)
        }
        refused -> Note("Spark 没有相机权限。可以在系统设置里允许，或用下面的方法。", "打开系统设置") {
            context.startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null)))
        }
        else -> {
            Text("扫码需要使用相机。画面只在这台设备上识别，不会保存。", color = Spark.colors.muted)
            PrimaryButton("打开相机") { ask.launch(Manifest.permission.CAMERA) }
        }
    }
}

/** The camera picture, stopped as soon as it has read one code. */
@Composable
private fun Scanner(found: (String) -> Unit, failed: () -> Unit) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    val view = remember { PreviewView(context).apply { implementationMode = PreviewView.ImplementationMode.COMPATIBLE } }
    val tell by rememberUpdatedState(found)
    LaunchedEffect(owner) {
        val reader = Executors.newSingleThreadExecutor()
        val code = CompletableDeferred<String>()
        val preview = Preview.Builder().build().apply { surfaceProvider = view.surfaceProvider }
        val analysis = ImageAnalysis.Builder()
            .setResolutionSelector(ResolutionSelector.Builder().setResolutionStrategy(
                ResolutionStrategy(android.util.Size(1280, 720), ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER)).build())
            .build()
        val qr = QrReader()
        analysis.setAnalyzer(reader) { image -> image.use(qr::read)?.let(code::complete) }
        val cameras = ProcessCameraProvider.awaitInstance(context)
        try {
            val camera = listOf(CameraSelector.DEFAULT_BACK_CAMERA, CameraSelector.DEFAULT_FRONT_CAMERA).firstOrNull(cameras::hasCamera)
            if (camera == null) return@LaunchedEffect failed()
            cameras.bindToLifecycle(owner, camera, preview, analysis)
            tell(code.await())
        } catch (_: IllegalArgumentException) {
            // No camera of this phone can deliver both pictures.
            failed()
        } finally {
            cameras.unbind(preview, analysis)
            reader.shutdown()
        }
    }
    AndroidView({ view }, Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(14.dp))
        .semantics { contentDescription = "相机画面，请对准电脑上的配对二维码" })
}

private class QrReader {
    private val reader = MultiFormatReader().apply {
        setHints(mapOf(DecodeHintType.POSSIBLE_FORMATS to listOf(BarcodeFormat.QR_CODE), DecodeHintType.TRY_HARDER to true))
    }

    /** The first plane is the brightness, which is all a code needs. A row may be longer than the picture is wide. */
    fun read(image: ImageProxy): String? {
        val plane = image.planes[0]
        val data = ByteArray(plane.rowStride * image.height)
        plane.buffer.rewind()
        plane.buffer.get(data, 0, minOf(data.size, plane.buffer.remaining()))
        val picture = PlanarYUVLuminanceSource(data, plane.rowStride, image.height, 0, 0, image.width, image.height, false)
        return try {
            reader.decodeWithState(BinaryBitmap(HybridBinarizer(picture))).text
        } catch (_: ReaderException) {
            null
        } finally {
            reader.reset()
        }
    }
}

@Composable
private fun ManualEntry(session: MobileSession, back: () -> Unit) {
    var service by remember { mutableStateOf(ServiceMode.CLOUD) }
    var address by remember { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    BackHandler(onBack = back)
    Sheet("手动填写", "返回", back) {
        Column {
            listOf(ServiceMode.CLOUD, ServiceMode.TEAM).forEach { mode ->
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).selectable(service == mode, role = Role.RadioButton) { service = mode },
                    Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    RadioButton(service == mode, null)
                    Text(mode.title)
                }
            }
        }
        Field(address, { address = it }, "服务地址", hint = "https://…", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
        // A Chinese keyboard would take the letters for pinyin.
        Field(code, { code = it }, "配对码", hint = "配对码", style = Spark.body.copy(fontFamily = FontFamily.Monospace),
              keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Ascii))
        Meta("只适用于有公开证书的服务。电脑上的 Spark Team 使用自己的证书，手动填写时无法核对，请扫码或粘贴配对信息。")
        PrimaryButton("继续", address.isNotBlank() && code.isNotBlank()) { session.open(service, address, code) }
    }
}
