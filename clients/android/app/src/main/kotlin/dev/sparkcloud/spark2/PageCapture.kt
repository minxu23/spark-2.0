package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.SystemClock
import android.view.View
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.ServiceWorkerClient
import android.webkit.ServiceWorkerController
import android.webkit.WebResourceError
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import dev.sparkcloud.spark2.core.ArticleFacts
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.WebAddress
import dev.sparkcloud.spark2.core.WebLoader
import java.io.ByteArrayInputStream
import java.io.IOException
import kotlin.coroutines.resume
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/**
 * Reads one page in a web view without cookies, pictures or resources of other sites, as `WebCapture.swift` does.
 * Both run the same scripts, which a test compares.
 */
class PageCapture(private val context: Context) : PageReader {
    internal suspend fun visible(view: WebView, address: String): PageReader.Page {
        val origin = JSONObject.quote(address)
        val result = view.values("if (document.readyState !== 'complete' || location.href !== $origin) return []; return " +
            script.replaceFirst("%s", origin))
        if (result.getOrNull(2) != "body" || !result.getOrNull(3).isNullOrEmpty() || result[1].isBlank())
            throw PageReader.Refused("未找到可保存的可见正文。请等待页面加载或完成验证后重试。")
        return PageReader.Page(result[0].take(500), result[1], ArticleFacts(
            ArticleFacts.name(result.getOrNull(4).orEmpty()), ArticleFacts.moment(result.getOrNull(5).orEmpty())))
    }

    private val script by lazy {
        fun raw(id: Int) = context.resources.openRawResource(id).use { String(it.readBytes()) }
        "(() => { ${dev.sparkcloud.spark2.core.VisibleArticle.SCRIPT}\nconst articleOf = ${raw(R.raw.article)}\nreturn (${raw(R.raw.extract)})(%s, true, false) })()"
    }

    val isOffline: Boolean
        get() {
            val networks = context.getSystemService(ConnectivityManager::class.java)
            return networks.getNetworkCapabilities(networks.activeNetwork)?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) != true
        }

    override suspend fun read(address: String): PageReader.Page = withContext(Dispatchers.Main) {
        if (isOffline) throw PageReader.Offline()
        withContext(Dispatchers.IO) { WebAddress.check(address) }
        val visit = Visit(address)
        val view = quietView(context, 1280, visit) { visit.refuse(UNREADABLE) }
        try {
            view.settings.userAgentString = "Spark/1.0"
            view.loadUrl(address, mapOf("X-Requested-With" to ""))
            watch(view, visit)
        } finally {
            view.stopLoading()
            view.destroy()
            WebStorage.getInstance().deleteAllData()
        }
    }

    /** Takes the text once it has stayed the same for a while. */
    private suspend fun watch(view: WebView, visit: Visit): PageReader.Page {
        var last = emptyList<String>()
        var same = 0
        var answered = false
        var before = SystemClock.elapsedRealtime()
        val page = withTimeoutOrNull(75_000) {
            for (round in 0 until 100) {
                delay(300)
                val now = SystemClock.elapsedRealtime()
                // The system had put the app to sleep, and the page may have lost its connections.
                if (now - before > 25_000) throw IOException("interrupted")
                before = now
                visit.check()
                val address = view.url
                if (!visit.finished && round <= 30 || address == null || !WebAddress.isSameSite(visit.origin, address)) continue
                val answer = withTimeoutOrNull(20_000) {
                    suspendCancellableCoroutine { done: CancellableContinuation<String?> ->
                        view.evaluateJavascript(script.replaceFirst("%s", JSONObject.quote(address))) { if (done.isActive) done.resume(it) }
                    }
                } ?: throw IOException("the page is busy")
                visit.check()
                answered = true
                if (answer.length > 8_000_000) throw PageReader.Refused("网页正文过大，请手动选择需要的内容。")
                val values = try { JSONArray(answer).let { list -> List(list.length()) { list.getString(it) } } } catch (_: JSONException) { continue }
                if (values.size < 4 || view.url != address) continue
                same = if (values == last) same + 1 else 0
                last = values
                if (same < 4 || round < 10) continue
                if (values[3] == "challenge") throw PageReader.Refused("网页要求完成验证。请打开原网页，或手动粘贴。")
                if (values[3].isNotEmpty()) throw PageReader.Refused(values[3])
                // Medium shows a reader who is not signed in only the beginning of a story for members.
                if (values[1].isNotEmpty() && values[2] == "body" && (visit.passedMedium || WebAddress.isMedium(address)) && membersOnly(view)) {
                    throw PageReader.Refused("网页只公开了文章的开头，其余部分需要订阅。请打开原网页阅读，或手动粘贴。")
                }
                if (values[1].isNotEmpty() && values[2] == "body") return@withTimeoutOrNull PageReader.Page(
                    values[0].take(500), values[1], ArticleFacts(ArticleFacts.name(values.getOrElse(4) { "" }), ArticleFacts.moment(values.getOrElse(5) { "" })))
            }
            null
        }
        if (page == null && !answered) throw IOException("no answer")
        return page ?: throw PageReader.Refused("未提取到可读正文。请检查原网页，或手动粘贴。")
    }

    private suspend fun membersOnly(view: WebView): Boolean = withTimeoutOrNull(20_000) {
        suspendCancellableCoroutine { done: CancellableContinuation<String?> ->
            view.evaluateJavascript(MEMBERS_ONLY) { if (done.isActive) done.resume(it) }
        }
    }.let { (it ?: throw IOException("the page is busy")) == "true" }

    private inner class Visit(val origin: String) : WebViewClient() {
        @Volatile private var failure: Exception? = null
        private var hops = 0
        var finished = false
            private set
        var passedMedium = false
            private set

        fun check() { failure?.let { throw it } }
        fun refuse(words: String) { if (failure == null) failure = PageReader.Refused(words) }

        override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
            if (!request.isForMainFrame) return true
            hops += 1
            if (request.method == "GET" && !passedMedium && !WebAddress.isMedium(origin) && WebAddress.isMediumIdentity(request.url.toString(), origin)) {
                passedMedium = true
                finished = false
                return false
            }
            if (request.method == "GET" && hops < 8 && WebAddress.isSameSite(origin, request.url.toString())) return false
            refuse("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
            return true
        }

        override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
            val url = request.url.toString()
            if (request.isForMainFrame) {
                if (WebAddress.isSameSite(origin, url) || WebAddress.isMediumIdentity(url, origin)) return null
                refuse("网页跳转到了其他网站，可能需要登录或验证。请打开原网页，或手动粘贴。")
                return refused()
            }
            // The view does not tell where a redirect leads, so Spark loads the parts of a page itself. The content of a form is not given to it.
            if (request.method != "GET" || !WebAddress.isOwnPart(origin, url)) return refused()
            return try {
                val part = WebLoader.part(origin, url, request.requestHeaders)
                WebResourceResponse(part.type, part.charset, part.status, "Loaded", part.headers, ByteArrayInputStream(part.data))
            } catch (_: IOException) { refused() } catch (_: IllegalArgumentException) { refused() }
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

    private companion object {
        /** The same words as `memberOnly` in `WebCapture.swift`. */
        const val MEMBERS_ONLY = """[...document.querySelectorAll('script[type="application/ld+json"]')].some(s => /"isAccessibleForFree"\s*:\s*"?false/i.test(s.textContent))
          || [...document.querySelectorAll('article p, article span, article button, article div')].some(e => e.textContent.trim() === 'Member-only story')"""
        const val UNREADABLE = "网页未成功加载，可能需要登录，或不是网页。请检查地址或手动粘贴。"
    }
}

internal fun refused() = WebResourceResponse("text/plain", "utf-8", 403, "Refused", emptyMap(), ByteArrayInputStream(ByteArray(0)))

/** A view on no screen, without cookies, pictures or connections past its [client]. */
@SuppressLint("SetJavaScriptEnabled")
internal fun quietView(context: Context, width: Int, client: WebViewClient, downloads: () -> Unit): WebView {
    val view = try { WebView(context) } catch (_: RuntimeException) {
        // The system part that shows web pages is missing or being updated.
        throw PageReader.Refused("这台手机的网页组件现在不可用。请稍后重试，或手动粘贴正文。")
    }
    CookieManager.getInstance().setAcceptCookie(false)
    CookieManager.getInstance().setAcceptThirdPartyCookies(view, false)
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
    }
    view.webViewClient = client
    // Workers ask for files without the client of the page.
    ServiceWorkerController.getInstance().run {
        serviceWorkerWebSettings.blockNetworkLoads = true
        setServiceWorkerClient(object : ServiceWorkerClient() { override fun shouldInterceptRequest(request: WebResourceRequest) = refused() })
    }
    // These connect past it as well.
    if (WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) WebViewCompat.addDocumentStartJavaScript(
        view, "for (const name of ['RTCPeerConnection','webkitRTCPeerConnection','WebSocket','WebTransport','Worker','SharedWorker']) try { delete window[name] } catch {}", setOf("*"))
    view.setDownloadListener { _, _, _, _, _ -> downloads() }
    // The scripts ask what can be seen.
    view.measure(View.MeasureSpec.makeMeasureSpec(width, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(900, View.MeasureSpec.EXACTLY))
    view.layout(0, 0, width, 900)
    return view
}
