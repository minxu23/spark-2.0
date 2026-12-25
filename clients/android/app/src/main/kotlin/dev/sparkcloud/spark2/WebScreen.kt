package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebChromeClient
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebSettings
import android.webkit.WebStorage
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
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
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
    // Null until the text was read, and the whole page stands in for one that has none.
    var text by remember(address) { mutableStateOf<Pair<String, ReaderPage.State>?>(null) }
    var why by remember(address) { mutableStateOf<String?>(null) }
    var isWhole by rememberSaveable(address) { mutableStateOf(false) }
    var tries by remember(address) { mutableIntStateOf(0) }
    LaunchedEffect(address, tries) {
        why = null
        try {
            val found = PageCapture(app).read(address)
            text = found.title to page.glance(found)
        } catch (_: PageReader.Offline) {
            why = "没有网络，联网后再打开。"
        } catch (_: PageReader.Refused) {
            isWhole = true
            why = "没有提取到正文，可以看「网页」。"
        } catch (_: IOException) {
            isWhole = true
            why = "没有提取到正文，可以看「网页」。"
        }
    }
    BackHandler(onBack = close)
    val dark = isNight()
    val colors = colors(appearance.palette, appearance.style.sheet, dark)
    if (colors.isDark != dark) BarsOver(colors.isDark, dark, onlyTop = false)
    Themed(colors) {
        Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding()) {
            Row(Modifier.fillMaxWidth().padding(start = 21.dp, end = 21.dp, top = 6.dp, bottom = 4.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                Buttons { BackButton(close) }
                Segments(listOf(false, true), isWhole, { if (it) "网页" else "正文" }) { isWhole = it }
                Buttons { PictureButton(R.drawable.out, "在浏览器中打开") { context.browse(page.state.value.original ?: address) } }
            }
            val read = text
            if (isWhole) SitePage(address)
            else if (read == null) Page { why?.let { Note(it, "重试") { tries += 1 } } ?: Working("正在提取正文…") }
            else CompositionLocalProvider(LocalReadingLook provides ReadingLook(appearance.style)) { Extracted(page, ArticleBlock.host(address) ?: address, read.first, read.second) }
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
                SelectionContainer { Heading(title.ifEmpty { page.item.title }, Spark.article.copy(fontSize = look.title(1.42f).size.sp, lineHeight = (look.title(1.42f).size * 1.4f).sp)) }
            }
        }
        items(rows) { Box(column) { RowView(it, state, page, Bilingual.Language.BOTH, touch) {} } }
        item { Box(column) { foot() } }
    }
}

/** The page as its site made it, in its own colours. Nothing of it stays on this phone. */
@SuppressLint("SetJavaScriptEnabled")
@Composable
internal fun SitePage(address: String, /** The page asks for a proof, so it keeps its cookies until it closes. */ isProof: Boolean = false, shown: (WebView?) -> Unit = {}) {
    var isBroken by remember { mutableStateOf(false) }
    if (isBroken) return Page { Note("这个网页在这里打不开。可以重试，或用右上角的按钮在浏览器中打开。", "重试") { isBroken = false } }
    var view by remember { mutableStateOf<WebView?>(null) }
    var canGoBack by remember { mutableStateOf(false) }
    /** In hundredths. Such a page can stay white for half a minute. */
    var progress by remember { mutableIntStateOf(0) }
    BackHandler(canGoBack && !isProof) { view?.goBack() }
    if (progress < 100) LinearProgressIndicator({ progress / 100f }, Modifier.fillMaxWidth().height(2.dp).semantics { contentDescription = "正在打开网页" }, color = Spark.colors.accent, trackColor = Spark.colors.rule, drawStopIndicator = {})
    AndroidView({ context ->
        try {
            WebView(context).apply {
                layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
                settings.run {
                    javaScriptEnabled = true
                    domStorageEnabled = true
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
                    override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) { canGoBack = view.canGoBack() }
                    override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) { if (request.isForMainFrame) isBroken = true }
                    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean { isBroken = true; return true }
                }
                if (isProof) ProofCookies.begin() else ProofCookies.apply()
                CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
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
        (old as? WebView)?.run { stopLoading(); destroy(); if (isProof) ProofCookies.end() }
        WebStorage.getInstance().deleteAllData()
    })
}
