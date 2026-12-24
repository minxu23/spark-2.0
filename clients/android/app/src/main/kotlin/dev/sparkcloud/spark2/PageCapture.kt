package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.view.View
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.WebAddress
import java.io.ByteArrayInputStream
import java.io.IOException
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Reads one page in a web view without cookies, pictures or resources of other sites, as `WebCapture.swift` does.
 * Both run the same scripts, which a test compares.
 */
class PageCapture(private val context: Context) : PageReader {
    private val script by lazy {
        fun raw(id: Int) = context.resources.openRawResource(id).use { String(it.readBytes()) }
        "(() => { const articleOf = ${raw(R.raw.article)}\nreturn (${raw(R.raw.extract)})(%s, true) })()"
    }

    private val isOffline: Boolean
        get() {
            val networks = context.getSystemService(ConnectivityManager::class.java)
            return networks.getNetworkCapabilities(networks.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) != true
        }

    override suspend fun read(address: String): PageReader.Page = withContext(Dispatchers.Main) {
        if (isOffline) throw PageReader.Offline()
        val visit = Visit(address)
        val view = try { WebView(context) } catch (_: RuntimeException) {
            // The system part that shows web pages is missing or being updated.
            throw PageReader.Refused("这台手机的网页组件现在不可用。请稍后重试，或手动粘贴正文。")
        }
        try {
            prepare(view, visit)
            view.loadUrl(address, mapOf("X-Requested-With" to ""))
            watch(view, visit)
        } finally {
            view.stopLoading()
            view.destroy()
            WebStorage.getInstance().deleteAllData()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun prepare(view: WebView, visit: Visit) {
        CookieManager.getInstance().run { setAcceptCookie(false); setAcceptThirdPartyCookies(view, false) }
        view.settings.run {
            javaScriptEnabled = true
            domStorageEnabled = true
            loadsImagesAutomatically = false
            blockNetworkImage = true
            allowFileAccess = false
            allowContentAccess = false
            mediaPlaybackRequiresUserGesture = true
            javaScriptCanOpenWindowsAutomatically = false
            setGeolocationEnabled(false)
            cacheMode = WebSettings.LOAD_NO_CACHE
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            userAgentString = "Spark/1.0"
        }
        view.webViewClient = visit
        view.setDownloadListener { _, _, _, _, _ -> visit.refuse(UNREADABLE) }
        // It is on no screen, but the scripts ask what can be seen.
        view.measure(View.MeasureSpec.makeMeasureSpec(1280, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, 1280, 900)
    }

    /** Takes the text once it has stayed the same for a while. */
    private suspend fun watch(view: WebView, visit: Visit): PageReader.Page {
        var last = emptyList<String>()
        var same = 0
        val page = withTimeoutOrNull(75_000) {
            for (round in 0 until 100) {
                delay(300)
                visit.check()
                val now = view.url
                if (!visit.finished && round <= 30 || now == null || !WebAddress.isSameSite(visit.origin, now)) continue
                val answer = withTimeoutOrNull(20_000) {
                    suspendCancellableCoroutine { done: CancellableContinuation<String?> ->
                        view.evaluateJavascript(script.replaceFirst("%s", JSONObject.quote(now))) { if (done.isActive) done.resume(it) }
                    }
                } ?: throw IOException("the page is busy")
                visit.check()
                val values = try { JSONArray(answer).let { list -> List(list.length()) { list.getString(it) } } } catch (_: JSONException) { continue }
                if (values.size != 4 || view.url != now) continue
                same = if (values == last) same + 1 else 0
                last = values
                if (same < 4 || round < 10) continue
                if (values[3].isNotEmpty()) throw PageReader.Refused(values[3])
                if (values[1].isNotEmpty() && values[2] == "body") return@withTimeoutOrNull PageReader.Page(values[0], values[1])
            }
            null
        }
        return page ?: throw PageReader.Refused("未提取到可读正文。请检查原网页，或手动粘贴。")
    }

    private inner class Visit(val origin: String) : WebViewClient() {
        private val site = origin.toHttpUrlOrNull()?.let { it.topPrivateDomain() ?: it.host }
        @Volatile private var failure: Exception? = null
        private var hops = 0
        var finished = false
            private set

        fun check() { failure?.let { throw it } }
        fun refuse(words: String) { if (failure == null) failure = PageReader.Refused(words) }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!request.isForMainFrame) return true
            hops += 1
            if (request.method == "GET" && hops < 8 && WebAddress.isSameSite(origin, request.url.toString())) return false
            refuse("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
            return true
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url.toString().toHttpUrlOrNull()
            val isOwn = url != null && url.isHttps && !WebAddress.isPrivate(url.host) &&
                if (request.isForMainFrame) WebAddress.isSameSite(origin, url.toString()) else (url.topPrivateDomain() ?: url.host) == site
            if (isOwn) return null
            if (request.isForMainFrame) refuse("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
            return WebResourceResponse("text/plain", "utf-8", 403, "Refused", emptyMap(), ByteArrayInputStream(ByteArray(0)))
        }

        override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, response: WebResourceResponse) {
            if (request.isForMainFrame) refuse(UNREADABLE)
        }

        override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
            if (request.isForMainFrame && failure == null) failure = if (isOffline) PageReader.Offline() else IOException("error ${error.errorCode}")
        }

        override fun onPageFinished(view: WebView, url: String) { finished = true }

        override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
            if (failure == null) failure = IOException("the page used too much memory")
            return true
        }
    }

    private companion object { const val UNREADABLE = "网页未成功加载，可能需要登录，或不是网页。请检查地址或手动粘贴。" }
}
