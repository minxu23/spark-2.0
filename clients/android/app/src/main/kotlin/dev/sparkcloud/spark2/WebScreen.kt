package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.runtime.Composable
import androidx.compose.runtime.key
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import kotlinx.coroutines.launch
import dev.sparkcloud.spark2.core.LocalLibrary
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.WebAddress
import java.io.IOException

/** The page that an article was made of: its text as it reads now, or the page itself. */
@Composable
fun WebScreen(page: ReaderPage, /** Always an encrypted one. The browser gets the address as the article has it. */ address: String, close: () -> Unit) {
    val context = LocalContext.current
    val app = context.applicationContext as SparkApp
    val appearance = app.appearance
    var offline by remember(page, address) { mutableStateOf(PageCapture(app).isOffline) }
    var browser by remember(page, address) { mutableStateOf<WebView?>(null) }
    var navigation by remember(page, address) { mutableIntStateOf(0) }
    BackHandler(onBack = close)
    val dark = isNight()
    val colors = colors(appearance.palette, appearance.style.sheet, dark)
    if (colors.isDark != dark) BarsOver(colors.isDark, dark, onlyTop = false)
    Themed(colors) {
        Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Buttons { BackButton(close) }
                Segments(listOf(false, true), true, { if (it) "网页" else "正文" }) { if (!it) close() }
                Buttons { PictureButton(R.drawable.out, "在浏览器中打开") { context.browse(page.state.value.original ?: address) } }
            }
            val shown = browser
            if (shown != null && page.canCapture && WebAddress.shareable(address)) {
                val generation = navigation
                key(page, shown, generation) {
                    VersionBar(page, address, shown) { browser === shown && navigation == generation }
                }
            }
            if (offline) Note("没有网络", "重试") { offline = PageCapture(app).isOffline }
            else key(page, address) { SitePage(address, changed = { navigation++ }) { browser = it } }
        }
    }
}

@Composable
internal fun Extracted(page: ReaderPage, /** Where it comes from. */ about: String, title: String, state: ReaderPage.State, openFile: (String) -> Unit = {}, foot: @Composable () -> Unit = {}) {
    val context = LocalContext.current
    val look = LocalReadingLook.current
    val rows = remember(state) { state.shown(Bilingual.Language.BOTH, null, isApart = false) }
    val touch = remember(page) { BlockTouch(TextTouch({ _, _ -> }, {}, { context.browse(it) }, {}), { context.browse(it) }, openFile) }
    val column = Modifier.widthIn(max = look.style.width.dp).fillMaxWidth()
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = look.style.margin.dp, end = look.style.margin.dp, top = 20.dp, bottom = 48.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        item {
            Column(column.padding(bottom = 24.dp), Arrangement.spacedBy(16.dp)) {
                Meta(about)
                SelectionContainer { Heading(title.ifEmpty { page.item.title }, look.titleStyle()) }
            }
        }
        items(rows) { Box(column) { RowView(it, state, page, Bilingual.Language.BOTH, touch) {} } }
        item { Box(column) { foot() } }
    }
}

/** The page as its site made it, in its own colours. Nothing of it stays on this phone. */
@SuppressLint("SetJavaScriptEnabled")
@Composable
internal fun SitePage(address: String, /** The page asks for a proof, so it keeps its cookies until it closes. */ isProof: Boolean = false, changed: () -> Unit = {}, shown: (WebView?) -> Unit = {}) {
    var isBroken by remember { mutableStateOf(false) }
    if (isBroken) return Page { Note("这个网页在这里打不开。可以重试，或用右上角的按钮在浏览器中打开。", "重试") { isBroken = false } }
    var view by remember { mutableStateOf<WebView?>(null) }
    val session = remember { mutableStateOf<String?>(null) }
    var canGoBack by remember { mutableStateOf(false) }
    /** In hundredths. Such a page can stay white for half a minute. */
    var progress by remember { mutableIntStateOf(0) }
    BackHandler(canGoBack && !isProof) { view?.goBack() }
    if (progress < 100) LinearProgressIndicator({ progress / 100f }, Modifier.fillMaxWidth().height(2.dp).semantics { contentDescription = "正在打开网页" }, color = Spark.colors.accent, trackColor = Spark.colors.rule, drawStopIndicator = {})
    AndroidView({ context ->
        try {
            WebView(context).apply {
                session.value = ArticleBrowser.prepare(this)
                if (session.value == null) CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
                layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                settings.run {
                    javaScriptEnabled = true
                    domStorageEnabled = session.value != null
                    allowFileAccess = false
                    allowContentAccess = false
                    useWideViewPort = true
                    loadWithOverviewMode = true
                    builtInZoomControls = true
                    displayZoomControls = false
                    cacheMode = WebSettings.LOAD_NO_CACHE
                    mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
                    setGeolocationEnabled(false)
                }
                webChromeClient = object : WebChromeClient() { override fun onProgressChanged(view: WebView, value: Int) { progress = value } }
                webViewClient = object : WebViewClient() {
                    // Only pages. An address of another kind would open an app that nobody asked for.
                    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                        val url = request.url.toString()
                        if (request.url.scheme?.lowercase() != "http" || !request.isForMainFrame) return ArticleBlock.webAddress(url) == null
                        // Short addresses still lead to one without encryption, which Android refuses.
                        WebAddress.encrypted(url)?.let(view::loadUrl)
                        return true
                    }
                    override fun onPageStarted(view: WebView, url: String, icon: android.graphics.Bitmap?) { changed() }
                    override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) { changed(); canGoBack = view.canGoBack() }
                    override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) { if (request.isForMainFrame) { changed(); isBroken = true } }
                    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean { isBroken = true; return true }
                }
                // Without the name of this app, as `PageCapture` does.
                loadUrl(address, mapOf("X-Requested-With" to ""))
                view = this
                shown(this)
            }
        } catch (_: RuntimeException) {
            // The system part that shows web pages is missing or being updated.
            android.view.View(context).also { isBroken = true }
        }
    }, Modifier.fillMaxSize(), onRelease = { old ->
        shown(null)
        if (old is WebView) ArticleBrowser.release(old, session.value)
    })
}

@Composable
private fun VersionBar(page: ReaderPage, address: String, view: WebView, active: () -> Boolean) {
    val original = remember { page.state.value.document } ?: return
    val scope = rememberCoroutineScope()
    var preview by remember { mutableStateOf<PageReader.Page?>(null) }
    var message by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    val capture = remember { PageCapture(view.context.applicationContext) }
    fun current() = active() && view.url == address && view.progress == 100 && page.state.value.document?.rev == original.rev
    Column(Modifier.fillMaxWidth().padding(horizontal = 20.dp)) {
        if (message.isNotBlank()) Meta(message)
        val before = preview
        if (before != null) {
            Meta("来自当前页面 · 仅保存已显示部分。原文 ${original.body.length} 字，新版 ${before.text.length} 字。标记留在原文。")
            val prior = original.body.substringAfter("原网页：" + address, original.body).trim()
            val offset = prior.commonPrefixWith(before.text).length
            if (prior == before.text) Meta("正文没有变化") else {
                Meta("原文 · " + prior.drop(offset).take(70).ifBlank { "（结束）" })
                Meta("新版 · " + before.text.drop(offset).take(70).ifBlank { "（结束）" })
            }
        }
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween) {
            if (busy) Meta("处理中…") else {
                PlainLink(if (before == null) "更新正文" else "另存网页版本") {
                    if (!busy) scope.launch {
                        busy = true
                        message = ""
                        preview = null
                        try {
                            if (!current()) throw PageReader.Refused("请等原网页加载完成后重试。")
                            val after = capture.visible(view, address)
                            if (!current() || before != null && (after.title != before.title || after.text != before.text || after.facts != before.facts))
                                throw PageReader.Refused("网页已变化，请重新预览。")
                            if (before == null) preview = after
                            else message = page.saveVersion(address, original.rev, before, ::current)
                        } catch (e: LocalLibrary.Problem) { message = e.words }
                        catch (e: PageReader.Refused) { message = e.message.orEmpty() }
                        catch (_: IOException) { message = "页面暂时无响应，请重试。" }
                        finally { busy = false }
                    }
                }
                if (before != null) PlainLink("取消") { preview = null }
            }
        }
    }
}
