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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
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
    Column(Modifier.fillMaxSize().then(if (Spark.colors.isCloudPalette) Modifier else Modifier.background(Spark.colors.minePaper)), horizontalAlignment = Alignment.CenterHorizontally) {
        val frame = Modifier.widthIn(max = Blue.widest).fillMaxWidth().padding(horizontal = Blue.margin)
        if (!Spark.colors.isCloudPalette) Row(frame.padding(start = Blue.opticalInset, top = Blue.titleTop(Blue.wide)).heightIn(min = 51.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text("我的", Modifier.weight(1f).semantics { heading() }, style = Blue.title)
            LocalTop.current.button?.let { Buttons { it() } }
        }
        val detail = place.mineDetail
        if (detail == null && Spark.colors.isCloudPalette) {
            BrainPageTitle(if (connection.isLocal) "本机资料库" else connection.title, "外观") { place.over = Place.Over.Style }
        }
        if (detail != null && Spark.colors.isCloudPalette) {
            val leave = { place.mineDetail = null }
            BackHandler(place.over == null, onBack = leave)
            Row(frame.heightIn(min = 44.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                PlainLink("‹ 我的", leave)
                Text(detail.title, Modifier.semantics { heading() }, style = Spark.body, fontWeight = FontWeight.Medium)
            }
            val body: @Composable (@Composable () -> Unit) -> Unit = { content ->
                Column(frame.weight(1f).verticalScroll(place.minePositions.getValue(detail)).padding(top = 8.dp, bottom = LocalRoom.current),
                    Arrangement.spacedBy(16.dp)) { content() }
            }
            when (detail) {
                Place.MineDetail.JOBS -> session.episodes?.let { JobsScreen(it, place, embedded = true, close = leave) } ?: Meta("本机暂不支持整理任务。")
                Place.MineDetail.MAC -> body { if (session.mac == null) Meta("本机暂不支持 Mac 配对。") else MacPanel(session, add) }
                Place.MineDetail.PROGRESS -> body { ReadingProgress(session, connection, place) }
                Place.MineDetail.SYNC -> body { SyncDetails(session, add) }
            }
        } else Column(frame.weight(1f).padding(bottom = LocalRoom.current).verticalScroll(place.mineScroll).padding(top = if (Spark.colors.isCloudPalette) 0.dp else 8.dp, bottom = 21.dp),
            Arrangement.spacedBy(20.dp)) { Panels(session, connection, place, add) }
    }
}

@Composable
private fun ReadingProgress(session: MobileSession, connection: Connection, place: Place) {
    val stamp by connection.store.stamp.collectAsStateWithLifecycle()
    val changes by connection.changes.collectAsStateWithLifecycle()
    var recent by remember(connection) { mutableStateOf<Int?>(null) }
    LaunchedEffect(connection, stamp, changes) { recent = connection.opened(most = 40).size }
    Line("有笔记的文章", "${connection.store.noted} 篇") { place.open(ShelfFilter(list = ShelfFilter.Collected.NOTES)) }
    Line("最近阅读", recent?.let { "$it 篇" }.orEmpty()) { place.tab = Place.Tab.REVIEW; place.open = null; place.endSearch(); place.leaveLooks(); place.look(Side.RecentReads) }
    Text("管理本机记录", style = Spark.note)
    session.openLibrary()?.let { NoteManagement(it) }
    val service by session.connection.collectAsStateWithLifecycle()
    service?.let { NoteManagement(it) }
    Meta("阅读进度、划线和笔记按资料库保存。清除本机记录前，请先导出需要保留的笔记。")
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
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val problem by session.restoreProblem.collectAsStateWithLifecycle()
    val total = connection.facets.state.collectAsStateWithLifecycle().value.value?.total
    val sync = session.librarySync.collectAsStateWithLifecycle().value?.state?.collectAsStateWithLifecycle()?.value
    LaunchedEffect(connection) { if (connection.hasFacets) connection.facets.load() }
    if (Spark.colors.isCloudPalette) {
        BrainStats(place, connection.facets.state.collectAsStateWithLifecycle().value.value)
        service?.let { Meta(if (sync?.isOn == true && sync.problem == null && sync.last != null) "已与 ${it.service.title} 同步" else "已连接 ${it.service.title}") }
        session.mac?.state?.collectAsStateWithLifecycle()?.value?.takeIf { it.isPaired && it.last != null && it.problem == null }?.let { Meta("已与 Mac 同步") }
    } else Text(listOfNotNull("本机资料库", total?.let { "${it}篇" }, service?.service?.title?.let { if (sync?.isOn == true && sync.problem == null && sync.last != null) "已与 $it 同步" else "已连接 $it" },
                    session.mac?.state?.collectAsStateWithLifecycle()?.value?.takeIf { it.isPaired && it.last != null && it.problem == null }?.let { "已与 Mac 同步" }).joinToString("，"), Modifier.padding(start = Blue.opticalInset), color = Spark.colors.muted, style = Spark.status)
    notice?.let { Note(it) }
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
    val embeddedJobs = Spark.colors.isCloudPalette && session.episodes != null
    Group("内容") {
        Line("订阅管理", feeds?.let { "${it} 个来源" }.orEmpty(), R.drawable.feed) { place.over = Place.Over.Feeds() }
        Line("整理任务", jobs?.let { if (it == 0) "无进行中" else "${it}个" }.orEmpty(), R.drawable.check) { if (embeddedJobs) place.mineDetail = Place.MineDetail.JOBS else place.over = Place.Over.Jobs }
        if (waiting != null) Line("待提交", if (waiting == 0) "无" else "${waiting}篇", R.drawable.send)
        if (session.inbox != null) Line("收件箱", icon = R.drawable.contents) { place.over = Place.Over.Inbox }
        service?.takeIf { it.tasks.available }?.let { remote -> Line("任务中心", remote.service.title) { place.over = Place.Over.Tasks(remote) } }
    }
    if (Spark.colors.isCloudPalette) {
        Group("关注与跟踪") {
            Line("我的关注", icon = R.drawable.star) { place.openTracking(TrackPage.FOLLOW) }
            Line("跟踪设置", icon = R.drawable.brain_filter) { place.openTracking(TrackPage.SETTINGS) }
        }
        Group("设备与服务") {
            Place.MineDetail.entries.forEach { detail ->
                if (detail != Place.MineDetail.JOBS && (detail != Place.MineDetail.MAC || session.mac != null)) {
                    val icon = when (detail) {
                        Place.MineDetail.MAC -> R.drawable.aside
                        Place.MineDetail.SYNC -> R.drawable.refresh
                        Place.MineDetail.PROGRESS -> R.drawable.notes
                        Place.MineDetail.JOBS -> R.drawable.check
                    }
                    Line(detail.title, icon = icon) { place.mineDetail = detail }
                }
            }
        }
    }
    Group("资料管理") {
        if (connection.isLocal) session.library?.let { IntroductionPicker(it, place) }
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
    Group("设置") {
        Line("阅读与外观", icon = R.drawable.brain_filter) { place.over = Place.Over.Style }
        Line("助手与模型", icon = R.drawable.review_discuss) { place.over = Place.Over.Assistant() }
        Line("联网与花费", icon = R.drawable.cloud) { place.over = Place.Over.Spending }
    }
    if (!Spark.colors.isCloudPalette) {
        session.openLibrary()?.let { NoteManagement(it) }
        LibrarySyncPanel(session)
    }
    val now = service
    when {
        now != null -> {
            if (!Spark.colors.isCloudPalette) { NoteSyncPanel(now); NoteManagement(now) }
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
    if (!Spark.colors.isCloudPalette) MacPanel(session, add)
    Group("关于") {
        Line("版本", "${BuildConfig.VERSION_NAME} Beta ${BuildConfig.VERSION_CODE}")
        Line("占用空间", size?.let { bytesText(it.bytes) }.orEmpty())
        if (connection.isLocal) Line("清理没有用到的文件") { place.over = Place.Over.Cleanup }
        Line("开源许可") { place.over = Place.Over.Licenses }
    }
    Meta("本机资料库存在这台手机上，不会随手机备份。卸载 Spark 会一起删除，已经同步到服务的仍在服务上。", Modifier.padding(start = Blue.opticalInset))
}

/** Lines that belong together, under a small title. */
@Composable
private fun Group(title: String, content: @Composable () -> Unit) = Column {
    Text(title, Modifier.padding(start = Blue.opticalInset, bottom = 7.dp).semantics { heading() }, color = Spark.colors.muted, style = Spark.note)
    Column(Modifier.fillMaxWidth().testTag("brain-group-$title").clip(RoundedCornerShape(16.dp)).background(Spark.colors.soft)) { content() }
}

/** Without [open] it only says something. */
@Composable
private fun Line(title: String, detail: String = "", icon: Int? = null, open: (() -> Unit)? = null) =
    Row((if (open == null) Modifier.semantics(mergeDescendants = true) {} else Modifier.clickable(role = Role.Button, onClick = open)).fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 14.dp), Arrangement.spacedBy(10.dp), Alignment.CenterVertically) {
        if (icon != null && Spark.colors.isCloudPalette) Icon(painterResource(icon), null, Modifier.size(18.dp),
            when (icon) {
                R.drawable.feed -> Spark.colors.warm
                R.drawable.check -> if (Spark.colors.isDark) androidx.compose.ui.graphics.Color(0xFF5EE2B6) else androidx.compose.ui.graphics.Color(0xFF007252)
                else -> Spark.colors.control
            })
        Text(title, Modifier.weight(1f), style = Spark.note)
        if (detail.isNotEmpty()) Text(detail, color = Spark.colors.muted, style = Spark.status)
        if (open != null) Icon(painterResource(R.drawable.chevron), null, Modifier.size(14.dp), Spark.colors.muted)
    }

fun bytesText(bytes: Long) = if (bytes < 1_048_576) "${(bytes + 1023) / 1024} KB" else "%.1f MB".format(java.util.Locale.CHINA, bytes / 1_048_576.0)

@Composable
private fun ServicePanel(session: MobileSession, service: Connection, add: () -> Unit) {
    val remembers by session.remembers.collectAsStateWithLifecycle()
    var leaving by remember { mutableStateOf(false) }
    val expiry = dayText(service.expires)
    if (service.expiresSoon()) Note("这台设备的授权将在${expiry}到期。请在到期前重新配对。", "重新配对", add)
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
