package dev.sparkcloud.spark2

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.view.WindowManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Vault
import dev.sparkcloud.spark2.core.VaultPage
import dev.sparkcloud.spark2.core.on
import java.io.IOException
import kotlinx.coroutines.launch

/** The articles that the person locked away in Spark 1.0, for reading only. */
@Composable
fun VaultScreen(connection: Connection, close: () -> Unit) {
    val app = LocalContext.current.applicationContext as SparkApp
    val vault = app.vault
    val state by vault.state.collectAsStateWithLifecycle()
    Secret()
    LaunchedEffect(vault) { vault.look() }
    var open by remember { mutableStateOf<Vault.Item?>(null) }
    val item = open
    if (state.isOpen && item != null) return VaultArticleScreen(connection, vault, item) { open = null }
    if (!state.isOpen) open = null
    BackHandler(onBack = close)
    val lock: (@Composable () -> Unit)? = if (state.isOpen) ({ PlainButton("锁上") { vault.lock() } }) else null
    val all = state.items
    if (state.isOpen && all != null) return SheetFrame("保险箱", "关闭", close, lock) { Titles(all, state.count ?: 0) { open = it } }
    Sheet("保险箱", "关闭", close, lock) {
        state.problem?.let { Text(it, color = Spark.colors.warm) }
        when {
            !state.loaded -> Working("正在读取…")
            state.isOpen -> Working("正在读取标题…")
            state.count == null -> { Meta("可以把 Spark 1.0 的保险箱放一份到这台手机，用原来的密码只读打开。"); Bring(vault) }
            else -> Locked(vault, state)
        }
    }
}

/** Nothing of these pages is in a screenshot or in the overview of open apps. */
@Composable
private fun Secret() {
    val window = LocalActivity.current?.window ?: return
    DisposableEffect(window) {
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        onDispose { window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE) }
    }
}

@Composable
private fun Bring(vault: Vault, again: Boolean = false) {
    val context = LocalContext.current
    val app = context.applicationContext as SparkApp
    val state by vault.state.collectAsStateWithLifecycle()
    fun bring(source: Vault.Source) = app.session.work { if (vault.bring(source) == null) { app.vaultKey.forget(); tell(context, "已放到这台手机") } }
    val folder = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { if (it != null) bring(Folder(app, it)) }
    val zip = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { place -> if (place != null) bring(Vault.Packed { app.contentResolver.openInputStream(place) }) }
    fun choose(run: () -> Unit) = try { run() } catch (_: ActivityNotFoundException) { tell(context, "这台手机没有可以选择文件的应用。") }
    if (state.busy) return Working("正在放进来…")
    if (again) Meta("重新选择会换掉手机上的这一份。")
    PlainButton("选择「保险箱」文件夹") { choose { folder.launch(null) } }
    PlainButton("选择压缩包（ZIP）") { choose { zip.launch(arrayOf("application/zip", "application/x-zip-compressed", "application/octet-stream")) } }
    Meta("「保险箱」文件夹在 1.0 的资料库里。放进来的是加密文件，原来的保险箱不会改动。")
}

@Composable
private fun Locked(vault: Vault, state: Vault.State) {
    val context = LocalContext.current
    val app = context.applicationContext as SparkApp
    val activity = LocalActivity.current
    val scope = rememberCoroutineScope()
    var password by remember { mutableStateOf("") }
    var changes by remember { mutableStateOf(false) }
    var removing by remember { mutableStateOf(false) }
    // Read again after something may have forgotten it.
    var quick by remember { mutableStateOf(app.vaultKey.isKept) }
    fun open() { if (password.isNotEmpty() && !state.busy) scope.launch { if (!vault.unlock(password)) password = "" } }
    fun touch() {
        if (activity == null) return
        scope.launch {
            val key = app.vaultKey.read(activity)
            if (key != null) { if (!vault.unlock(key)) { app.vaultKey.forget(); tell(context, "指纹或面容对不上这个保险箱，请用密码。") }; key.fill(0) }
            quick = app.vaultKey.isKept
        }
    }
    Meta("${state.count} 篇，已锁上")
    Field(password, { password = it }, "保险箱密码", hint = "1.0 里设的密码", isSecret = true, actions = KeyboardActions { open() })
    PrimaryButton(if (state.busy) "正在解锁…" else "解锁", !state.busy && password.isNotEmpty(), ::open)
    if (quick) PlainButton("用指纹或面容解锁", run = ::touch)
    Meta("只能阅读。内容解密后只在内存里，不进搜索、同步和模型。离开 Spark 一分钟会自动锁上。")
    if (changes) Bring(vault, again = true) else PlainButton("更换保险箱") { changes = true }
    PlainButton("从手机上移除", Spark.colors.warm) { removing = true }
    if (removing) Question({ removing = false }, { PlainButton("移除", Spark.colors.warm) { removing = false; app.vaultKey.forget(); app.session.work { vault.remove() } } },
                           dismissButton = { PlainButton("取消") { removing = false } }, title = { Text("从手机上移除保险箱？") }, text = { Text("只删除手机上的这一份。1.0 资料库里的原件不受影响。") })
}

@Composable
private fun Titles(all: List<Vault.Item>, count: Int, open: (Vault.Item) -> Unit) {
    val app = LocalContext.current.applicationContext as SparkApp
    val context = LocalContext.current
    val activity = LocalActivity.current
    val scope = rememberCoroutineScope()
    var words by remember { mutableStateOf("") }
    var keeps by remember { mutableStateOf(app.vaultKey.isKept) }
    val found = remember(all, words) { words.trim().let { wanted -> if (wanted.isEmpty()) all else all.filter { it.title.contains(wanted, true) || it.source.contains(wanted, true) } } }
    LazyColumn(Modifier.fillMaxSize(), rememberLazyListState(), horizontalAlignment = Alignment.CenterHorizontally) {
        item("search") { Wide { Column(Modifier.padding(vertical = 9.dp)) { Field(words, { words = it }, "搜索标题和来源", hint = "搜索标题和来源") } } }
        item("count") { Wide { Text(if (words.isBlank()) "$count 篇" else "${found.size} 篇", color = Spark.colors.muted, style = Spark.status) } }
        items(found, { it.name }) { item ->
            Column((if (item.problem == null) Modifier.clickable(role = Role.Button) { open(item) } else Modifier).fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                Wide {
                    Column(Modifier.padding(vertical = 12.dp), Arrangement.spacedBy(4.dp)) {
                        Text(item.title, style = Spark.row, fontWeight = FontWeight.Medium)
                        Meta(item.problem ?: listOf(item.source, item.date, item.kind, if (item.isCopy) "另一份副本" else "").filter { it.isNotEmpty() }.joinToString("，"))
                    }
                    HorizontalDivider(color = Spark.colors.rule)
                }
            }
        }
        if (app.vaultKey.isPossible && activity != null) item("quick") {
            Wide {
                Column(Modifier.padding(vertical = 14.dp)) {
                    Toggle("用指纹或面容解锁", "密码仍然可用。这台手机上任何已登记的指纹或面容都能打开。新增指纹或面容后要重新打开这一项。", keeps) { on ->
                        if (!on) { app.vaultKey.forget(); keeps = false } else scope.launch {
                            keeps = app.vault.copyOfKey()?.let { app.vaultKey.keep(activity, it) } == true
                            if (!keeps) tell(context, "没有打开。")
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun VaultArticleScreen(connection: Connection, vault: Vault, item: Vault.Item, close: () -> Unit) {
    val app = LocalContext.current.applicationContext as SparkApp
    val appearance = app.appearance
    var shown by remember(item) { mutableStateOf<VaultPage?>(null) }
    var isMissing by remember(item) { mutableStateOf(false) }
    var file by remember(item) { mutableStateOf<String?>(null) }
    LaunchedEffect(item) { shown = vault.article(item.name)?.on(connection); isMissing = shown == null }
    val now = shown
    BackHandler(onBack = close)
    val dark = isNight()
    val colors = colors(appearance.palette, appearance.style.sheet, dark)
    if (colors.isDark != dark) BarsOver(colors.isDark, dark, onlyTop = false)
    Themed(colors) {
        Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Buttons { BackButton(close) }
                PlainButton("锁上") { vault.lock() }
            }
            when {
                now != null -> CompositionLocalProvider(LocalReadingLook provides ReadingLook(appearance.style)) {
                    Extracted(now.page, listOf(item.source, item.date).filter { it.isNotEmpty() }.joinToString("，").ifEmpty { "保险箱" }, item.title, now.state, { file = it }) {
                        Column { for (one in now.files) PlainButton("附件：${one.name}") { file = one.name } }
                    }
                }
                isMissing -> Page { Note("这一篇打不开。") }
                else -> Page { Working("正在解密…") }
            }
        }
    }
    // Over the article, which keeps its place.
    file?.let { name -> now?.state?.files?.get(name)?.let { data -> PrivateFileScreen(now.page, name, data) { file = null } } }
}

/** The files of a folder that the person chose. */
private class Folder(private val context: Context, private val tree: Uri) : Vault.Source {
    private class Child(val id: String, val name: String, val isFolder: Boolean)

    private fun children(id: String): List<Child> {
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME, DocumentsContract.Document.COLUMN_MIME_TYPE)
        val rows = try { context.contentResolver.query(DocumentsContract.buildChildDocumentsUriUsingTree(tree, id), columns, null, null, null) } catch (_: RuntimeException) { null } ?: throw IOException("unreadable")
        return rows.use { found -> buildList { while (found.moveToNext()) add(Child(found.getString(0), found.getString(1).orEmpty(), found.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR)) } }
    }

    private fun entry(id: String, name: String) = Vault.Source.Entry(name) {
        try { context.contentResolver.openInputStream(DocumentsContract.buildDocumentUriUsingTree(tree, id)) } catch (problem: RuntimeException) { throw IOException(problem) }
    }

    override fun entries(): Sequence<Vault.Source.Entry> {
        var id = DocumentsContract.getTreeDocumentId(tree)
        var all = children(id)
        // The person may have chosen the whole library.
        if (all.none { it.name.endsWith(".spark-enc") }) all.firstOrNull { it.isFolder && it.name == "保险箱" }?.let { id = it.id; all = children(id) }
        val files = all.filter { !it.isFolder }.map { entry(it.id, it.name) }
        // Some lists leave out files whose name begins with a dot.
        return (if (files.any { it.name == HEADER }) files else files + entry("$id/$HEADER", HEADER)).asSequence()
    }

    private companion object { const val HEADER = ".vault.json" }
}
