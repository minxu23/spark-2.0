package dev.sparkcloud.spark2

import androidx.compose.ui.platform.testTag

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.CancellationException
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.DocumentEditor
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.MobileSession

@Composable
fun MineScreen(session: MobileSession, connection: Connection, place: Place, add: () -> Unit) = OverviewColors {
    Column(Modifier.fillMaxSize().then(if (Spark.colors.isCloudPalette) Modifier else Modifier.background(Spark.colors.paper)), horizontalAlignment = Alignment.CenterHorizontally) {
        val frame = Modifier.widthIn(max = Blue.widest).fillMaxWidth().background(Spark.colors.paper).padding(horizontal = Blue.margin)
        if (!Spark.colors.isCloudPalette) Row(frame.padding(start = Blue.opticalInset, top = Blue.titleTop(Blue.wide)).heightIn(min = 51.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text("我的", Modifier.weight(1f).semantics { heading() }, style = Blue.title)
            LocalTop.current.button?.let { Buttons { it() } }
        }
        val detail = place.mineDetail
        if (detail == null && Spark.colors.isCloudPalette) {
            BrainPageTitle(if (connection.isLocal) "本机资料库" else connection.title)
        }
        if (detail != null) {
            val leave = { place.mineDetail = null }
            BackHandler(place.over == null, onBack = leave)
            Row(frame.heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                PlainLink("‹ 我的", leave)
                Text(if (detail == Place.MineDetail.SERVICE && session.connection.collectAsStateWithLifecycle().value == null) "连接 Team 或 Cloud" else detail.title, Modifier.semantics { heading() }, style = Spark.body, fontWeight = FontWeight.Medium)
            }
            val body: @Composable (@Composable () -> Unit) -> Unit = { content ->
                Column(frame.weight(1f).verticalScroll(place.minePositions.getValue(detail)).padding(top = 8.dp, bottom = LocalRoom.current),
                    Arrangement.spacedBy(16.dp)) { content() }
            }
            when (detail) {
                Place.MineDetail.JOBS -> session.episodes?.let { JobsScreen(it, place, embedded = true, close = leave) } ?: Meta("本机暂不支持整理任务。")
                Place.MineDetail.MAC -> body { if (session.mac == null) Meta("本机暂不支持 Mac 配对。") else MacPanel(session, add) }
                Place.MineDetail.SETTINGS -> body { AllSettings(session, connection, place) }
                Place.MineDetail.SERVICE -> body { ServiceDetails(session, place, add) }
                Place.MineDetail.SYNC -> body { SyncDetails(session, add) }
            }
        } else Column(frame.weight(1f).padding(bottom = LocalRoom.current).verticalScroll(place.mineScroll).padding(top = if (Spark.colors.isCloudPalette) 0.dp else 8.dp, bottom = 21.dp),
            Arrangement.spacedBy(20.dp)) { Panels(session, connection, place, add) }
    }
}

@Composable
private fun AllSettings(session: MobileSession, connection: Connection, place: Place) {
    val service by session.connection.collectAsStateWithLifecycle()
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    var size by remember(connection) { mutableStateOf<LocalLibrary.Size?>(null) }
    LaunchedEffect(connection, stamp) { size = connection.size() }
    Group("阅读与模型") {
        Line("阅读与外观") { place.over = Place.Over.Style }
        Line("联网与花费") { place.over = Place.Over.Spending }
        Line("助手与模型") { place.over = Place.Over.Assistant() }
    }
    Group("笔记与进度") {
        session.openLibrary()?.let { NoteManagement(it) }
        service?.let { NoteManagement(it) }
        Meta("阅读进度、划线和笔记按资料库保存。清除本机记录前，请先导出需要保留的笔记。")
    }
    Group("关于 Spark") {
        Line("版本", "${BuildConfig.VERSION_NAME} Beta ${BuildConfig.VERSION_CODE}")
        Line("占用空间", size?.let { bytesText(it.bytes) }.orEmpty())
        Line("开源许可") { place.over = Place.Over.Licenses }
    }
    Meta("本机资料库存在这台手机上，不会随手机备份。卸载 Spark 会一起删除，已经同步到服务的仍在服务上。")
}

@Composable
private fun SyncDetails(session: MobileSession, add: () -> Unit) {
    val service by session.connection.collectAsStateWithLifecycle()
    val sync by session.librarySync.collectAsStateWithLifecycle()
    if (service == null) {
        Meta("还未连接 Spark Team 或 Spark Cloud。连接后可以选择是否同步本机资料库。")
        PlainButton("扫码连接", run = add)
    } else {
        LibrarySyncQuestion(session)
        if (sync?.isPossible == true) LibrarySyncPanel(session)
        else Meta("当前服务不支持资料库同步。")
        service?.let { NoteSyncQuestion(it); NoteSyncPanel(it) }
    }
}

@Composable
private fun Panels(session: MobileSession, connection: Connection, place: Place, add: () -> Unit) {
    val notice by session.notice.collectAsStateWithLifecycle()
    val service by session.connection.collectAsStateWithLifecycle()
    val facets = connection.facets.state.collectAsStateWithLifecycle().value.value
    val sync = session.librarySync.collectAsStateWithLifecycle().value?.state?.collectAsStateWithLifecycle()?.value
    LaunchedEffect(connection) { if (connection.hasFacets) connection.facets.load() }
    BrainStats(place, facets)
    if (sync?.isOn == true && sync.problem == null && sync.last != null) service?.let { Meta("已与 ${it.service.title} 同步") }
    session.mac?.state?.collectAsStateWithLifecycle()?.value?.takeIf { it.isPaired && it.last != null && it.problem == null }?.let { Meta("已与 Mac 同步") }
    notice?.let { Note(it) }
    service?.takeIf { it.expiresSoon() }?.let {
        Line("这台设备的授权将在${dayText(it.expires)}到期。请在到期前重新配对。", "重新配对", add)
    }
    LibrarySyncQuestion(session)
    service?.let { NoteSyncQuestion(it) }
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val trouble by connection.store.problem.collectAsStateWithLifecycle()
    var size by remember { mutableStateOf<LocalLibrary.Size?>(null) }
    LaunchedEffect(connection, stamp) { size = connection.size() }
    trouble?.let { Note(it) }
    if ((size?.damaged ?: 0) > 0) Note("有${size?.damaged}篇暂时读不出来，内容仍在这台手机上。")
    val feeds = session.subscriptions?.state?.collectAsStateWithLifecycle()?.value?.feeds?.size
    val jobs = session.episodes?.state?.collectAsStateWithLifecycle()?.value?.jobs?.count { it.isOpen }
    // Changes to what the service has, which go there when it answers again.
    val waiting = service?.let { now -> now.store.stamp.collectAsStateWithLifecycle().value; now.sync.waiting }
    Group("内容") {
        Line("订阅管理", feeds?.let { "${it}个来源" }.orEmpty()) { place.over = Place.Over.Feeds() }
        Line("整理任务", jobs?.let { if (it == 0) "无进行中" else "${it}项进行中" }.orEmpty()) { if (session.episodes != null) place.mineDetail = Place.MineDetail.JOBS else place.over = Place.Over.Jobs }
        if (waiting != null) Line("待提交", if (waiting == 0) "无" else "${waiting}篇")
        if (session.inbox != null) Line("收件箱") { place.over = Place.Over.Inbox }
        service?.takeIf { it.tasks.available }?.let { remote -> Line("任务中心", remote.service.title) { place.over = Place.Over.Tasks(remote) } }
    }
    Group("关注与跟踪") {
        Line("我的关注") { place.openTracking(TrackPage.FOLLOW) }
        Line("跟踪设置") { place.openTracking(TrackPage.SETTINGS) }
    }
    Group("设备与服务") {
        if (session.mac != null) Line("我的 Mac") { place.mineDetail = Place.MineDetail.MAC }
        Line(if (service == null) "连接 Team 或 Cloud" else "已连接服务", service?.service?.title.orEmpty()) { place.mineDetail = Place.MineDetail.SERVICE }
        Line("资料库同步") { place.mineDetail = Place.MineDetail.SYNC }
    }
    Group("资料管理") {
        if (facets?.lists == null) Line("有笔记的文章", "${connection.store.noted} 篇") { place.open(ShelfFilter(list = ShelfFilter.Collected.NOTES)) }
        Line("最近阅读") {
            place.tab = Place.Tab.REVIEW
            place.open = null
            place.endSearch()
            place.leaveLooks()
            place.look(Side.RecentReads)
        }
        if (connection.isLocal) session.library?.let { IntroductionPicker(it, place) }
        if (connection.isLocal) Line("清理没有用到的文件") { place.over = Place.Over.Cleanup }
        Line("保险箱") { place.over = Place.Over.Vault }
        Line("废纸篓") { place.over = Place.Over.Trash }
    }
    service?.let { remote ->
        var drafts by remember(service) { mutableStateOf(emptyList<DocumentEditor.ServiceDraft>()) }
        var showDrafts by remember(service) { mutableStateOf(false) }
        LaunchedEffect(service, place.over) { drafts = DocumentEditor.drafts(remote) }
        if (drafts.isNotEmpty()) Group("服务草稿") {
            Line(if (showDrafts) "收起草稿" else "查看草稿", "${drafts.size}篇") { showDrafts = !showDrafts }
            if (showDrafts) drafts.forEach { draft ->
                Line(draft.title) { place.over = Place.Over.Edit(draft.id, service = remote) }
            }
        }
    }
    Line("全部设置", "外观、模型、笔记导出") { place.mineDetail = Place.MineDetail.SETTINGS }
}

@Composable
private fun ServiceDetails(session: MobileSession, place: Place, add: () -> Unit) {
    val service by session.connection.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val problem by session.restoreProblem.collectAsStateWithLifecycle()
    val now = service
    when {
        now != null -> {
            OfflinePanel(session, now, place)
            ServicePanel(session, now, add)
        }
        restoring -> Panel { Working("正在连接上次的服务…") }
        else -> Panel {
            Text("Spark Team 或 Spark Cloud", fontWeight = FontWeight.Medium)
            Meta("连接后，里面的文章和节目会和这台手机上的列在一起，也可以让两边保持一致。同步前会先问你。")
            problem?.let {
                Note(it, "重新连接", session::restore)
                PlainButton("放弃这个连接", Spark.colors.warm) { session.disconnect() }
            }
            PlainButton("扫码连接", run = add)
        }
    }
}

/** Lines that belong together, under a small title. */
@Composable
private fun Group(title: String, content: @Composable () -> Unit) = Column {
    Text(title, Modifier.padding(start = Blue.opticalInset, bottom = 7.dp).semantics { heading() }, color = Spark.colors.muted, style = Spark.note)
    Column(Modifier.fillMaxWidth().testTag("brain-group-$title")) { content() }
}

/** Without [open] it only says something. */
@Composable
private fun Line(title: String, detail: String = "", open: (() -> Unit)? = null) {
    Row((if (open == null) Modifier.semantics(mergeDescendants = true) {} else Modifier.clickable(role = Role.Button, onClick = open)).fillMaxWidth().heightIn(min = 52.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = Spark.note)
        if (detail.isNotEmpty()) Text(detail, color = Spark.colors.muted, style = Spark.status)
    }
    HorizontalDivider(color = Spark.colors.rule)
}

fun bytesText(bytes: Long) = if (bytes < 1_048_576) "${(bytes + 1023) / 1024} KB" else "%.1f MB".format(java.util.Locale.CHINA, bytes / 1_048_576.0)

@Composable
private fun ServicePanel(session: MobileSession, service: Connection, add: () -> Unit) {
    val remembers by session.remembers.collectAsStateWithLifecycle()
    var leaving by remember { mutableStateOf(false) }
    val expiry = dayText(service.expires)
    Panel {
        Text(service.service.title, fontWeight = FontWeight.Medium)
        Meta("里面的文章和这台手机上的列在一起。")
        Fact("地址", service.route.hosts.first())
        Fact("工作空间", service.info.workspace.take(8))
        Fact("身份", service.info.roleTitle)
        Fact("授权到期", expiry)
        Meta(if (service.info.mayWrite) "打开自己可编辑的文章，在「更多操作」里选择「编辑服务文章」。未保存的修改可在「服务草稿」里继续写。" else "这个身份或这个版本的服务只能阅读。")
        Toggle("在这台设备上保持连接", "打开后，凭据加密存在这台设备上，不会备份或转移到其他手机。离线文章和编辑草稿会保存在本机。", remembers, change = session::setRemember)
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

private class Part(val name: String, val owner: String, /** Null for one that lies in the assets, under [asset]. */ val license: Int?, val asset: String = "LICENSES.txt")

private val PARTS = listOf(
    Part("AndroidX、Jetpack Compose、CameraX", "The Android Open Source Project", R.raw.apache),
    Part("Material Symbols", "Google", R.raw.apache),
    Part("Kotlin、kotlinx.coroutines、kotlinx.serialization", "JetBrains s.r.o.", R.raw.apache),
    Part("OkHttp、Okio", "Square, Inc.", R.raw.apache),
    Part("ZXing", "ZXing authors", R.raw.apache),
    Part("commonmark-java", "Atlassian Pty Ltd", R.raw.bsd),
    Part("PdfBox-Android", "Apache Software Foundation、Tom Roush", R.raw.apache),
    Part("Apache PDFBox（NOTICE）", "The Apache Software Foundation", R.raw.pdfbox_notice),
    Part("Liberation Sans 字体", "Google、Red Hat", R.raw.ofl_liberation),
    Part("autolink-java", "Robin Stocker", R.raw.mit_autolink),
    Part("Public Suffix List", "Mozilla 及贡献者。原文件见 github.com/publicsuffix/list", R.raw.mpl),
    Part("Bouncy Castle", "The Legion of the Bouncy Castle Inc.", R.raw.bouncycastle),
    Part("KaTeX、mhchem 等公式组件", "Khan Academy and others", null),
    Part("霞鹜文楷、思源黑体", "LXGW and Adobe", null, "OFL.txt"))

/** What others wrote that Spark is made of. */
@Composable
fun LicensesScreen(close: () -> Unit) {
    val context = LocalContext.current
    var open by remember { mutableStateOf<Part?>(null) }
    val part = open
    BackHandler { if (open == null) close() else open = null }
    Sheet(part?.name ?: "开源许可", "返回", { if (open == null) close() else open = null }) {
        if (part == null) Group("用到的开源软件") { PARTS.forEach { one -> Line(one.name) { open = one } } }
        else {
            Meta(part.owner)
            Text(remember(part) { (part.license?.let(context.resources::openRawResource) ?: context.assets.open(part.asset)).bufferedReader().use { it.readText() } }, style = Spark.meta)
        }
    }
}

@Composable
private fun IntroductionPicker(library: LocalLibrary, place: Place) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null && uri.scheme == "content" && !busy) {
            busy = true
            scope.launch {
                try {
                    library.importIntroductions { requireNotNull(context.contentResolver.openInputStream(uri)) }
                    place.gathered.clear()
                    message = "已更新本机介绍。"
                } catch (stop: CancellationException) {
                    throw stop
                } catch (_: Exception) {
                    message = "导入失败，原介绍已保留。请选择不超过 1 MB 的 UTF-8 介绍文件。"
                } finally {
                    busy = false
                }
            }
        }
    }
    Line("播客和会议介绍", if (busy) "导入中…" else "导入 JSON") {
        if (!busy) picker.launch(arrayOf("application/json", "text/plain", "application/octet-stream"))
    }
    if (message.isNotEmpty()) Meta(message)
}
