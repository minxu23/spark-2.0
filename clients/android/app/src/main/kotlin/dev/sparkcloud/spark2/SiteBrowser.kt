package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import dev.sparkcloud.spark2.core.Clipper
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.PdfPages
import dev.sparkcloud.spark2.core.SitePages
import dev.sparkcloud.spark2.core.SiteTools
import dev.sparkcloud.spark2.core.WebAddress
import dev.sparkcloud.spark2.core.WebLoader
import java.io.ByteArrayInputStream
import java.io.IOException
import kotlin.coroutines.resume
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException

/**
 * Opens one page as the browser of this device, which says so itself. It keeps no cookies, loads no pictures and nothing of other sites.
 * The rules follow `PageLook` in `SitePages.swift`.
 */
class SiteBrowser(private val context: Context, private val isOffline: () -> Boolean) : SiteTools {
    override suspend fun load(address: String, limit: Long, onlyStart: Boolean): ByteArray =
        try { WebLoader.file(address, limit, onlyStart) } catch (problem: IOException) { throw if (problem !is WebLoader.Refused && problem !is WebLoader.TooLarge && isOffline()) PageReader.Offline() else problem }

    override fun open(pdf: ByteArray): PdfPages? = PdfText.open(context, pdf)

    override suspend fun look(address: String, hosts: List<String>, script: String): SiteTools.Look = withContext(Dispatchers.Main) {
        if (isOffline()) throw PageReader.Offline()
        withContext(Dispatchers.IO) { WebAddress.check(address) }
        val guide = Guide(address, hosts)
        val view = quietView(context, 400, guide) { guide.refuse("网页没有打开，可能需要登录或验证。") }
        try {
            view.loadUrl(address, mapOf("X-Requested-With" to ""))
            withTimeoutOrNull(40_000) { while (!guide.isDone()) delay(200) } ?: throw IOException("no answer")
            val values = view.values(script)
            guide.isDone()
            SiteTools.Look(values, view.url?.takeIf { SitePages.allows(it, hosts) } ?: throw IOException("another site"))
        } finally {
            view.stopLoading()
            view.destroy()
            WebStorage.getInstance().deleteAllData()
        }
    }

    private inner class Guide(@Volatile private var place: String, private val hosts: List<String>) : WebViewClient() {
        @Volatile private var failure: Exception? = null
        private var finished = false

        fun isDone(): Boolean { failure?.let { throw it }; return finished }
        fun refuse(words: String) { if (failure == null) failure = PageReader.Refused(words) }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            val url = request.url.toString()
            // They like to open their own apps. The page itself is still there.
            if (!request.isForMainFrame || request.method != "GET" || request.url.scheme?.lowercase() !in listOf("http", "https")) return true
            if (SitePages.allows(url, hosts)) return false
            // The short addresses still lead to one without encryption, and nearly every address also has the other.
            val safe = if (request.url.scheme.equals("http", ignoreCase = true)) WebAddress.encrypted(url)?.takeIf { SitePages.allows(it, hosts) } else null
            if (finished) return true
            if (safe != null) view.loadUrl(safe, mapOf("X-Requested-With" to "")) else refuse("网页跳转到了别的网站，没有读取。")
            return true
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url.toString()
            if (request.isForMainFrame) return if (SitePages.allows(url, hosts)) null else refused()
            // The view does not tell where a redirect leads, so Spark loads the parts of a page itself.
            if (request.method != "GET" || !WebAddress.isOwnPart(place, url)) return refused()
            return try {
                val part = WebLoader.part(place, url, request.requestHeaders)
                WebResourceResponse(part.type, part.charset, part.status, "Loaded", part.headers, ByteArrayInputStream(part.data))
            } catch (_: IOException) { refused() } catch (_: IllegalArgumentException) { refused() }
        }

        override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) { place = url }
        override fun onPageFinished(view: WebView, url: String) { if (SitePages.allows(url, hosts)) finished = true }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            // One that was turned to its encrypted address ends like this as well.
            if (request.isForMainFrame && failure == null && SitePages.allows(request.url.toString(), hosts)) failure = if (isOffline()) PageReader.Offline() else IOException("error ${error.errorCode}")
        }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean { refuse("网页太大，没有读出来。"); return true }
    }
}

/** What a script finds on the page that stands in this view. */
internal suspend fun WebView.values(script: String): List<String> {
    // A page that keeps its scripts busy never answers.
    val answer = withTimeoutOrNull(20_000) {
        suspendCancellableCoroutine<String?> { done -> evaluateJavascript("(() => {$script})()") { if (done.isActive) done.resume(it) } }
    } ?: throw IOException("the page is busy")
    if (answer.length > 8_000_000) throw PageReader.Refused("这个网页太长，没有收下。")
    return try { JSONArray(answer).let { list -> List(list.length()) { list.getString(it) } } } catch (_: JSONException) { emptyList() }
}

/** While the person answers a proof, its page needs its cookies. They are shared by all views of the app, so the others must leave them on. */
internal object ProofCookies {
    private var open = 0

    fun begin() { open += 1; apply() }
    fun end() {
        open = maxOf(0, open - 1)
        if (open == 0) CookieManager.getInstance().removeAllCookies(null)
        apply()
        WebStorage.getInstance().deleteAllData()
    }

    fun apply() = CookieManager.getInstance().setAcceptCookie(open > 0)
}

/**
 * A page that asks for a proof, such as one of WeChat. The person answers it here, and Spark then reads this same page.
 * Spark neither answers for them nor signs in, and forgets the cookies when the page closes.
 */
@Composable
fun ProofScreen(clipper: Clipper, id: String, address: String, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var view by remember { mutableStateOf<WebView?>(null) }
    var isReading by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    BackHandler { if (!isReading) view?.takeIf { it.canGoBack() }?.goBack() ?: close() }
    Column(Modifier.fillMaxSize().pointerInput(Unit) {}.background(Spark.colors.paper).safeDrawingPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 21.dp, vertical = 6.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            PlainButton("取消", run = { if (!isReading) close() })
            Text("验证", fontWeight = FontWeight.SemiBold)
            PlainButton(if (isReading) "正在读取…" else "读取这一页", if (isReading || view == null) Spark.colors.muted else Spark.colors.accent) {
                val shown = view ?: return@PlainButton
                if (isReading) return@PlainButton
                isReading = true
                scope.launch {
                    problem = clipper.read(id) { script -> SiteTools.Look(shown.values(script), shown.url.orEmpty()) }
                    isReading = false
                    if (problem == null) close()
                }
            }
        }
        Text(problem ?: "网页可能要等半分钟才出现。完成网站要求的验证，看到正文后点「读取这一页」。关闭后不保留登录。", Modifier.padding(start = 21.dp, end = 21.dp, bottom = 10.dp),
             color = if (problem == null) Spark.colors.muted else Spark.colors.warm, style = Spark.meta)
        SitePage(address, isProof = true, shown = { view = it })
    }
}
