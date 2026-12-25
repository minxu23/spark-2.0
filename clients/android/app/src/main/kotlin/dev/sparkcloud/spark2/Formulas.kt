package dev.sparkcloud.spark2

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.util.LruCache
import android.view.View
import android.webkit.JavascriptInterface
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import java.io.ByteArrayInputStream
import java.io.IOException
import kotlin.coroutines.resume
import kotlin.math.ceil
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject

/**
 * Draws TeX with the same KaTeX as the Mac, in one web view that is on no screen and reaches no network.
 * A formula that cannot be drawn stays as its TeX. Use it from the main thread only.
 */
class Formulas(private val context: Context) {
    /** [depth] is how far it reaches below the line, in pixels. */
    class Drawn(val image: Bitmap, val depth: Int)

    private data class Key(val tex: String, val display: Boolean, /** In pixels. */ val size: Int, val color: Int)

    private val asked = mutableSetOf<Key>()
    /** Counted in KB, up to an eighth of what Spark may use. One that had to go is drawn again when it is asked for. */
    private val drawn = object : LruCache<Key, Drawn>((Runtime.getRuntime().maxMemory() / 8192).toInt().coerceIn(8_000, 64_000)) {
        override fun sizeOf(key: Key, value: Drawn) = value.image.allocationByteCount / 1024 + 1
        override fun entryRemoved(evicted: Boolean, key: Key, old: Drawn, new: Drawn?) { if (new == null) asked -= key }
    }
    private val waiting = ArrayDeque<Key>()
    private val scope: CoroutineScope = MainScope()
    private var work: Job? = null
    private var page: WebView? = null
    private var isGone = false
    private var answer: Pair<Int, CancellableContinuation<JSONObject?>>? = null
    private var count = 0
    /** Every arrival lets the texts that show formulas look again. */
    var version by mutableIntStateOf(0)
        private set

    /** The picture when it is ready. Asking for it starts the drawing. */
    fun drawing(tex: String, display: Boolean, size: Float, color: Int): Drawn? {
        val key = Key(tex, display, size.roundToInt(), color)
        drawn[key]?.let { return it }
        if (tex.length <= 4000 && asked.add(key)) {
            waiting += key
            if (work == null) work = scope.launch { try { draw() } finally { work = null } }
        }
        return null
    }

    /** The system wants memory while Spark is not on the screen. */
    fun forget() = drawn.evictAll()

    private suspend fun draw() {
        // Only those that could not be drawn are left out, and may try again.
        if (asked.size > 3000) { asked.clear(); asked += waiting; asked += drawn.snapshot().keys }
        var losses = 0
        while (waiting.isNotEmpty()) {
            val view = if (losses < 3) ready() else null
            if (view == null) {
                // Another formula tries again.
                asked -= waiting.toSet()
                waiting.clear()
                return
            }
            // Every arrival lays the article out again, so several come together.
            val some = List(minOf(24, waiting.size)) { waiting.removeFirst() }
            var arrived = false
            for (key in some) {
                if (isGone) break
                draw(key, view)?.let { drawn.put(key, it); arrived = true }
            }
            if (arrived) version += 1
            // The system may end the page's process to win memory. Its formulas then need a new page.
            if (isGone) {
                view.destroy()
                page = null
                losses += 1
                waiting.addAll(0, some.filter { drawn[it] == null })
            }
        }
    }

    private suspend fun draw(key: Key, view: WebView): Drawn? {
        val scale = context.resources.displayMetrics.density
        val color = "#%06x".format(java.util.Locale.ROOT, key.color and 0xffffff)
        val found = ask(view) { id -> "draw($id, ${JSONObject.quote(key.tex)}, ${key.display}, ${key.size / scale}, '$color')" } ?: return null
        val width = ceil(found.optDouble("width", 0.0) * scale).toInt()
        val height = ceil(found.optDouble("height", 0.0) * scale).toInt()
        if (width <= 0 || height <= 0 || width > view.width || height > view.height) return null
        // Until then the page may still show the formula before this one.
        val isShown = withTimeoutOrNull(2_000) {
            suspendCancellableCoroutine { done ->
                view.postVisualStateCallback(count.toLong(), object : WebView.VisualStateCallback() { override fun onComplete(id: Long) { if (done.isActive) done.resume(true) } })
            }
        }
        if (isShown != true || isGone) return null
        val image = try { Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888) } catch (_: OutOfMemoryError) { return null }
        view.draw(Canvas(image))
        return Drawn(image, (found.optDouble("depth", 0.0) * scale).roundToInt())
    }

    private suspend fun ask(view: WebView, script: (Int) -> String): JSONObject? = withTimeoutOrNull(5_000) {
        suspendCancellableCoroutine { done ->
            count += 1
            answer = count to done
            view.evaluateJavascript(script(count), null)
        }
    }

    private inner class Bridge {
        @JavascriptInterface fun answer(id: Int, text: String) {
            scope.launch {
                val (wanted, done) = answer ?: return@launch
                if (wanted != id) return@launch
                answer = null
                if (done.isActive) done.resume(try { JSONObject(text) } catch (_: org.json.JSONException) { null })
            }
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private suspend fun ready(): WebView? {
        page?.let { return it }
        val html = withContext(Dispatchers.IO) {
            fun text(name: String) = context.assets.open(name).use { String(it.readBytes()) }
            try { html(text("math.css"), text("math.js")) } catch (_: IOException) { null }
        } ?: return null
        // The system part that shows web pages may be missing or in the middle of an update.
        val view = try { WebView(context) } catch (_: RuntimeException) { return null }
        isGone = false
        view.settings.run {
            javaScriptEnabled = true
            blockNetworkLoads = true
            allowFileAccess = false
            allowContentAccess = false
            // The size of the letters is already in the numbers.
            textZoom = 100
        }
        view.setBackgroundColor(Color.TRANSPARENT)
        view.setLayerType(View.LAYER_TYPE_SOFTWARE, null)
        view.addJavascriptInterface(Bridge(), "spark")
        view.webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest) =
                if (request.url.scheme == "data") null else WebResourceResponse("text/plain", "utf-8", 403, "Refused", emptyMap(), ByteArrayInputStream(ByteArray(0)))
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                isGone = true
                answer?.second?.let { if (it.isActive) it.resume(null) }
                answer = null
                return true
            }
        }
        val scale = context.resources.displayMetrics.density
        fun exactly(size: Int) = View.MeasureSpec.makeMeasureSpec((size * scale).roundToInt(), View.MeasureSpec.EXACTLY)
        view.measure(exactly(1600), exactly(800))
        view.layout(0, 0, view.measuredWidth, view.measuredHeight)
        view.loadDataWithBaseURL(null, html, "text/html", "utf-8", null)
        repeat(100) {
            val answer = withTimeoutOrNull(1_000) { suspendCancellableCoroutine { done -> view.evaluateJavascript("typeof draw === 'function' && typeof katex === 'object'") { if (done.isActive) done.resume(it) } } }
            if (answer == "true") {
                page = view
                return view
            }
            kotlinx.coroutines.delay(50)
        }
        view.destroy()
        return null
    }

    companion object {
        // Timers instead of frames, because a view that is on no screen gets no frames.
        internal fun html(style: String, script: String) = """<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; font-src data:">
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>$style
html,body{margin:0;padding:0;background:transparent;overflow:hidden}
#box{position:absolute;left:0;top:0;white-space:nowrap;padding:2px 1px}
#box .katex{font-size:1.1em}
#box .katex-display{margin:0;display:inline-block}
#line{display:inline-block;width:0;height:0}
</style><script>$script</script><script>
async function draw(id, tex, display, size, color) {
  let answer = {}
  try {
    document.body.innerHTML = '<div id="box"><span id="line"></span><span id="tex"></span></div>'
    const box = document.getElementById('box')
    box.style.fontSize = size + 'px'
    box.style.color = color
    katex.render(tex, document.getElementById('tex'),
      {displayMode: display, trust: false, throwOnError: true, maxSize: 20, maxExpand: 600, output: 'html'})
    await document.fonts.ready
    // KaTeX puts the number of an equation at the right end, over a line that fills the box.
    const number = box.querySelector('.tag')
    if (number) number.parentElement.style.paddingRight = (number.getBoundingClientRect().width + size) + 'px'
    await new Promise(done => setTimeout(done, 0))
    const all = box.getBoundingClientRect(), line = document.getElementById('line').getBoundingClientRect()
    answer = {width: all.width, height: all.height, depth: all.bottom - line.bottom}
  } catch {}
  spark.answer(id, JSON.stringify(answer))
}
</script></head><body></body></html>"""
    }
}
