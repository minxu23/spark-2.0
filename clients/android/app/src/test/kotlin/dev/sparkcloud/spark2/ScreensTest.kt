package dev.sparkcloud.spark2

import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.ui.unit.dp
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.longClick
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Looper
import android.text.Spanned
import android.view.View
import android.view.ViewGroup
import android.widget.TextView
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeUp
import androidx.compose.ui.test.swipeRight
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.sparkcloud.spark2.core.ReadingProblem
import dev.sparkcloud.spark2.core.ServiceMode
import dev.sparkcloud.spark2.core.ServiceOutbox
import dev.sparkcloud.spark2.core.ServiceRoute
import dev.sparkcloud.spark2.core.Transport
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.DeviceStore
import dev.sparkcloud.spark2.core.ModelChoice
import dev.sparkcloud.spark2.core.ModelKeys
import dev.sparkcloud.spark2.core.NamedFile
import dev.sparkcloud.spark2.core.PageReader
import dev.sparkcloud.spark2.core.Palette
import dev.sparkcloud.spark2.core.ReadingFlag
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ReadingStyle
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.SavedDevice
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.setTags
import dev.sparkcloud.spark2.core.usedTags
import java.io.ByteArrayOutputStream
import java.io.File
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import androidx.test.core.app.ActivityScenario
import androidx.compose.ui.test.assertIsNotEnabled
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The real app, with keys in memory because there is no key store here. */
open class TrialApp : SparkApp() {
    val service = TrialService()
    override val transport: Transport = service
    var feedRound = 1
    var includeBatchVideo = false
    val videoReply = CompletableDeferred<String>()
    override val feedReader = dev.sparkcloud.spark2.core.WebLoader { address, _ ->
        if (address.startsWith("https://batch.example/feed/")) {
            val items = (1..address.substringAfterLast('/').toInt()).joinToString("") {
                val video = if (includeBatchVideo && it == 1) "<yt:videoId>fixture0001</yt:videoId>" else ""
                """<item><title>合成条目$it</title><link>https://batch.example/item/$it</link>$video</item>"""
            }
            return@WebLoader """<rss version="2.0" xmlns:yt="urn:synthetic"><channel><title>合成清单</title>$items</channel></rss>""".toByteArray()
        }
        if (address.contains("/oembed?")) return@WebLoader when {
            address.endsWith("fixture0001") -> videoReply.await().toByteArray()
            address.endsWith("fixture0002") -> """{"title":"第二个视频","author_name":"第二个频道"}""".toByteArray()
            else -> throw java.io.IOException("offline fixture")
        }
        if (address == "https://news.example.org/feed") return@WebLoader """
            <rss version="2.0"><channel><title>测量周报</title>
            <item><title>第一轮测量</title><link>https://news.example.org/1</link></item>
            </channel></rss>""".toByteArray()
        val show = when (address) {
            "https://audio.example.org/feed" -> "试验手记"
            "https://audio.example.org/other" -> "另一节目"
            else -> throw java.io.IOException("offline fixture")
        }
        val items = (feedRound downTo 1).joinToString("") { number ->
            """<item><guid>fixture$number</guid><title>复测记录第${number}期</title><link>https://audio.example.org/$number</link><description>测量结果记录</description><enclosure type="audio/mpeg" url="https://audio.example.org/$number.mp3"/></item>"""
        }
        val old = """<item><guid>archived</guid><title>编辑修改过的访谈标题</title><link>https://audio.example.org/b</link><enclosure type="audio/mpeg" url="https://audio.example.org/b.mp3"/></item>"""
        """<rss version="2.0"><channel><title>$show</title>$items$old</channel></rss>""".toByteArray()
    }
    override val devices = object : DeviceStore {
        private var kept: SavedDevice? = null
        override fun load() = kept
        override fun save(device: SavedDevice): Boolean { kept = device; return true }
        override fun clear(): Boolean { kept = null; return true }
    }
    override val keys = object : ModelKeys {
        private val all = mutableMapOf<String, String>()
        override fun key(name: String) = all[name]
        override fun set(name: String, key: String): Boolean { if (key.isEmpty()) all.remove(name) else all[name] = key; return true }
    }
}

/** The Mac answers the model question but is offline for sync, so cancellation stays visible. */
class BatchTrialApp : TrialApp() {
    override val macDevices = object : DeviceStore {
        override fun load() = SavedDevice(ServiceMode.PERSONAL, ServiceRoute(listOf("https://mac.example"), "ab".repeat(32)), "synthetic")
        override fun save(device: SavedDevice) = false
        override fun clear() = false
    }
    @Volatile var offline = false
    val operations = java.util.concurrent.ConcurrentLinkedQueue<String>()
    override val transport = Transport { message ->
        val op = message.url.substringAfterLast('/')
        operations.add(op)
        when {
            op == "task_conditions" -> Transport.Reply(200, """{"library":"sample","episodeModel":"合成节目模型","articleModel":"合成文章模型"}""")
            message.url.startsWith("https://mac.example/") -> throw ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
            op == "capabilities" -> Transport.Reply(200, JSONObject(service.send(message).body)
                .put("episode", true).put("taskExecution", true).toString())
            op == "jobs" -> Transport.Reply(200, """{"items":[]}""")
            op == "preview" -> {
                if (offline) throw ReadingProblem(ReadingProblem.Kind.UNREACHABLE)
                val video = JSONObject(message.body).getString("video")
                Transport.Reply(200, """{"video":"$video","allowAudio":false,"result":"private","paidModel":true,"modelCost":0,"audioUploadBytes":0,"remaining":5,"payer":"member","model":"sample"}""")
            }
            op == "submit" -> Transport.Reply(200, """{"id":"sample-job","state":"queued"}""")
            else -> service.send(message)
        }
    }
}

/** The real screens over a real library, in a window of the size of a phone. With `SPARK_SHOTS` every step leaves a picture there. */
@RunWith(AndroidJUnit4::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(application = TrialApp::class, qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
class ScreensTest {
    @get:Rule val screen = createAndroidComposeRule<SparkActivity>(StandardTestDispatcher())
    private val app get() = ApplicationProvider.getApplicationContext<SparkApp>()

    private fun picture(): Bitmap {
        screen.waitForIdle()
        val view = screen.activity.window.decorView
        return Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { screen.runOnUiThread { view.draw(Canvas(it)) } }
    }

    private fun shot(path: String) {
        val name = if (path.startsWith("fold/") && screen.activity.resources.configuration.screenWidthDp == 750)
            "inner/" + path.removePrefix("fold/") else path
        val folder = System.getenv("SPARK_SHOTS") ?: return
        val picture = picture()
        if ('/' in name) {
            val nodes = org.json.JSONArray()
            val scale = screen.density.density
            fun visit(node: androidx.compose.ui.semantics.SemanticsNode) {
                val config = node.config
                val label = config.getOrNull(SemanticsProperties.Text)?.joinToString { it.text }
                    ?: config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString()
                    ?: config.getOrNull(SemanticsProperties.TestTag)
                val rect = node.boundsInRoot
                if (label != null && !rect.isEmpty) {
                    nodes.put(org.json.JSONArray().put(label.take(96)).put(rect.left / scale)
                        .put(rect.top / scale).put(rect.width / scale).put(rect.height / scale))
                }
                if (!config.isClearingSemantics) node.children.forEach { visit(it) }
            }
            screen.onAllNodes(androidx.compose.ui.test.isRoot(), useUnmergedTree = true)
                .fetchSemanticsNodes().forEach { visit(it) }
            File(folder, "semantics/$name.json").apply { parentFile?.mkdirs() }.writeText(nodes.toString())
        }
        File(folder).mkdirs()
        File(folder, "$name.png").apply { parentFile?.mkdirs() }.outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    /** The main thread of these tests stands still while a test waits. */
    private fun wait(fits: () -> Boolean) = screen.waitUntil(10_000) { shadowOf(Looper.getMainLooper()).idle(); fits() }

    private fun waitFor(text: String, gone: Boolean = false) = wait { screen.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isEmpty() == gone }

    private fun texts(view: View = screen.activity.window.decorView): List<TextView> =
        if (view is TextView) listOf(view) else if (view is ViewGroup) (0 until view.childCount).flatMap { texts(view.getChildAt(it)) } else emptyList()

    private fun start() {
        // Done by androidx.startup on a phone. Without it nothing can tell whose site an address is.
        Class.forName("okhttp3.OkHttp").run { getMethod("initialize", android.content.Context::class.java).invoke(getField("INSTANCE").get(null), app) }
        screen.onNodeWithText("直接使用").performClick()
        waitFor("书架")
    }

    private fun openNotes() {
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onAllNodesWithText("笔记").onLast().performClick()
    }

    private fun collect(title: String, text: String, files: List<NamedFile> = emptyList(), link: String? = null): String {
        var id = ""
        var done = false
        screen.runOnUiThread { app.session.work { id = app.session.openLibrary()!!.collect(Clip(title, link, text = text, files = files)); done = true } }
        wait { done }
        return id
    }

    @Test fun writesANoteAndReadsItAgain() {
        shot("01-welcome")
        start()
        waitFor("开始收录")
        shot("02-today-empty")
        screen.onNodeWithContentDescription("收录").performClick()
        screen.onNodeWithText("新建随手记").performClick()
        screen.onNode(hasSetTextAction() and hasText("此刻的想法", substring = true)).performTextInput("第一条随手记\n\n这里是正文。")
        shot("03-add")
        screen.onNodeWithText("存到书架").performScrollTo().performClick()
        waitFor("选择文件", gone = true)
        waitFor("第一条随手记")
        shot("04-today")
        screen.onAllNodesWithText("第一条随手记").onLast().performClick()
        wait { texts().any { "这里是正文" in it.text } }
        shot("05-reader")
    }

    @Test fun marksWordsAndFindsThemAgain() {
        start()
        val square = Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }
        val picture = ByteArrayOutputStream().also { square.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        collect("阅读样式", """开头一段，有**重点**、[链接](https://example.com)和脚注[^1]。这一段写长一些，看看折行以后的行距是不是和设计稿一样，中英文 mixed text 也要好看。

## 小标题

- 第一项
- 第二项写得长一些，这样它会折到第二行，可以看出缩进对不对齐
  - 里面一层

> 引用的一段话，也可以划线。

| 名称 | 数量 |
|---|---|
| 苹果 | 三个 |

${'$'}${'$'}E = mc^2${'$'}${'$'}

![](attachments/a.png)

```
let x = 1
```

[^1]: 脚注的内容。
""", listOf(NamedFile("a.png", picture)))
        waitFor("阅读样式")
        screen.onAllNodesWithText("阅读样式")[0].performClick()
        wait { texts().any { it.text.startsWith("开头一段") } }
        shot("10-article")
        val words = texts().first { it.text.startsWith("开头一段") }
        screen.runOnUiThread {
            words.requestFocus()
            android.text.Selection.setSelection(words.text as android.text.Spannable, 6, 8)
            val menu = org.robolectric.fakes.RoboMenu(app)
            val mode = words.startActionMode(words.customSelectionActionModeCallback, android.view.ActionMode.TYPE_FLOATING)!!
            words.customSelectionActionModeCallback.onCreateActionMode(mode, menu)
            assertEquals(listOf("划线", "写笔记", "加入研究"), (0 until menu.size()).map { menu.getItem(it).title })
            words.customSelectionActionModeCallback.onActionItemClicked(mode, menu.getItem(1))
        }
        waitFor("删除划线")
        shot("11-note")
        screen.onNode(hasSetTextAction() and hasText("写下想法")).performTextInput("值得再看")
        screen.onNodeWithText("完成").performClick()
        screen.waitForIdle()
        val text = texts().first { it.text.startsWith("开头一段") }.text as Spanned
        assertTrue(text.getSpans(6, 8, Shade::class.java).isNotEmpty())
        shot("12-marked")
        openNotes()
        waitFor("值得再看")
        shot("13-notes")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("更多操作").performClick()
        waitFor("移到废纸篓")
        shot("14-menu")
        screen.onNodeWithText("移到废纸篓").performClick()
        waitFor("开始收录")
        screen.onNodeWithText("书架").performClick()
        waitFor("废纸篓")
        shot("15-shelf")
        waitFor("撤销", gone = true)
        // It ends above the bar once the list is at its end.
        screen.onRoot().performTouchInput { swipeUp() }
        screen.onNodeWithText("废纸篓").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("恢复")
        screen.onNodeWithText("恢复").performClick()
        waitFor("废纸篓是空的")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("阅读样式")
        shot("16-list")
        screen.onNodeWithText("我的").performClick()
        waitFor("全部设置")
        shot("17-mine")
    }

    @Test fun theBriefStandsOnToday() {
        // Written before the library is first read, as if a model had written it this morning.
        fun put(id: String, title: String, category: String, source: String, body: String) {
            val folder = File(app.filesDir, "Library/Documents/$id").apply { mkdirs() }
            val now = System.currentTimeMillis() / 1000
            File(folder, "body-1.md").writeText(body)
            File(folder, "entry.json").writeText(JSONObject().put("id", id).put("title", title).put("rev", 1).put("created", now).put("updated", now).put("category", category).put("source", source).toString())
        }
        put("brief-trial", "今日简报：2026年12月26日", "简报", "今日简报", "数据中心越建越大，电网接入成了新建机房的主要限制[1]。几家公司改用自备燃气发电，想把等待时间从五年缩短到两年[2]。\n\n## 值得看\n\n- 电网排队变长[1]。\n\n## 出处\n\n1. 《甲》\n2. 《乙》")
        start()
        waitFor("数据中心越建越大")
        shot("130-brief")
        screen.onNodeWithText("数据中心越建越大", substring = true).performClick()
        wait { texts().any { "电网排队变长" in it.text } }
        shot("131-brief-read")
        screen.onNodeWithContentDescription("返回").performClick()
        val assistant = app.session.episodes!!.assistant
        screen.runOnUiThread { assertNull(assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-opus-5-6"), "synthetic")) }
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("助手与模型").performScrollTo().performClick()
        screen.onNodeWithText("重写今天的简报").performScrollTo()
        shot("132-brief-model")
    }

    private fun select(words: TextView, from: Int, to: Int, choice: Int) = screen.runOnUiThread {
        words.requestFocus()
        android.text.Selection.setSelection(words.text as android.text.Spannable, from, to)
        val menu = org.robolectric.fakes.RoboMenu(app)
        val mode = words.startActionMode(words.customSelectionActionModeCallback, android.view.ActionMode.TYPE_FLOATING)!!
        words.customSelectionActionModeCallback.onCreateActionMode(mode, menu)
        words.customSelectionActionModeCallback.onActionItemClicked(mode, menu.getItem(choice))
    }

    private val both = "# Reading at the sea\n\n> 海边的阅读\n\nThe first paragraph tells of the sea and of a book.\n\n> 第一段讲海，也讲一本书。\n\n" +
        "The second one is a little longer, so that its lines break somewhere on the screen of a phone.\n\n> 第二段长一些，这样它在手机屏幕上会折行，看得出行距。\n\n- An item\n\n> 一项\n\n" +
        (3..30).joinToString("\n\n") { "Paragraph $it has a few words of its own.\n\n> 第${it}段有几句自己的话。" }

    private val made = "## 小结\n\n**先分级，再谈权限**\n\n嘉宾：小林\n\n### 要点\n\n" + (1..12).joinToString("\n") { "- 第${it}点写得长一些，看看收起以后是不是正好四行，也看看展开以后的行距。" } +
        "\n\n*由 某模型 根据原文写成，可能有误。*\n\n## 原文\n\n" + (1..5).joinToString("\n\n") { "### 第 $it 章\n\n" + "这是第 $it 章的正文，说的是智能体的权限。".repeat(12) }

    @Test fun theSummaryStandsFoldedInFrontOfTheText() {
        start()
        val id = collect("智能体权限的设计方法", made)
        collect("企业智能体权限管理", "另一篇。")
        waitFor("智能体权限的设计方法")
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performClick()
        waitFor("展开")
        screen.onNodeWithText("可能有误", substring = true).assertDoesNotExist()
        shot("20-folded")
        screen.onNodeWithText("展开").performClick()
        wait { texts().any { "第12点" in it.text } }
        shot("21-unfolded")
        val page = app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, id))!!
        // The line that folds it stays at the top.
        screen.onRoot().performTouchInput { swipeUp(startY = height * 0.7f, endY = height * 0.45f) }
        shot("22-holds")
        screen.onNodeWithText("收起").performClick()
        waitFor("展开")
        screen.onNodeWithText("第1节").performClick()
        waitFor("读后感和笔记")
        shot("23-contents")
        screen.onNodeWithText("第 3 章").performClick()
        waitFor("第3节")
        val words = texts().first { it.text.startsWith("这是第 3 章") }
        select(words, 2, 8, 0)
        waitFor("撤销")
        shot("24-undo")
        screen.runOnUiThread { android.text.Selection.removeSelection(words.text as android.text.Spannable) }
        assertEquals(1, page.state.value.highlights.size)
        waitFor("撤销", gone = true)
        val span = (texts().first { it.text.startsWith("这是第 3 章") }.text as Spanned)
        assertTrue(span.getSpans(2, 8, Shade::class.java).isNotEmpty())
        fun tap() = screen.runOnUiThread {
            val view = texts().first { it.text.startsWith("这是第 3 章") }
            val info = view.createAccessibilityNodeInfo()
            view.performAccessibilityAction(info.actionList.first { it.label?.startsWith("打开划线") == true }.id, null)
        }
        tap()
        waitFor("写批注")
        shot("24b-mark")
        screen.onNodeWithText("取消划线").performClick()
        waitFor("已取消划线")
        assertEquals(0, page.state.value.highlights.size)
        screen.onNodeWithText("撤销").performClick()
        wait { page.state.value.highlights.size == 1 }
        screen.onNodeWithText("第3节").performClick()
        screen.onNodeWithText("划线1").performClick()
        shot("25-marks")
        screen.onNodeWithText("章节").performClick()
        screen.onNodeWithText("读后感和笔记").assertExists()
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction() and androidx.compose.ui.test.hasAnyDescendant(androidx.compose.ui.test.hasText("读后感和笔记"))).performScrollToNode(androidx.compose.ui.test.hasText("相关推荐"))
        screen.onNodeWithText("相关推荐").performClick()
        waitFor("文末")
        waitFor("同样涉及")
        shot("26-end")
        screen.onNodeWithText("企业智能体权限管理").performClick()
        wait { texts().any { "另一篇" in it.text } }
        screen.onNodeWithContentDescription("加星标").performClick()
        waitFor("取消星标", gone = true)
        screen.onNodeWithContentDescription("取消星标").assertExists()
        // From there on to the first one, and the way back goes over both.
        screen.onNodeWithText("智能体权限的设计方法").performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.OnClick)
        screen.waitForIdle()
        wait { texts().any { "第 5 章" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        wait { texts().any { "另一篇" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        wait { texts().any { "第 5 章" in it.text } }
        // Looking at the notes is not reading. Somebody who stops in the summary comes back to it.
        assertEquals(null, page.state.value.record.read)
        screen.runOnUiThread { page.go(ReadingSection.BODY, 13) }
        waitFor("收起")
        wait { texts().any { "第9点" in it.text } }
        shot("26b-in-summary")
        val place = page.place(ReadingSection.BODY)!!
        assertTrue("$place", place in 12..14)
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performClick()
        waitFor("收起")
        screen.waitForIdle()
        assertEquals(place, page.place(ReadingSection.BODY))
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h640dp-night-xhdpi") fun theReaderFitsWithLargeLettersAtNight() {
        org.robolectric.RuntimeEnvironment.setFontScale(2f)
        start()
        collect("智能体权限的设计方法", "原网页：https://example.org/agents\n\n$made")
        waitFor("智能体权限的设计方法")
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performSemanticsAction(androidx.compose.ui.semantics.SemanticsActions.OnClick)
        wait { screen.onAllNodesWithContentDescription("阅读与外观").fetchSemanticsNodes().isNotEmpty() }
        shot("27a-large")
        screen.onRoot().performTouchInput { swipeUp() }
        shot("27-large")
        screen.onNodeWithContentDescription("更多操作").performClick()
        shot("28-large-menu")
        screen.onNodeWithText("原网页").performClick()
        waitFor("正文")
        waitFor("没有网络")
        shot("29-page")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("节")
    }

    @Test fun readsInTwoLanguagesAndMarksOverParagraphs() {
        start()
        collect("双语文章", both)
        waitFor("双语文章")
        screen.onAllNodesWithText("双语文章")[0].performClick()
        waitFor("对照")
        shot("60-both")
        screen.onNodeWithText("中文").performClick()
        wait { texts().any { it.text.startsWith("第一段讲海") } && texts().none { "first paragraph" in it.text } }
        shot("61-chinese")
        val words = texts().first { it.text.startsWith("第一段讲海") }
        // From the middle of one paragraph into the next one.
        val end = words.text.indexOf("第二段") + 3
        select(words, 6, end, 0)
        waitFor("撤销")
        val page = app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, app.session.openLibrary()!!.today.state.value.items.first().id))!!
        assertEquals(listOf("也讲一本书。\n第二段"), page.state.value.joined.map { it.quote })
        shot("62-marked")
        // A note that was not written takes only its own highlight away.
        val rest = texts().first { it.text.startsWith("第一段讲海") }
        select(rest, end, end + 2, 1)
        waitFor("删除划线")
        screen.onNodeWithText("完成").performClick()
        screen.waitForIdle()
        assertEquals(2, page.state.value.highlights.size)
        screen.runOnUiThread { page.removeHighlights(page.state.value.highlights.map { it.id }) }
        // The other language stands where the reading was.
        screen.runOnUiThread { page.go(ReadingSection.BODY, page.state.value.outline.size + 40) }
        screen.waitForIdle()
        val place = page.place(ReadingSection.BODY)!!
        assertTrue("$place", place > 30)
        screen.onNodeWithContentDescription("阅读与外观").performClick()
        waitFor("恢复默认版式")
        screen.runOnUiThread { app.appearance.style = ReadingStyle(size = 25.0, sheet = ReadingStyle.Sheet.WARM, tinted = true) }
        screen.waitForIdle()
        shot("63-style")
        assertTrue("$place ${page.place(ReadingSection.BODY)}", page.place(ReadingSection.BODY)!! in place - 1..place + 1)
        screen.onNodeWithText("完成").performClick()
        screen.runOnUiThread { app.appearance.language = Bilingual.Language.ORIGINAL }
        screen.waitForIdle()
        shot("64-original")
        assertTrue("$place ${page.place(ReadingSection.BODY)}", page.place(ReadingSection.BODY)!! in place - 2..place + 2)
    }

    @Test fun longPressRemovesAPictureAndUndoBringsItBack() {
        start()
        val bitmap = Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }
        val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        collect("合成插图", "前文。", listOf(NamedFile("a.png", bytes)))
        waitFor("合成插图")
        screen.onAllNodesWithText("合成插图")[0].performClick()
        fun pictures() = screen.onAllNodesWithContentDescription("图片")
        wait { pictures().fetchSemanticsNodes().isNotEmpty() }
        pictures()[0].performTouchInput { longClick() }
        waitFor("删除这张图片")
        screen.onNodeWithText("删除这张图片").performClick()
        waitFor("已删除图片")
        wait { pictures().fetchSemanticsNodes().isEmpty() }
        screen.onNodeWithText("撤销").performClick()
        wait { pictures().fetchSemanticsNodes().isNotEmpty() }
        screen.onNodeWithText("已删除图片").assertDoesNotExist()
    }

    @Test fun sharedSavedArticleDoesNotOfferPictureRemoval() {
        start()
        val link = "https://article.example/illustration"
        val bitmap = Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888)
        val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        collect("合成插图", "前文。", listOf(NamedFile("a.png", bytes)), link)
        val library = app.session.openLibrary()!!
        screen.runOnUiThread {
            screen.activity.setContent {
                Themed(colors(Palette.CLOUD, false)) { CollectForm(library, Incoming("合成插图", link), {}) {} }
            }
        }
        waitFor("打开已存文章")
        screen.onNodeWithText("打开已存文章").performClick()
        wait { screen.onAllNodesWithContentDescription("图片").fetchSemanticsNodes().isNotEmpty() }
        screen.onNodeWithContentDescription("图片").performTouchInput { longClick() }
        screen.onNodeWithText("删除这张图片").assertDoesNotExist()
    }

    @Test fun picturesAndSettingsOpenOverTheArticle() {
        start()
        val square = Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }
        collect("有图的文章", "看图。\n\n![](attachments/a.png)", listOf(NamedFile("a.png", ByteArrayOutputStream().also { square.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray())))
        waitFor("有图的文章")
        screen.onAllNodesWithText("有图的文章")[0].performClick()
        wait { screen.onAllNodesWithContentDescription("图片").fetchSemanticsNodes().isNotEmpty() }
        screen.onAllNodesWithContentDescription("图片")[0].performClick()
        waitFor("用其他应用打开")
        wait { screen.onAllNodesWithContentDescription("图片，双击放大").fetchSemanticsNodes().isNotEmpty() }
        shot("65-picture")
        screen.onNodeWithText("关闭").performClick()
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("附件").performClick()
        waitFor("a.png")
        screen.onNodeWithContentDescription("返回").performClick()
        shot("66-end")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("阅读与外观").performScrollTo().performClick()
        waitFor("恢复默认版式")
        screen.runOnUiThread { app.appearance.look = DayNight.DARK }
        shot("67-settings")
    }

    @Test @Config(qualifiers = "zh-rCN-w1200dp-h800dp-xhdpi") fun aWideWindowShowsListArticleAndNotes() {
        start()
        collect("双语文章", both)
        waitFor("双语文章")
        shot("70-wide")
        screen.onAllNodesWithText("双语文章")[0].performClick()
        waitFor("对照")
        // The list stays.
        screen.onNodeWithText("书架").assertExists()
        shot("71-wide-article")
        openNotes()
        waitFor("还没有划线")
        shot("72-wide-notes")
    }

    @get:org.junit.Rule val folds = androidx.window.testing.layout.WindowLayoutInfoPublisherRule()

    private fun fold(isUpright: Boolean) {
        val window = screen.activity.window.decorView
        folds.overrideWindowLayoutInfo(androidx.window.testing.layout.TestWindowLayoutInfo(listOf(androidx.window.testing.layout.FoldingFeature(screen.activity, (if (isUpright) window.width else window.height) / 2, 0,
            androidx.window.layout.FoldingFeature.State.HALF_OPENED, if (isUpright) androidx.window.layout.FoldingFeature.Orientation.VERTICAL else androidx.window.layout.FoldingFeature.Orientation.HORIZONTAL))))
        screen.waitForIdle()
    }

    private val towers = "# 从机柜到电网\n\n" + (1..12).joinToString("\n\n") { "## 第 $it 章\n\n" + "自建燃气电站可以在一年内供电，但发电成本高出约三成。长期购电合同更便宜，前提是当地电网还有余量。".repeat(4) + "\n\n储能不能增加总量，只能把夜里的电挪到白天用。" }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi") fun aNoteAcrossParagraphsSurvivesFoldingWhileTyping() {
        start()
        collect("合成笔记", "第一段讲海，也讲一本书。\n\n第二段讲山，也讲一幅画。")
        waitFor("合成笔记")
        screen.onAllNodesWithText("合成笔记")[0].performClick()
        wait { texts().any { it.text.startsWith("第一段讲海") && "第二段" in it.text } }
        val words = texts().first { it.text.startsWith("第一段讲海") }
        select(words, 6, words.text.indexOf("第二段") + 3, 1)
        waitFor("删除划线")
        screen.onNode(hasSetTextAction() and hasText("写下想法")).performTextInput("折叠前的批注")
        fold(isUpright = true)
        screen.onNode(hasSetTextAction() and hasText("折叠前的批注")).assertExists()
        folds.overrideWindowLayoutInfo(androidx.window.testing.layout.TestWindowLayoutInfo(emptyList()))
        screen.waitForIdle()
        screen.onNode(hasSetTextAction() and hasText("折叠前的批注")).assertExists()
        screen.onNodeWithText("完成").performClick()
        screen.waitForIdle()
        val local = app.session.openLibrary()!!
        val marks = local.page(local.today.state.value.items.first().key)!!.state.value.highlights
        assertEquals(listOf("", "折叠前的批注"), marks.sortedBy { it.paragraph }.map { it.note })
    }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi") fun theInnerScreenHasAColumnAndTwoPages() {
        start()
        collect("从机柜到电网", towers)
        waitFor("从机柜到电网")
        screen.onNodeWithText("复盘").assertIsDisplayed()
        waitFor("关注")
        shot("f1-today")
        screen.onNodeWithContentDescription("搜索").assertIsDisplayed()
        screen.onNodeWithContentDescription("收起右栏").assertIsDisplayed()
        fold(isUpright = true)
        shot("f2-today-book")
        click("书架"); waitFor("全部资料"); shot("f3-shelf-book")
        screen.onNodeWithText("今天").performClick(); screen.waitForIdle()
        waitFor("从机柜到电网")
        screen.onAllNodesWithText("从机柜到电网")[0].performClick()
        wait { screen.onAllNodesWithContentDescription("下一页").fetchSemanticsNodes().isNotEmpty() }
        screen.waitForIdle()
        // Each page has its number.
        wait { screen.onAllNodesWithContentDescription("第2页").fetchSemanticsNodes().isNotEmpty() }
        screen.onNodeWithContentDescription("第1页").assertExists()
        shot("f4-book")
        screen.onNodeWithContentDescription("下一页").performClick(); screen.waitForIdle()
        wait { screen.onAllNodesWithContentDescription("第3页").fetchSemanticsNodes().isNotEmpty() && screen.onAllNodesWithContentDescription("第4页").fetchSemanticsNodes().isNotEmpty() }
        screen.onNodeWithContentDescription("第2页").assertDoesNotExist()
        shot("f5-book-next")
        val page = app.session.openLibrary()!!.let { it.page(it.today.state.value.items[0].key)!! }
        val turned = page.place(page.state.value.section)!!
        assertTrue("$turned", turned > 0)
        // Opened flat, half folded again: the same place.
        folds.overrideWindowLayoutInfo(androidx.window.testing.layout.TestWindowLayoutInfo(emptyList())); screen.waitForIdle()
        assertEquals(turned, page.place(page.state.value.section))
        fold(isUpright = true)
        assertEquals(turned, page.place(page.state.value.section))
        screen.onNodeWithContentDescription("上一页").performClick(); screen.waitForIdle()
        shot("f6-book-back")
        assertTrue(page.place(page.state.value.section)!! < turned)
        screen.onNodeWithContentDescription("笔记").performClick(); screen.waitForIdle()
        shot("f7-book-notes")
        folds.overrideWindowLayoutInfo(androidx.window.testing.layout.TestWindowLayoutInfo(emptyList())); screen.waitForIdle()
        shot("f8-open-notes")
        screen.onNodeWithContentDescription("目录").performClick(); screen.waitForIdle()
        shot("f9-open-contents")
        screen.onNodeWithContentDescription("目录").performClick(); screen.waitForIdle()
        shot("f9b-open-alone")
    }

    @Test @Config(qualifiers = "zh-rCN-w820dp-h900dp-xhdpi")
    fun theInnerRailPutsCollectionsBeforeTheOrderedShelfCategories() {
        start()
        waitFor("开始收录")
        waitFor("收藏")
        val nodes = listOf("收藏", "星标", "稍后再读", "读书笔记", "最近阅读",
            "书架", "剪藏", "随手记", "会议", "播客", "论文", "信息", "报告")
        val railStart = screen.onRoot().fetchSemanticsNode().boundsInRoot.width * 0.65f
        val positions = nodes.map { name ->
            screen.onAllNodesWithText(name).fetchSemanticsNodes()
                .last { it.boundsInRoot.left > railStart && it.config.getOrNull(SemanticsProperties.Role) != Role.Button || it.boundsInRoot.left > railStart && name != "书架" }.boundsInRoot.top
        }
        assertEquals(positions.sorted(), positions)
        assertEquals(nodes.size, positions.distinct().size)
        screen.onNodeWithText("剪藏").performClick()
        waitFor("这里还没有资料")
        click("复盘")
        waitFor("从资料开始")
        waitFor("研究档案")
        shot("default-appearance-review")
    }

    @Test @Config(qualifiers = "zh-rCN-w820dp-h900dp-xhdpi")
    fun theDockCentresInTheMainPaneOnlyWhileTheRailIsOpen() = verifyDockCentres()

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun theDockAlsoCentresOnTheNarrowerInnerScreen() = verifyDockCentres()

    private fun outerLeft(label: String) = screen.onAllNodesWithText(label).fetchSemanticsNodes()
        .filter { it.config.getOrNull(SemanticsProperties.Role) != Role.Tab }.minOf { it.boundsInRoot.left }

    private fun verifyMineEdge(edge: Float) {
        waitFor("本机资料库")
        for (label in listOf("内容", "订阅管理")) assertEquals(label, edge, outerLeft(label), 1f)
    }

    private fun verifyDockCentres() {
        start()
        waitFor("开始收录")
        val root = screen.onRoot().fetchSemanticsNode().boundsInRoot
        val dockTab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        fun dockCentre(): Float = screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot.center.x

        for (tab in listOf("今天", "书架", "复盘")) {
            if (tab != "今天") screen.onNode(dockTab and hasText(tab)).performClick()
            screen.onNodeWithContentDescription("收起右栏").assertIsDisplayed()
            val rail = screen.onNodeWithTag("overview-rail").fetchSemanticsNode().boundsInRoot
            assertEquals(tab, (root.left + rail.left) / 2f, dockCentre(), 2f)
            screen.onNodeWithContentDescription("收起右栏").performClick()
            screen.onNodeWithContentDescription("显示右栏").assertIsDisplayed()
            assertEquals(tab, root.center.x, dockCentre(), 2f)
            screen.onNodeWithContentDescription("显示右栏").performClick()
        }
        waitFor("想查证什么问题？")
        fun leftOf(label: String) = screen.onAllNodesWithText(label, useUnmergedTree = true)
            .fetchSemanticsNodes().minOf { it.boundsInRoot.left }
        val left = leftOf("研究主题")
        assertEquals(left, leftOf("本机研究"), 1f)
        assertEquals(left, leftOf("想查证什么问题？"), 1f)
        assertEquals(left, outerLeft("读书笔记"), 1f)
        screen.onNode(hasText("书架") and SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Button)).performClick()
        screen.onNodeWithText("会议").performClick()
        screen.onNodeWithTag("overview-rail").assertDoesNotExist()
        waitFor("暂无会议资料")
        screen.onNodeWithText("收录单集").assertDoesNotExist()
        screen.onNodeWithTag("browse-rail").assertDoesNotExist()
        assertEquals(root.center.x, dockCentre(), 2f)
        screen.onNode(dockTab and hasText("我的")).performClick()
        verifyMineEdge(left)
        val rail = screen.onNodeWithTag("overview-rail").fetchSemanticsNode().boundsInRoot
        assertEquals(rail.left / 2f, dockCentre(), 2f)
    }

    @Test @Config(qualifiers = "zh-rCN-w832dp-h750dp-land-xhdpi") fun onATableTheLowerHalfHasTheButtons() {
        start()
        collect("从机柜到电网", towers)
        waitFor("关注")
        fold(isUpright = false)
        // The categories can be ready before the new article appears.
        waitFor("从机柜到电网")
        shot("g1-today")
        screen.onAllNodesWithText("从机柜到电网")[0].performClick()
        wait { screen.onAllNodesWithContentDescription("下一屏").fetchSemanticsNodes().isNotEmpty() }
        shot("g2-article")
        screen.onNodeWithContentDescription("下一屏").performClick(); screen.waitForIdle()
        shot("g3-next")
        screen.onNodeWithText("第 5 章").performClick(); screen.waitForIdle()
        shot("g4-chapter")
    }

    @Test fun theFontThatCameWithTheAppTakesThePlaceOfTheOldDefault() {
        fun kept(name: String) = app.getSharedPreferences(name, android.content.Context.MODE_PRIVATE)
        fun of(prefs: android.content.SharedPreferences) = Appearance(prefs, app.appearance.fonts)
        assertEquals(ReadingStyle.TEXT, of(kept("fresh")).style.body)
        val old = kept("old").apply { edit().putString("reading", ReadingStyle(body = ReadingStyle.SYSTEM, size = 21.0).kept()).commit() }
        assertEquals(ReadingStyle(size = 21.0), of(old).style)
        // What is chosen from then on stays.
        of(old).let { it.style = it.style.copy(body = ReadingStyle.SYSTEM) }
        assertEquals(ReadingStyle.SYSTEM, of(old).style.body)
        assertTrue(app.appearance.fonts.typeface(ReadingStyle.TEXT) != android.graphics.Typeface.DEFAULT)
    }

    @Test fun brainDetailRestoreAndConcurrentSelections() {
        val first = MaterialDraft(setOf("a", "b"), true, "", "")
        first.chosen.value = setOf("b", "c")
        assertEquals(setOf("c", "d"), first.merge(setOf("a", "d"), false))
        assertEquals(setOf("a", "b", "c", "d"), first.merge(setOf("a", "d"), true))
        val place = Place()
        val feeds = Place.Over.Feeds()
        feeds.position = FeedDesk(null).apply { queue = QueuePosition().also { it.source.value = "F" } }
        place.over = feeds
        place.searchFromDetail()
        assertTrue(place.searchingDetail)
        place.endSearch()
        assertEquals(feeds, place.over)
        place.switchDetail(Place.Tab.MINE)
        val restored = Place().also { it.restore(place.saved()) }
        restored.choose(Place.Tab.TODAY)
        assertEquals("F", (restored.over as Place.Over.Feeds).position?.queue?.source?.value)
        val origin = Place().apply {
            tab = Place.Tab.SHELF
            open = ShelfItem.Key(ResourceKind.DOC, "before")
            talk()
            tab = Place.Tab.MINE
            over = feeds
            searchFromDetail()
        }
        assertNull(origin.open)
        assertNull(origin.talk)
        val after = Place().apply { restore(origin.saved()) }
        assertTrue(after.searchingDetail)
        after.endSearch()
        assertEquals(Place.Tab.MINE, after.tab)
        assertTrue(after.over is Place.Over.Feeds)
        after.tab = Place.Tab.SHELF
        assertEquals("before", after.open?.id)
        assertTrue(after.talk != null)
        val nested = Place().apply {
            tab = Place.Tab.REVIEW
            over = Place.Over.Materials()
            switchDetail(Place.Tab.MINE)
            over = Place.Over.Style
            followPreference(Place.Tab.REVIEW)
        }
        assertNull(nested.over)
        nested.choose(Place.Tab.MINE)
        assertEquals(Place.Over.Style, nested.over)
        nested.switchDetail(Place.Tab.REVIEW)
        assertTrue(nested.over is Place.Over.Materials)
        val remote = Place.Over.Evidence("server", "T", EvidencePage.REPORT)
        assertNull(remote.anchor())
        restored.over = remote
        restored.switchDetail(Place.Tab.MINE)
        restored.forgetService()
        restored.choose(Place.Tab.TODAY)
        assertNull(restored.over)
    }

    @Test fun brainTypographyPreservesUserFacesAndUsesNativeEmphasis() {
        assertEquals(18.0, ReadingStyle().size, 0.001)
        assertEquals(1.80, ReadingStyle().line, 0.001)
        val existing = ReadingStyle(size = 19.0, line = 1.88, gaps = ReadingStyle.Level.SMALL)
        assertEquals(existing, ReadingStyle.of(existing.kept()))
        assertEquals(19f * 1.2f * 0.55f, ReadingLook(existing).gap, 0.001f)
        val faces = app.appearance.fonts
        val normal = faces.typeface(ReadingStyle.TEXT)
        val other = faces.all.single { it.title == "思源黑体" }
        assertTrue(faces.typeface(other.id) != android.graphics.Typeface.DEFAULT)
        val saved = app.getSharedPreferences("type-choices", android.content.Context.MODE_PRIVATE)
        val appearance = Appearance(saved, faces)
        val chosen = ReadingStyle(body = "missing.ttf", heading = other.id, size = 24.0, line = 2.1, customGap = 1.35)
        appearance.style = chosen
        assertEquals(android.graphics.Typeface.DEFAULT, faces.typeface(chosen.body))
        assertEquals(chosen, Appearance(saved, faces).style)
        assertEquals(10.0, ReadingStyle.of(chosen.copy(size = 7.0).kept()).size, 0.001)
        assertEquals(24.0, ReadingStyle.of(chosen.copy(size = 36.0).kept()).size, 0.001)
        assertEquals(30f, ReadingLook().titleSize, 0.001f)
        assertEquals(32.4f, ReadingLook(tablet = true).titleSize, 0.001f)
        assertEquals(18f, ReadingLook().heading(2).size, 0.001f)
        assertEquals(ReadingStyle.TEXT, ReadingLook().body.font)
        assertTrue(!ReadingLook().body.bold)
        assertEquals(ReadingStyle.SYSTEM, ReadingLook().heading(1).font)
        assertEquals(other.id, ReadingLook(chosen).heading(2).font)
        for (style in listOf(Spark.heading, Spark.sub, Spark.article, Spark.title)) {
            assertEquals(androidx.compose.ui.text.font.FontSynthesis.None, style.fontSynthesis)
            assertEquals(androidx.compose.ui.text.font.FontWeight.Medium, style.fontWeight)
        }
        val paint = android.text.TextPaint()
        for (measure in listOf(true, false)) {
            paint.typeface = normal
            paint.isFakeBoldText = true
            if (measure) NativeEmphasis().updateMeasureState(paint) else NativeEmphasis().updateDrawState(paint)
            assertEquals(systemSemiBold, paint.typeface)
            assertTrue(!paint.isFakeBoldText)
            assertEquals(android.graphics.Paint.Style.FILL, paint.style)
        }
    }

    @Test fun theIconChangesAfterThePersonHasLeft() {
        start()
        val kept = app.getSharedPreferences("appearance", android.content.Context.MODE_PRIVATE)
        fun shown() = app.packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(app.packageName), 0).map { it.activityInfo.name.substringAfterLast('.') }
        assertEquals(listOf("MainActivity"), shown())
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("阅读与外观").performScrollTo().performClick()
        screen.onNodeWithText("书中光").performScrollTo().performClick()
        screen.waitForIdle()
        shot("90-icons")
        assertEquals(listOf("MainActivity"), shown())
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
        assertEquals(listOf("IconBook"), shown())
        // And back again.
        AppIcon.choose(kept, AppIcon.STARS)
        AppIcon.apply(app, kept)
        assertEquals(listOf("IconStars"), shown())
        AppIcon.choose(kept, AppIcon.STROKE)
        AppIcon.apply(app, kept)
        assertEquals(listOf("MainActivity"), shown())
        // Chosen before it was the app's own: the entry that is on stays.
        fun set(name: String, state: Int) = app.packageManager.setComponentEnabledSetting(android.content.ComponentName(app.packageName, "dev.sparkcloud.spark2.$name"), state, android.content.pm.PackageManager.DONT_KILL_APP)
        set("IconStroke", android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_ENABLED)
        set("MainActivity", android.content.pm.PackageManager.COMPONENT_ENABLED_STATE_DISABLED)
        AppIcon.apply(app, kept)
        assertEquals(listOf("IconStroke"), shown())
        kept.edit().clear().apply()
        assertEquals(AppIcon.STROKE, AppIcon.chosen(kept))
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
    }

    @Test fun takesWhatAnotherAppShares() = runBlocking {
        val shared = Incoming.from(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "一篇好文章 https://example.com/a?utm_source=x"), app)
        assertEquals("一篇好文章", shared.title)
        assertTrue(shared.address!!.startsWith("https://example.com/a"))
        val uri = Uri.parse("content://other/one.md")
        shadowOf(app.contentResolver).registerInputStream(uri, "# 标题\n\n正文".byteInputStream())
        val file = Incoming.from(Intent(Intent.ACTION_SEND).setType("text/markdown").putExtra(Intent.EXTRA_STREAM, uri), app)
        assertEquals("# 标题\n\n正文", file.text)
        // Another app must not make Spark read its own files.
        val own = Incoming.from(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, Uri.parse("file:///data/data/x")), app)
        assertEquals(1, own.missed)
        assertTrue(own.isEmpty)
        for (name in listOf("", "0@")) {
            val lent = Uri.parse("content://$name${app.packageName}.files/lent/a.txt")
            shadowOf(app.contentResolver).registerInputStream(lent, "自己的文件".byteInputStream())
            assertEquals(1, Incoming.from(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_STREAM, lent), app).missed)
        }
    }

    @Test fun knowsWhatItLeftInTheCache() {
        val cache = java.nio.file.Files.createTempDirectory("cache").toFile()
        listOf("lent/report.pdf", "page12.pdf", "PDFBox7.tmp", "heard/audio", "WebView/data", "other.pdf").forEach { java.io.File(cache, it).run { parentFile!!.mkdirs(); writeText("") } }
        assertEquals(setOf("report.pdf", "page12.pdf", "PDFBox7.tmp"), leftovers(cache).map { it.name }.toSet())
        cache.deleteRecursively()
    }

    @Test fun aLargePictureBecomesSmaller() = runBlocking {
        val noise = Bitmap.createBitmap(2400, 1800, Bitmap.Config.ARGB_8888)
        val random = java.util.Random(1)
        noise.setPixels(IntArray(2400 * 1800) { random.nextInt() or (0xff shl 24) }, 0, 2400, 0, 0, 2400, 1800)
        val data = ByteArrayOutputStream().also { noise.compress(Bitmap.CompressFormat.JPEG, 90, it) }.toByteArray()
        assertTrue(data.size > 600_000)
        val answer = Pictures.fit(data) as dev.sparkcloud.spark2.core.PictureFitter.Answer.Picture
        val small = android.graphics.BitmapFactory.decodeByteArray(answer.data, 0, answer.data.size)
        assertEquals(1600, small.height)
        assertEquals("jpg", answer.ending)
        // The same words as title and as text are still a note.
        val twice = Incoming.from(Intent(Intent.ACTION_SEND).putExtra(Intent.EXTRA_SUBJECT, "明天买牛奶").putExtra(Intent.EXTRA_TEXT, "明天买牛奶"), app)
        assertEquals("明天买牛奶", twice.text)
    }

    @Test fun aFingerOnASheetDoesNotReachThePageBelow() {
        start()
        collect("一篇", "正文")
        waitFor("一篇")
        screen.onAllNodesWithText("一篇")[0].performClick()
        wait { texts().any { it.text.toString() == "正文" } }
        screen.onNodeWithContentDescription("更多操作").performClick()
        waitFor("编辑标题和正文")
        screen.onNodeWithText("编辑标题和正文").performClick()
        waitFor("保存")
        screen.onRoot().performTouchInput { click(androidx.compose.ui.geometry.Offset(width - 40f, 50f)) }
        screen.waitForIdle()
        screen.onAllNodesWithText("移到废纸篓").assertCountEquals(0)
        shot("20-editor")
    }

    @Test fun anArticleComesBackAfterTheWindowWasMadeAgain() {
        start()
        collect("一篇", "正文")
        waitFor("一篇")
        screen.onAllNodesWithText("一篇")[0].performClick()
        wait { texts().any { it.text.toString() == "正文" } }
        val text = texts().first { it.text.toString() == "正文" }
        assertTrue(text.createAccessibilityNodeInfo().actionList.any { it.label == "给整段划线" })
        screen.activityRule.scenario.recreate()
        wait { texts().any { it.text.toString() == "正文" } }
    }

    @Test fun aQuestionThatWasNotSentOutlivesTheApp() {
        val discussion = app.session.episodes!!.discussion(null)
        val place = Place()
        place.rows(discussion).seen = 8
        discussion.draft = "还没有发出的问题"
        val kept = place.saved()
        // As after a new start, where nobody remembers it.
        discussion.draft = ""
        val unopened = Place().also { it.restore(kept) }.saved()
        val rows = Place().also { it.restore(unopened) }.rows(discussion)
        assertEquals("还没有发出的问题", discussion.draft)
        assertEquals(Triple(8, 0, 0), rows.left)
        discussion.draft = ""
    }

    @Test fun aFormThatIsBeingFilledInComesBackAndDoesNotFillInAnotherOne() {
        start()
        waitFor("开始收录")
        screen.onNodeWithContentDescription("收录").performClick()
        fun ask(address: String, before: String = "https://…") {
            screen.onNode(hasSetTextAction() and hasText(before, substring = true)).performTextReplacement(address)
            screen.onNodeWithText("收录网页").performClick()
            waitFor("收录到 Spark")
        }
        ask("https://a.example.com/1")
        screen.onNode(hasSetTextAction() and hasText("备注（可选）", substring = true)).performTextInput("关于甲")
        screen.activityRule.scenario.recreate()
        waitFor("收录到 Spark")
        waitFor("https://a.example.com/1")
        waitFor("关于甲")
        screen.onNodeWithText("取消").performClick()
        waitFor("选择文件")
        ask("https://b.example.org/2", before = "a.example.com")
        screen.onAllNodesWithText("关于甲", substring = true).assertCountEquals(0)
    }

    @Test fun whatIsNewStandsOnTopWhenThePersonComesBack() {
        start()
        repeat(20) { collect("旧的第${it}篇", "正文") }
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        // Those of the same second stand in any order.
        waitFor("旧的第")
        Thread.sleep(1100)
        screen.onNodeWithText("我的").performClick()
        screen.waitForIdle()
        collect("新的一篇", "正文")
        screen.onNodeWithText("书架").performClick()
        waitFor("新的一篇")
        screen.onNodeWithText("新的一篇").assertIsDisplayed()
    }

    @Test fun whatIsNewCanBeChosenAndFolded() {
        shared("甲的第一篇", "正文", "news.example.com")
        shared("甲的第二篇", "正文", "news.example.com")
        start()
        waitFor("甲的第二篇")
        screen.onAllNodesWithText("甲的第二篇").onLast().performTouchInput { longClick() }
        waitFor("选择多篇")
        screen.onNodeWithText("选择多篇").performClick()
        waitFor("已选1篇")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        screen.waitForIdle()
        waitFor("已选1篇", gone = true)
        // A folded source stands as one row here too.
        screen.runOnUiThread { app.session.openLibrary()!!.folded!!.set("news.example.com", true) }
        screen.waitForIdle()
        waitFor("2篇，2篇未读")
    }

    @Test fun anArticleInTheTrashIsNotOfferedAgain() {
        start()
        val id = collect("读到一半", "正文")
        var isKept = false
        screen.runOnUiThread { app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, id))!!.let { page -> app.session.work { page.open(); page.keepPlace(page.state.value.section, 0); isKept = true } } }
        wait { isKept }
        collect("另一篇", "正文")
        waitFor("继续阅读")
        screen.runOnUiThread { app.session.work { app.session.openLibrary()!!.setArchived(id, true) } }
        waitFor("继续阅读", gone = true)
    }

    /** Subscriptions as an earlier start left them, and an article of one of them. */
    private fun follow() {
        val folder = File(app.filesDir, "Library/Feeds").apply { mkdirs() }
        File(folder, "manual").createNewFile()
        fun feed(id: String, title: String, kind: String, group: String, more: String = "") = File(folder, "$id.json").writeText(
            """{"id":"$id","title":"$title","kind":"$kind","group":"$group","address":"https://$title/feed","added":1,"attempted":1798000000,"start":5$more}""")
        feed("A", "news.example.com", "信息", "技术", ",\"checked\":1798000000")
        feed("B", "blog.example.org", "信息", "技术", ",\"failure\":\"地址已经失效（404）。\"")
        feed("C", "show.example.net", "播客", "")
    }

    private fun shared(title: String, text: String, host: String) {
        var done = false
        screen.runOnUiThread { app.session.work { app.session.openLibrary()!!.collect(Clip(title, "https://$host/${title.hashCode()}", text)); done = true } }
        wait { done }
    }

    private fun openSubscriptionDetail(address: String, title: String) {
        val subs = app.session.subscriptions!!
        screen.runOnUiThread { app.session.work {
            val offer = subs.look(address)
            subs.add(offer, offer.title, offer.kind, "", 0)
        } }
        wait { subs.state.value.feeds.size == 1 && subs.state.value.result != null }
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("订阅管理").performScrollTo().performClick()
        waitFor(title)
        screen.onNodeWithContentDescription("「$title」的设置").performClick()
    }

    @Test fun subscriptionCatalogueReloadsWithoutPicksAndMarksTheCollectedEpisode() {
        start()
        openSubscriptionDetail("https://audio.example.org/feed", "试验手记")
        screen.onNodeWithText("全部单集").performScrollTo().performClick()
        waitFor("共2项，已收0项")
        screen.onNodeWithText("复测记录第1期").performClick()
        screen.onNodeWithText("收进书架 · 1").assertIsDisplayed()
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        (app as TrialApp).feedRound = 2
        screen.onNodeWithText("挑选收录").performScrollTo().performClick()
        waitFor("共3项，已收0项")
        screen.onNodeWithText("收进书架 · 1").assertDoesNotExist()
        screen.onNodeWithText("复测记录第2期").performClick()
        screen.onNodeWithText("收进书架 · 1").performClick()
        waitFor("共3项，已收1项")
        screen.onNodeWithText("已收").assertIsDisplayed()
        screen.onNodeWithText("收进书架1项").assertIsDisplayed()
        screen.onNodeWithText("收进书架 · 1").assertDoesNotExist()
    }

    private fun batchCatalogue(count: Int, limit: Int, process: Boolean = true) {
        val pages = java.util.concurrent.atomic.AtomicInteger()
        val models = java.util.concurrent.atomic.AtomicInteger()
        claude { models.incrementAndGet(); "合成小结" }
        screen.runOnUiThread {
            val clipper = app.session.openLibrary()!!.clipper!!
            clipper.javaClass.getDeclaredField("reader").apply { isAccessible = true }
                .set(clipper, PageReader { pages.incrementAndGet(); PageReader.Page("合成条目", long) })
            assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-sonnet-5-6"), "synthetic"))
        }
        openSubscriptionDetail("https://batch.example/feed/$count", "合成清单")
        screen.onNodeWithText("挑选收录").performScrollTo().performClick()
        waitFor("全选未收的${count}项")
        screen.onNodeWithText("全选未收的${count}项").performClick()
        val library = app.session.library!!
        val before = runBlocking { library.size().count }
        screen.onNodeWithText(if (process) "收录并整理" else "收进书架 · $count").performClick()
        if (count <= limit) {
            waitFor("收进书架${count}项")
            screen.onNodeWithText("交给别处处理").assertDoesNotExist()
            assertEquals(before + count, runBlocking { library.size().count })
        } else {
            waitFor("已选${count}项。一次超过${limit}项，这台设备不自己做。")
            screen.onNodeWithText("交给别处处理").assertIsDisplayed()
            assertEquals(before, runBlocking { library.size().count })
            assertEquals(0, pages.get())
            assertEquals(0, models.get())
            assertTrue(app.session.mac!!.batches.value.outbox.entries.isEmpty())
            assertTrue(app.session.serviceBatches.outbox.items.isEmpty())
        }
    }

    @Test fun phoneCollectsTenHere() { start(); batchCatalogue(10, 10, process = false) }

    @Test @Config(qualifiers = "zh-rCN-sw750dp-w750dp-h832dp-xhdpi")
    fun openFoldStillAsksAtEleven() { start(); batchCatalogue(11, 10); shot("batch-fold-confirm") }

    @Test @Config(qualifiers = "zh-rCN-sw390dp-w844dp-h390dp-land-xhdpi")
    fun landscapePhoneStillAsksAtEleven() { start(); batchCatalogue(11, 10, process = false); shot("batch-landscape-confirm") }

    @Test @Config(qualifiers = "zh-rCN-sw800dp-w1200dp-h800dp-land-xhdpi")
    fun wideTabletCollectsThirtyHere() { start(); batchCatalogue(30, 30, process = false) }

    @Test @Config(qualifiers = "zh-rCN-sw800dp-w1200dp-h800dp-land-xhdpi")
    fun wideTabletAsksAtThirtyOne() { start(); batchCatalogue(31, 30); shot("batch-tablet-confirm") }

    @Test @Config(application = BatchTrialApp::class)
    fun phoneAsksBeforeElevenAndCanCancelOnMacPage() {
        start()
        batchCatalogue(11, 10)
        waitFor("合成文章模型")
        shot("batch-mac-confirm")
        val operations = (app as BatchTrialApp).operations
        assertTrue("task_conditions" in operations && "task_submit" !in operations)
        screen.onNodeWithText("交给 Mac 收录并整理").performScrollTo().performClick()
        waitFor("已交给 Mac，进度在「我的 → Mac」")
        repeat(3) {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        screen.onNodeWithText("我的 Mac").performScrollTo().performClick()
        screen.onNodeWithText("交给 Mac 的批量任务").performScrollTo().assertIsDisplayed()
        screen.onNodeWithText("11项 · 收录并整理").performScrollTo().assertIsDisplayed()
        shot("batch-mac-queue")
        screen.onNodeWithText("取消这批").performScrollTo().performClick()
        waitFor("正在停止，连上 Mac 后生效")
        screen.onNodeWithText("移除").performScrollTo().performClick()
        waitFor("交给 Mac 的批量任务", gone = true)
    }

    @Test @Config(application = BatchTrialApp::class)
    fun serviceExcludesArticlesAndResumesQueuedVideoOnReturn() {
        start()
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        val trial = app as BatchTrialApp
        trial.includeBatchVideo = true
        batchCatalogue(11, 10)
        screen.onNodeWithText("Spark Team").performClick()
        waitFor("这台服务只接收 YouTube 视频。10项文章或纯声音节目不会交出。")
        waitFor("翻译和小结用上面的模型")
        shot("batch-service-confirm")
        val operations = trial.operations
        assertTrue("preview" in operations && "submit" !in operations)
        trial.offline = true
        screen.onNodeWithText("交给服务收录并整理").performScrollTo().performClick()
        waitFor("1项已排队交给Spark Team")
        val queue = app.session.serviceBatches
        wait { !queue.isSending && queue.outbox.items.size == 1 }
        repeat(3) {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        screen.onNodeWithText("任务中心").performScrollTo().performClick()
        waitFor("1项在这台设备上等待交出")
        screen.onNodeWithText("现在交出").assertExists()
        screen.onNodeWithText("移除排队的").assertExists()
        shot("batch-service-queue")
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
        trial.offline = false
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
        wait { queue.outbox.items.single().state == ServiceOutbox.State.sent }
        assertEquals(1, operations.count { it == "submit" })
    }

    @Test fun catalogueReadsThePageBeforeAskingToOrganizeIt() {
        start()
        val body = CompletableDeferred<String>()
        val requests = java.util.concurrent.atomic.AtomicInteger()
        claude { requests.incrementAndGet(); "合成小结" }
        screen.runOnUiThread {
            val clipper = app.session.openLibrary()!!.clipper!!
            clipper.javaClass.getDeclaredField("reader").apply { isAccessible = true }
                .set(clipper, PageReader { PageReader.Page("第一轮测量", body.await()) })
            assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-sonnet-5-6"), "synthetic"))
        }
        openSubscriptionDetail("https://news.example.org/feed", "测量周报")
        screen.onNodeWithText("挑选收录").performScrollTo().performClick()
        waitFor("第一轮测量")
        screen.onNodeWithText("第一轮测量").performClick()
        screen.onNodeWithText("收录并整理").performClick()
        waitFor("正在读取正文…")
        screen.onNodeWithText("整理1篇？").assertDoesNotExist()
        body.complete(long)
        wait {
            shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofMillis(500))
            screen.onAllNodesWithText("整理1篇？").fetchSemanticsNodes().isNotEmpty()
        }
        waitFor("文字会一篇一篇发给 claude-sonnet-5-6")
        assertEquals(0, requests.get())
    }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun subscriptionDetailAndCatalogueOnTheInnerScreen() {
        start()
        openSubscriptionDetail("https://audio.example.org/feed", "试验手记")
        screen.onNodeWithText("全部单集").performScrollTo().assertIsDisplayed()
        screen.onNodeWithText("挑选收录").assertIsDisplayed()
        shot("s4-detail-wide")
        screen.onNodeWithText("挑选收录").performClick()
        waitFor("共2项，已收0项")
        screen.onNodeWithText("复测记录第1期").assertIsDisplayed()
        shot("s5-list-wide")
    }

    @Test fun pickingFromANewSubscriptionLeavesItPausedOnItsCatalogue() {
        start()
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("订阅管理").performScrollTo().performClick()
        screen.onNodeWithContentDescription("添加订阅").performClick()
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("网址")).performTextInput("https://audio.example.org/feed")
        screen.onNodeWithText("查找").performClick()
        waitFor("确认新订阅")
        screen.onNodeWithText("列出全部，只挑几项收").performScrollTo().performClick()
        waitFor("共2项，已收0项")
        assertTrue(app.session.subscriptions!!.state.value.feeds.single().paused)
        screen.onNodeWithText("完成").assertIsDisplayed()
        screen.onNodeWithContentDescription("返回").assertDoesNotExist()
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("订阅管理")
        screen.onNodeWithText("确认新订阅").assertDoesNotExist()
    }

    @Test fun subscriptionsStandInGroupsAndOpenTheirArticles() {
        follow()
        start()
        shared("新闻一篇", "正文", "news.example.com")
        waitFor("新闻一篇")
                shot("30-today-feeds")
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("订阅管理").performScrollTo().performClick()
        waitFor("blog.example.org")
        waitFor("1篇未读")
        screen.onNodeWithContentDescription("检查「news.example.com」").assertIsDisplayed()
        shot("31-subscriptions")
        screen.onNodeWithContentDescription("「技术」这一组").performClick()
        waitFor("只检查这一组")
        screen.onNodeWithText("整理没读过的…").performClick()
        // Without a model that comes first, and then the list is there again with the question.
        waitFor("默认模型")
        screen.onNode(hasSetTextAction() and hasText("密钥")).performTextInput("sk-trial")
        screen.onNodeWithText("claude-sonnet-5.5").performScrollTo().performClick()
        screen.onNodeWithText("保存").performClick()
        waitFor("没有可以整理的文章")
        shot("31b-plan")
        screen.onNodeWithText("好").performClick()
        screen.onNodeWithContentDescription("「news.example.com」的设置").performClick()
        waitFor("退订")
        shot("32-feed")
        screen.onNode(hasSetTextAction() and hasText("news.example.com")).performTextReplacement("每日新闻")
        screen.onNodeWithText("保存").performClick()
        waitFor("每日新闻")
        screen.onNodeWithContentDescription("添加订阅").performClick()
        waitFor("RSS 地址")
        shot("33-add-feed")
        screen.onNodeWithText("取消").performClick()
        waitFor("show.example.net")
        screen.onNodeWithText("show.example.net").performClick()
        waitFor("这里还没有资料")
        shot("34-feed-empty")
    }

    @Test fun severalRowsAreChosenFoldedAndSearched() {
        start()
        shared("甲篇", "开头。\n\n这里说到**量子**计算机。", "news.example.com")
        shared("乙篇", "别的内容", "news.example.com")
        shared("丙篇", "第三篇", "blog.example.org")
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("甲篇")
        waitFor("今天，")
        shot("40-shelf-days")
        // A closed day keeps its title.
        screen.onNodeWithText("今天，", substring = true).performClick()
        waitFor("甲篇", gone = true)
        screen.onNodeWithText("今天，", substring = true).performClick()
        waitFor("甲篇")
        screen.runOnUiThread { app.session.openLibrary()!!.folded!!.set("news.example.com", true) }
        waitFor("2篇未读")
        shot("41-folded")
        screen.onAllNodesWithText("news.example.com")[0].performClick()
        waitFor("甲篇")
        screen.onNodeWithText("最近更新").performClick()
        waitFor("不再折成一行")
        shot("42-menu")
        screen.onNodeWithText("不再折成一行").performClick()
        screen.onNodeWithContentDescription("搜索").performClick()
        screen.onNode(hasSetTextAction()).performTextInput("量子计算机")
        wait { screen.onAllNodesWithText("1篇").fetchSemanticsNodes().size == 1 }
        waitFor("这里说到量子计算机。")
        shot("43-search")
        screen.onNodeWithText("甲篇").performClick()
        wait { texts().any { "量子计算机" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        // The search is still there, and what was looked for is kept.
        waitFor("这里说到量子计算机。")
        screen.onNodeWithContentDescription("清空").performClick()
        // Clearing the query keeps the source filter. History is shown in global search.
        waitFor("乙篇")
        screen.onAllNodesWithText("2篇").assertCountEquals(2)
        screen.onNodeWithText("甲篇").assertIsDisplayed()
        screen.onNodeWithText("丙篇").assertDoesNotExist()
        wait { "量子计算机" in app.look.searches }
        shot("43b-source")
        screen.onNodeWithText("取消").performClick()
        waitFor("乙篇")
        screen.onNodeWithText("最近更新").performClick()
        screen.onNodeWithText("选择多篇").performClick()
        waitFor("已选0篇")
        screen.onNodeWithText("全选").performClick()
        waitFor("已选2篇")
        shot("44-picked")
        screen.onNodeWithText("处理").performClick()
        screen.onNodeWithText("移到废纸篓").performClick()
        waitFor("把2篇移到废纸篓？")
        shot("45-question")
        screen.onAllNodesWithText("移到废纸篓").let { it[it.fetchSemanticsNodes().size - 1] }.performClick()
        waitFor("这里还没有资料")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("丙篇")
        shot("45b-after")
        screen.onNodeWithContentDescription("搜索").performClick()
        waitFor("最近搜索")
        screen.onNodeWithText("量子计算机").assertIsDisplayed()
        shot("43b-recent")
        screen.onNode(hasSetTextAction()).performTextInput("第三篇")
        waitFor("丙篇")
    }

    private val long = "这一段写得足够长，才值得写小结。".repeat(40)

    @Test fun aModelIsChosenBeforeTheFirstSummary() {
        start()
        collect("长文章", long)
        waitFor("长文章")
        screen.onAllNodesWithText("长文章")[0].performClick()
        waitFor("写小结")
        shot("50-can-sum")
        screen.onNodeWithText("写小结").performClick()
        waitFor("默认模型")
        shot("51-assistant")
        // No other service is asked in a test.
        screen.onNodeWithText("OpenAI 兼容接口").performClick()
        screen.onNode(hasSetTextAction() and hasText("接口地址", substring = true)).performTextInput("http://model.example.com/v1")
        screen.onNode(hasSetTextAction() and hasText("密钥")).performTextInput("sk-trial")
        screen.onNode(hasSetTextAction() and hasText("模型名")).performScrollTo().performTextInput("trial-model")
        screen.onNodeWithText("保存").performClick()
        waitFor("接口地址要以 https:// 开头")
        shot("52-refused")
        screen.onNode(hasSetTextAction() and hasText("http://model", substring = true)).performTextReplacement("https://model.invalid/v1")
        screen.onNodeWithText("保存").performClick()
        waitFor("默认模型", gone = true)
        // The wish goes on by itself, and nobody answers there.
        wait { app.session.episodes!!.state.value.jobs.singleOrNull()?.title == "长文章" }
        assertEquals("trial-model", app.session.episodes!!.assistant.state.value.choice?.model)
        shot("53-working")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("我的").performClick()
        waitFor("整理任务")
        shot("54-mine")
        screen.onNodeWithText("整理任务").performClick()
        waitFor("长文章")
        shot("55-jobs")
        screen.onAllNodesWithText("长文章")[0].performClick()
        wait { texts().any { "这一段写得足够长" in it.text } }
    }

    @Test fun workThatStoppedIsToldAndItsWordsAreShown() {
        val id = "11111111-1111-4111-8111-111111111111"
        val folder = File(app.filesDir, "Library/Documents/$id").apply { mkdirs() }
        File(folder, "entry.json").writeText("""{"id":"$id","title":"第一期节目","rev":1,"created":1798000000,"updated":1798000000,"category":"播客","source":"节目","audio":"https://cdn.example.com/1.mp3","seconds":1800,"hasWords":true}""")
        File(folder, "body-1.md").writeText("简介。")
        File(folder, "words.json").writeText("""{"parts":[{"at":0,"text":"大家好，欢迎收听。","speaker":"主持人"},{"at":65,"text":"谢谢邀请。","speaker":"嘉宾"},{"at":3700.5,"text":"我们下期再见。","speaker":"主持人"}],"language":"zh-Hans","origin":"published"}""")
        File(app.filesDir, "Library/jobs.json").writeText("""{"jobs":[{"id":"$id","title":"第一期节目","wish":"a","step":"failed","words":"这一期没有字幕或文字稿。可以下载音频，在这台设备上转写。","isWordless":true,"changed":1798000000},
            {"id":"x","title":"第二期节目","wish":"b","step":"waiting","words":"在排队","isAutomatic":true},{"id":"y","title":"第三期节目","wish":"c","step":"done","words":"已写好小结和整理稿","changed":1798000000}],"halt":"连续3篇没有做成，先停下了。密钥不对。"}""")
        start()
        waitFor("先停下了")
        shot("56-today-halt")
        screen.onNodeWithText("先停下了", substring = true).performClick()
        waitFor("第三期节目")
        shot("57-jobs-halt")
        screen.onNodeWithText("第一期节目").performClick()
        wait { texts().any { "简介" in it.text } }
        waitFor("可以下载音频")
        screen.onNodeWithText("转写").performClick()
        waitFor("音频大约30 MB")
        shot("58-listen")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("整理稿").performClick()
        screen.onNodeWithText("文字记录").performClick()
        waitFor("我们下期再见")
        waitFor("1:01:40")
        shot("59-words")
    }

    @Test @Config(qualifiers = "zh-rCN-w900dp-h1500dp-xhdpi") fun todayFoldsNewMatchesAndOffersDecisions() {
        Tracking(app.getSharedPreferences(TrackingAlarm.STORE, 0)).add("合成主题")
        val now = System.currentTimeMillis() / 1000
        val ids = (1..4).map { "3333333$it-1111-4111-8111-111111111111" }
        for (id in ids) {
            val folder = File(app.filesDir, "Library/Documents/$id").apply { mkdirs() }
            File(folder, "entry.json").writeText("""{"id":"$id","title":"合成资料${id[7]}","rev":1,"created":$now,"updated":$now,"category":"剪藏","archived":true}""")
            File(folder, "body-1.md").writeText("合成主题正文${id[7]}")
        }
        start()
        waitFor("还没有关注项。可从「管理关注」恢复。")
        val library = app.session.library!!
        wait { File(library.root, "Brain/Noteworthy.json").isFile }
        screen.runOnUiThread {
            app.session.work {
                for (id in ids) library.setArchived(id, false)
                app.session.openLibrary()!!.refreshLists()
            }
        }
        val reason = "关注的「合成主题」有新资料"
        waitFor("全部4条")
        screen.onAllNodesWithText("值得关注").assertCountEquals(1)
        screen.onAllNodesWithText(reason).assertCountEquals(3)
        screen.onNodeWithText("全部4条").performClick()
        waitFor("收起")
        screen.onAllNodesWithText(reason).assertCountEquals(4)
        screen.onNodeWithText("收起").performClick()
        screen.onAllNodesWithText(reason)[0].performTouchInput { longClick() }
        screen.onNodeWithText("明天再看").performClick()
        waitFor("全部4条", gone = true)
        screen.onAllNodesWithText(reason)[0].performTouchInput { longClick() }
        screen.onNodeWithText("已阅").performClick()
        wait { screen.onAllNodesWithText(reason).fetchSemanticsNodes().size == 2 }
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.CREATED)
        // Simulate a reminder becoming due while Today is in the background.
        val watch = library.watch
        runBlocking { watch.decide(watch.state.value.rows.first(), until = now) }
        assertEquals(1, watch.state.value.rows.size)
        screen.activityRule.scenario.moveToState(androidx.lifecycle.Lifecycle.State.RESUMED)
        wait { watch.state.value.rows.size == 2 }
        wait { screen.onAllNodesWithText(reason).fetchSemanticsNodes().size == 2 }
        screen.onAllNodesWithText(reason)[0].performClick()
        wait { library.watch.state.value.rows.size == 1 }
    }

    @Test @Config(qualifiers = "zh-rCN-w900dp-h1200dp-xhdpi") fun todayChoosesAndTheShelfLeadsThrough() {
        val now = System.currentTimeMillis() / 1000
        val titles = listOf("播客" to "和一位灯塔看守人聊独处", "会议" to "从机柜到电网，重新计算 AI 的成本，以及数据中心怎样和城市共用电力", "信息" to "模型开始规划自己的推理过程", "信息" to "电网接入为什么要排队",
                            "剪藏" to "一座城市怎样决定拆掉高架桥", "论文" to "小模型如何从老师的错误中学习", "播客" to "为什么我们需要无聊", "剪藏" to "成本之外，算力还缺什么")
        titles.forEachIndexed { index, (category, title) ->
            val id = "2222222$index-1111-4111-8111-111111111111"
            val folder = File(app.filesDir, "Library/Documents/$id").apply { mkdirs() }
            File(folder, "entry.json").writeText("""{"id":"$id","title":"$title","rev":1,"created":$now,"updated":${now - index * 30_000},"category":"$category","source":"来源$index","summary":"这一篇讲了什么，用一两句话说明。"}""")
            File(folder, "body-1.md").writeText((0..40).joinToString("\n\n") { "第${it}段，有几句话。" })
        }
        start()
        // Without a model the line of the day says so, as on the iPhone, until the brief is turned off.
        waitFor("选一个模型，才能写今日简报")
        screen.runOnUiThread { app.session.episodes!!.assistant.setWritesBriefs(false) }
        waitFor("8篇未读")
        waitFor("换一批")
        val connection = app.session.openLibrary()!!
        wait { connection.picks.value?.size == 3 }
        val key = ShelfItem.Key(ResourceKind.DOC, "22222227-1111-4111-8111-111111111111")
        var isKept = false
        screen.runOnUiThread { app.session.work { connection.page(key)!!.let { page -> page.open(); page.keepPlace(page.state.value.section, 20) }; isKept = true } }
        wait { isKept }
        screen.onNodeWithText("复盘").performClick()
        screen.waitForIdle()
        screen.onNodeWithText("今天").performClick()
        waitFor("继续阅读")
        shot("80-today")
        val first = connection.picks.value!!.map { it.item.id }
        screen.onNodeWithText("换一批").performClick()
        wait { connection.picks.value!!.none { it.item.id in first } }

        // To the right for the star, to the left for the trash.
        val pick = connection.picks.value!!.first().item
        fun pull(by: Float) = screen.onAllNodesWithText(pick.title)[0].performTouchInput { down(center); repeat(8) { moveBy(androidx.compose.ui.geometry.Offset(by, 0f)); advanceEventTime(40) }; up() }
        // Swipe actions sit inside the card, which is inset from the viewport.
        val pane = screen.onAllNodesWithText(pick.title)[0].fetchSemanticsNode().boundsInRoot
        // The swipe target and heading share a margin.
        assertEquals(outerLeft("值得关注"), pane.left, 1f)
        val pickText = screen.onAllNodesWithText(pick.title, useUnmergedTree = true)[0].fetchSemanticsNode()
        assertEquals(outerLeft("值得关注"), pickText.boundsInRoot.left, 1f)
        val middle = pane.center.y
        fun press(x: Float) { screen.waitForIdle(); screen.onRoot().performTouchInput { click(androidx.compose.ui.geometry.Offset(if (x < 0) pane.right + x else pane.left + x, middle)) }; screen.waitForIdle() }
        pull(50f)
        shot("81-swiped")
        press(60f)
        wait { connection.store.record(pick.key).starred?.value == true }
        pull(-50f)
        press(-60f)
        waitFor("已移到废纸篓")
        wait { connection.picks.value!!.run { size == 3 && none { it.item.id == pick.id } } }
        screen.onNodeWithText("撤销").performClick()
        waitFor("8篇未读")
        screen.runOnUiThread { app.isOnline.value = false }
        waitFor("离线")
        shot("82-offline")
        screen.runOnUiThread { app.isOnline.value = true }

        screen.onNodeWithText("书架").performClick()
        waitFor("收藏与分类")
        shot("83-shelf")
        screen.onNodeWithText("剪藏").performClick()
        waitFor("2篇，2篇未读")
        shot("84-category")
        screen.onNodeWithTag("sibling-tabs").performScrollToNode(hasText("论文"))
        screen.onNodeWithText("论文").performClick()
        waitFor("小模型如何")
        waitFor("成本之外", gone = true)
        screen.onNodeWithContentDescription("搜索").performClick()
        // A scoped paper search stays in the paper directory, even after recreation.
        waitFor("搜索论文")
        screen.onNode(hasSetTextAction()).performTextInput("小模型")
        waitFor("小模型如何")
        screen.activityRule.scenario.recreate()
        waitFor("小模型如何")
        screen.onNode(hasSetTextAction()).assertTextContains("小模型")
        screen.onNodeWithText("成本之外", substring = true).assertDoesNotExist()
        screen.onNodeWithText("取消").performClick()
        waitFor("小模型如何")
        // Everything read leaves what was put aside.
        screen.onNodeWithText("今天").performClick()
        screen.runOnUiThread { titles.indices.forEach { connection.set(ReadingFlag.READ, true, ShelfItem.Key(ResourceKind.DOC, "2222222$it-1111-4111-8111-111111111111")) }; connection.set(ReadingFlag.LATER, true, key) }
        waitFor("全部已读")
        waitFor("稍后再读")
        shot("85-done")
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h640dp-night-xhdpi") fun largeLettersAtNightFitOnASmallPhone() {
        org.robolectric.RuntimeEnvironment.setFontScale(2f)
        shared("一篇标题比较长的文章，看它怎样折行", "正文", "news.example.com")
        start()
        waitFor("标题比较长")
        shot("86-large-today")
        for (tab in listOf("今天", "书架", "复盘", "我的")) screen.onAllNodesWithText(tab).let { it[it.fetchSemanticsNodes().size - 1] }.assertIsDisplayed()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("收藏与分类").performClick()
        waitFor("稍后再读")
        shot("87-large-shelf")
        screen.onNodeWithText("稍后再读").performClick()
        waitFor("这里还没有资料")
        shot("88-large-part")
        screen.onNodeWithText("我的").performClick()
        shot("89-large-mine")
    }

    @Test @Config(qualifiers = "zh-rCN-w850dp-h900dp-night-xhdpi")
    fun theWideDarkTodayUsesOneLeftMargin() {
        start()
        waitFor("先放一篇想读的资料")
        fun left(text: String) = screen.onAllNodesWithText(text).fetchSemanticsNodes().first().boundsInRoot.left
        assertEquals(left("先放一篇想读的资料"), left("可以从订阅中选一篇开读，或随手记下一段想法。"), 1f)
        assertEquals(left("先放一篇想读的资料"), left("开始收录"), 1f)
        shot("wide-dark-today-aligned")
    }

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun coverScrollAlignment() = checkScrollAlignment("cover", DayNight.LIGHT)

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun coverNightScrollAlignment() = checkScrollAlignment("cover", DayNight.DARK)

    @Test fun shelfStatisticsUseOnlyAvailableCounts() {
        assertEquals("暂无资料", shelfSummary(0, 0))
        assertEquals("共2,486篇资料 · 328篇未读", shelfSummary(2486, 328))
        assertEquals("共2篇资料 · 全部已读", shelfSummary(2, 0))
        assertEquals("共20篇资料", shelfSummary(20, null))
    }

    @Test fun phoneScrollAlignment() = checkScrollAlignment("phone", DayNight.LIGHT)
    @Test fun phoneNightScrollAlignment() = checkScrollAlignment("phone", DayNight.DARK)

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun unfoldedScrollAlignment() = checkScrollAlignment("inner", DayNight.LIGHT)

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun unfoldedNightScrollAlignment() = checkScrollAlignment("inner", DayNight.DARK)

    private fun checkScrollAlignment(mode: String, theme: DayNight) {
        screen.runOnUiThread { app.appearance.look = theme }
        val now = System.currentTimeMillis() / 1000
        listOf("为专注而设计", "光互连的下一步", "信息过载与深度阅读", "芯片设计的下一个十年",
            "通勤路上的十分钟", "科学家如何管理研究笔记", "折叠屏上的阅读体验", "一块芯片的能源账本",
            "大模型如何读懂一张图", "从一本书到一张知识地图", "在城市里重新发现步行", "声音里的城市记忆")
            .forEachIndexed { i, name -> lay("clip$i", name, "剪藏", "notes.example", now - i * 180) }
        lay("report1", "本周研究进展", "报告", "本机", now - 3600)
        lay("report2", "本月阅读复盘", "报告", "本机", now - 7200)
        start()
        waitFor("新到")
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        fun scroll(y: Float) {
            screen.onAllNodes(androidx.compose.ui.test.hasScrollToNodeAction())[0]
                .performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, y) }
            screen.waitForIdle()
        }
        val toolbar = screen.onNodeWithTag("compact-title-bar")
        for (page in listOf("今天", "书架", "复盘")) {
            if (page == "复盘") {
                var ready = false
                screen.runOnUiThread { app.session.work {
                    app.session.research!!.create("数据中心的供电", "security")
                    app.session.research!!.create("光互连的产业路径", "competition")
                    ready = true
                } }
                wait { ready }
            }
            if (page != "今天") screen.onNode(tab and hasText(page)).performClick()
            waitFor(when (page) { "书架" -> "分类"; "复盘" -> "继续研究"; else -> "新到" })
            val header = screen.onNodeWithTag("brain-header")
            val bounds = header.fetchSemanticsNode().boundsInRoot
            val dock = screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot
            val prefix = "$mode-$theme-$page"
            val paper = colors(Palette.CLOUD, theme == DayNight.DARK).paper.toArgb()
            for ((step, dy) in listOf(0f, 80f, 420f, 1800f, -6000f).withIndex()) {
                if (dy != 0f) scroll(dy)
                toolbar.assertDoesNotExist()
                assertSingleSparkBrand()
                assertEquals(bounds, header.fetchSemanticsNode().boundsInRoot)
                assertEquals(dock, screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot)
                val image = picture()
                val top = if (theme == DayNight.DARK) 0xFF22252C.toInt() else 0xFFFFFDF8.toInt()
                if (step == 0 || step == 4) assertEquals("$prefix top $step", top, image.getPixel(5, 6))
                for (y in listOf(12, 302, 450, image.height - 12)) {
                    for (shift in listOf(0, 8, 16)) {
                        val base = (paper shr shift) and 255
                        val start = (top shr shift) and 255
                        assertTrue("$prefix y=$y", ((image.getPixel(5, y) shr shift) and 255) in base..start)
                    }
                }
                assertEquals("$prefix bottom", paper, image.getPixel(5, image.height - 12))
                shot("$prefix-$step")
            }
            screen.onNodeWithContentDescription("搜索").performClick()
            val field = screen.onNode(hasSetTextAction())
            field.assertIsDisplayed()
            field.performTextInput("光互连")
            waitFor("光互连的下一步")
            shot("$prefix-search")
            screen.onNodeWithText("取消").performClick()
            assertEquals(bounds, header.fetchSemanticsNode().boundsInRoot)
        }
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h520dp-xhdpi")
    fun theDockKeepsThePaperInAShortWindow() {
        start()
        waitFor("先放一篇想读的资料")
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
            screen.runOnUiThread { app.appearance.look = theme }
            for (page in listOf("今天", "书架", "复盘")) {
                screen.onNode(tab and hasText(page)).performClick()
                screen.waitForIdle()
                val image = picture()
                // The exposed margin beside the dock stays on paper.
                val expected = if (theme == DayNight.LIGHT) 0xFFFAF8F2.toInt() else 0xFF1B1D22.toInt()
                assertEquals("$theme $page", expected, image.getPixel(3, 960))
                shot("short-$page-$theme")
            }
        }
    }

    private fun assertSingleSparkBrand() {
        screen.onAllNodes(hasText("Spark") or androidx.compose.ui.test.hasContentDescription("Spark")).assertCountEquals(1)
    }

    @Test @Config(qualifiers = "zh-rCN-w359dp-h760dp-xhdpi")
    fun narrowPageUsesTextOnly() {
        start()
        waitFor("先放一篇想读的资料")
        screen.onNodeWithContentDescription("Spark").assertDoesNotExist()
        assertEquals(19f * screen.density.density, outerLeft("先放一篇想读的资料"), 1f)
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h760dp-xhdpi")
    fun compactHeaderFitsOneLine() {
        start()
        waitFor("先放一篇想读的资料")
        assertSingleSparkBrand()
        assertEquals(56f * screen.density.density, screen.onNodeWithTag("brain-header").fetchSemanticsNode().boundsInRoot.height, 1f)
    }

    @Test fun shelfExcerptRemovesTransportMetadataOnly() {
        for (stamp in listOf("2026 年 1 月 2 日 08:30", "2026年1月2日08:30")) {
            assertEquals("正文", shelfExcerpt("- 生成时间：$stamp\n正文"))
        }
        assertEquals("", shelfExcerpt("来源：https://example.org/a?x=1\n生成时间：2026-12-21 08:10 | 作者：测试"))
        assertEquals("正文", shelfExcerpt("- 生成时间：2026-12-31\n- 来源：https://example.org\n正文"))
        assertEquals("正文 保留", shelfExcerpt("来源： https://example.org/a\n正文 https://example.org/b 保留"))
        assertEquals("生成时间：取决于输入", shelfExcerpt("生成时间：取决于输入"))
        assertEquals("正文", shelfExcerpt("原文链接：https://example.org/a\n正文"))
    }

    @Test fun phoneOverviewsShareTheShelfEdge() = checkOverviews(false)

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun foldCoverOverviewsShareTheShelfEdge() = checkOverviews(false, "fold-cover")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun unfoldedOverviewsShareTheShelfEdge() = checkOverviews(true)

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainDesignFoldEdges() = checkOverviews(true, "fold-810")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainLongDetailRailSurvivesNavigation() {
        val route = Place.Over.Feeds()
        val place = Place().apply { shape = Shape.OPEN; over = route }
        screen.runOnUiThread {
            screen.activity.setContent {
                Themed(colors(Palette.CLOUD, false)) {
                    if (place.over === route) BrainDetail(place, "订阅管理", "返回", {}, sidebar = {
                        repeat(36) { SideLine("分类 $it") {} }
                    }) { Meta("订阅列表") }
                    else TabBar(place, androidx.compose.ui.Modifier.navigationBarsPadding())
                }
            }
        }
        screen.waitForIdle()
        val root = screen.onRoot().fetchSemanticsNode().boundsInRoot
        fun bottom(tag: String) = screen.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot.bottom
        for (px in listOf(30, 96)) {
            screen.runOnUiThread {
                val bars = android.view.WindowInsets.Builder()
                    .setInsets(android.view.WindowInsets.Type.navigationBars(), android.graphics.Insets.of(0, 0, 0, px)).build()
                // Robolectric otherwise replays zero insets when the detail is remounted.
                screen.activity.window.decorView.setOnApplyWindowInsetsListener { _, _ -> bars }
                screen.activity.window.decorView.dispatchApplyWindowInsets(bars)
            }
            screen.waitForIdle()
            assertEquals(root.bottom, bottom("detail-divider"), 1f)
            assertEquals(root.bottom, bottom("detail-rail"), 1f)
            assertEquals(root.bottom - maxOf(39, px), bottom("main-dock"), 1f)
        }
        screen.onNodeWithTag("detail-rail").performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, 10000f) }
        screen.waitForIdle()
        screen.onNodeWithText("分类 35").assertIsDisplayed()
        shot("b23-detail-end")
        val last = screen.onNodeWithText("分类 35").fetchSemanticsNode().boundsInRoot
        screen.onNodeWithContentDescription("收起右栏").performClick()
        screen.onNodeWithTag("detail-rail").assertDoesNotExist()
        screen.onNodeWithContentDescription("显示右栏").performClick()
        assertEquals(last, screen.onNodeWithText("分类 35").fetchSemanticsNode().boundsInRoot)
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithTag("detail-rail").assertDoesNotExist()
        screen.onNodeWithText("今天").performClick()
        assertEquals(root.bottom - 96f, bottom("main-dock"), 1f)
        shot("b23-detail-return")
        assertEquals(last, screen.onNodeWithText("分类 35").fetchSemanticsNode().boundsInRoot)
    }

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainShelfActionsStayAvailableAfterScrolling() {
        for (n in 1..28) lay("shelf$n", "实验记录第${n}篇", "剪藏", "实验室", 1800000000L - n)
        start()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("书架")).performClick()
        waitFor("实验记录第1篇")
        val head = screen.onNodeWithTag("brain-first-line")
        val before = head.fetchSemanticsNode().boundsInRoot
        screen.onRoot().performTouchInput { swipeUp() }
        screen.waitForIdle()
        screen.onNodeWithText("实验记录第1篇").assertDoesNotExist()
        assertEquals(before, head.fetchSemanticsNode().boundsInRoot)
        screen.onNodeWithText("选材").assertIsDisplayed()
        screen.onNodeWithText("专注阅读").performClick()
        waitFor("1 / 5")
        waitFor("实验记录第1篇")
    }

    @Test fun brainShelfPaperFiltersStayWithinPapers() {
        val scope = ShelfFilter(category = "论文", source = "合成来源", paperFormat = ShelfFilter.PaperFormat.PDF, year = 2025)
        assertEquals(scope, scope.inDirectory("论文"))
        assertEquals(ShelfFilter(year = 2025), scope.inDirectory(""))
        assertEquals(ShelfFilter(category = "剪藏", year = 2025), scope.inDirectory("剪藏"))
    }

    @Test fun brainShelfKeepsDirectoryModesAcrossCategories() {
        assertEquals(listOf("全部", "剪藏", "随手记", "播客", "会议", "论文", "信息", "简报"),
            shelfCategories.map(::shelfCategoryTitle))
        val place = Place()
        place.open(ShelfFilter(category = "信息"))
        place.picks["info.mode"] = "articles"
        place.picks["info.child"] = "上次来源"
        place.switchShelfCategory("播客")
        place.picks["media.播客.filter"] = "单集收录"
        place.switchShelfCategory("简报")
        place.switchShelfCategory("信息")
        assertEquals("articles", place.picks["info.mode"])
        assertNull(place.picks["info.child"])
        place.switchShelfCategory("播客")
        assertEquals("单集收录", place.picks["media.播客.filter"])
        place.switchShelfCategory("")
        assertNull(place.part)
        assertEquals("articles", place.picks["info.mode"])
        place.open(null)
        assertTrue(place.picks.isEmpty())
    }

    @Test fun brainDockCountsSystemBarsOnce() {
        assertEquals(19.5.dp, dockBottom(Shape.OPEN, true, 15.dp))
        assertEquals(15.dp, dockBottom(Shape.PHONE, true, 15.dp))
        assertEquals(48.dp, dockBottom(Shape.OPEN, true, 48.dp))
        assertEquals(48.dp, dockBottom(Shape.PHONE, true, 48.dp))
    }

    private fun checkOverviews(unfolded: Boolean, mode: String = if (unfolded) "inner" else "cover") {
        start()
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
            screen.runOnUiThread { app.appearance.look = theme }
            val header = screen.onNodeWithTag("brain-header").fetchSemanticsNode().boundsInRoot
            val edge = (if (unfolded) 26f else 21f) * screen.density.density
            for ((page, labels) in listOf("书架" to listOf("暂无资料", "全部资料"),
                "今天" to listOf("先放一篇想读的资料", "开始收录"), "复盘" to listOf("研究主题", "本机研究"), "我的" to listOf("本机资料库"))) {
                screen.onNode(tab and hasText(page)).performClick()
                waitFor(labels.last())
                assertEquals(header, screen.onNodeWithTag("brain-header").fetchSemanticsNode().boundsInRoot)
                for (label in labels) assertEquals(label, edge + (if (!unfolded && label in listOf("暂无资料", "研究主题", "本机资料库")) 26f * screen.density.density else 0f), outerLeft(label), 1f)
                val line = screen.onNodeWithTag("brain-first-line").fetchSemanticsNode().boundsInRoot
                assertEquals(if (unfolded) header.bottom else header.top, line.top, 1f)
                if (unfolded) {
                    val rail = screen.onNodeWithTag("overview-rail").fetchSemanticsNode().boundsInRoot
                    val root = screen.onRoot().fetchSemanticsNode().boundsInRoot
                    assertEquals(root.bottom, rail.bottom, 1f)
                    val dock = screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot
                    assertEquals(rail.left / 2f, dock.center.x, 2f)
                    screen.onNodeWithContentDescription("收起右栏").performClick()
                    screen.waitForIdle()
                    val closed = screen.onNodeWithTag("brain-first-line").fetchSemanticsNode().boundsInRoot
                    val width = screen.onRoot().fetchSemanticsNode().boundsInRoot.width
                    val margin = 26f * screen.density.density + maxOf(0f, (width - 690f * screen.density.density) / 2f)
                    assertEquals(page, margin, closed.left, 1f)
                    assertEquals(page, width - margin, closed.right, 1f)
                    assertEquals(page, line.top, closed.top, 1f)
                    screen.onNodeWithContentDescription("显示右栏").performClick()
                    screen.waitForIdle()
                    assertEquals(line, screen.onNodeWithTag("brain-first-line").fetchSemanticsNode().boundsInRoot)
                }
                val surfaces = colors(Palette.CLOUD, theme == DayNight.DARK).overview
                val image = picture()
                assertEquals("$mode $theme $page top", if (theme == DayNight.DARK) 0xFF22252C.toInt() else 0xFFFFFDF8.toInt(), image.getPixel(5, 6))
                for (y in 1280 until image.height) assertEquals("dock edge $mode $theme y=$y", surfaces.paper.toArgb(), image.getPixel(3, y))
                if (page == "我的") {
                    verifyMineEdge(edge)
                    val row = screen.onNodeWithText("订阅管理").fetchSemanticsNode().boundsInRoot
                    assertEquals(surfaces.paper.toArgb(), image.getPixel(row.center.x.toInt(), row.center.y.toInt()))
                }
                shot("$mode-$page-$theme")
            }
        }
    }

    @Test fun readingSlidersFollowReadingOrder() {
        start()
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("阅读与外观").performScrollTo().performClick()
        val labels = listOf("字号", "行距", "段间距", "页边距", "最大栏宽")
        fun slider(label: String) = screen.onNodeWithContentDescription(label)
        screen.onNodeWithText("标题大小").performScrollTo()
        for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
            screen.runOnUiThread { app.appearance.look = theme }
            val bounds = labels.map { slider(it).assertIsDisplayed().fetchSemanticsNode().boundsInRoot }
            assertTrue(bounds.toString(), bounds.all { it.height >= 96f })
            assertTrue(bounds.zipWithNext().all { (a, b) -> a.bottom <= b.top })
            shot("reading-$theme")
        }
        val before = app.appearance.style
        slider("段间距").performSemanticsAction(SemanticsActions.SetProgress) { it(1.25f) }
        screen.waitForIdle()
        assertEquals(before.copy(customGap = 1.25), app.appearance.style)
        slider("字号").performTouchInput { swipeRight(startX = center.x, endX = width - 1f) }
        screen.waitForIdle()
        assertEquals(before.copy(customGap = 1.25, size = ReadingStyle.sizes.endInclusive), app.appearance.style)
        slider("字号").performSemanticsAction(SemanticsActions.SetProgress) { it(10f) }
        screen.waitForIdle()
        slider("字号").performTouchInput { swipeRight(startX = 42f, endX = width - 1f) }
        screen.waitForIdle()
        assertEquals(ReadingStyle.sizes.endInclusive, app.appearance.style.size, 0.001)
    }

    @Test fun theNightCanBeChosenWhateverTheSystemShows() {
        shared("夜里读的文章", long, "news.example.com")
        start()
        waitFor("夜里读的文章")
        fun ground() = picture().getPixel(3, 1480)
        assertEquals(colors(Palette.CLOUD, false).overview.paper.toArgb(), ground())
        screen.runOnUiThread { app.appearance.look = DayNight.DARK }
        screen.waitForIdle()
        assertEquals(colors(Palette.CLOUD, true).overview.paper.toArgb(), ground())
        shot("90-night-today")
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("收藏与分类").performClick()
        waitFor("稍后再读")
        shot("91-night-shelf")
        screen.onNodeWithText("我的").performClick()
        shot("92-night-mine")
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("阅读与外观").performScrollTo().performClick()
        waitFor("版式只存在这台手机上")
        screen.onNodeWithText("外观").performScrollTo()
        shot("93-night-style")
        screen.onNodeWithText("外观").performClick()
        shot("94-night-menu")
        screen.onNodeWithText("云淡风轻").performClick()
        screen.waitForIdle()
        assertEquals(DayNight.LIGHT, app.appearance.look)
    }

    @Test fun theDefaultAppearancesColourAllOfSpark() {
        start()
        val id = collect("智能体权限的设计方法", made)
        collect("企业智能体权限管理", "另一篇。")
        val page = app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, id))!!
        fun everyLook(name: String) {
            val palette = Palette.CLOUD
            for (look in listOf(DayNight.LIGHT, DayNight.DARK)) {
                screen.runOnUiThread { app.appearance.look = look }
                screen.waitForIdle()
                val base = colors(palette, look == DayNight.DARK)
                val colors = if (name == "today") base.overview else base
                assertEquals("$palette $look", colors.paper.toArgb(), picture().getPixel(3, if (name == "today") 1480 else 300))
                fun reads(words: androidx.compose.ui.graphics.Color, ground: androidx.compose.ui.graphics.Color) =
                    assertTrue("$palette $look", androidx.core.graphics.ColorUtils.calculateContrast(words.toArgb(), ground.toArgb()) >= 4.5)
                for (ground in listOf(colors.paper, colors.soft, colors.bar, colors.sheet)) for (words in listOf(colors.ink, colors.muted, colors.accent)) reads(words, ground)
                for (ground in listOf(colors.side, colors.mark, colors.noted, colors.hit)) reads(colors.ink, ground)
                for (ground in listOf(colors.swipe, colors.beside, colors.grave)) reads(androidx.compose.ui.graphics.Color.White, ground)
                reads(colors.accent, colors.side)
                shot("c-$name-${palette.ordinal}${if (look == DayNight.DARK) "n" else "d"}")
            }
        }
        waitFor("智能体权限的设计方法")
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performTouchInput { down(center); repeat(8) { moveBy(androidx.compose.ui.geometry.Offset(50f, 0f)); advanceEventTime(40) }; up() }
        everyLook("today")
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithContentDescription("搜索").performClick()
        screen.onNode(androidx.compose.ui.test.hasSetTextAction()).performTextInput("权限")
        waitFor("同样", gone = true)
        waitFor("企业智能体权限管理")
        everyLook("search")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("今天").performClick()
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performClick()
        waitFor("展开")
        screen.runOnUiThread { page.go(ReadingSection.BODY, page.state.value.text.outline(dev.sparkcloud.spark2.core.Bilingual.Language.BOTH)[2].block) }
        waitFor("第3节")
        select(texts().first { it.text.startsWith("这是第 3 章") }, 2, 8, 0)
        waitFor("撤销", gone = true)
        everyLook("article")
        screen.onNodeWithContentDescription("阅读与外观").performClick()
        everyLook("style")
    }

    @Test fun severalArticlesArePlannedBeforeAnythingIsSent() {
        start()
        val assistant = app.session.episodes!!.assistant
        screen.runOnUiThread { assertEquals(null, assistant.save(ModelChoice(ModelChoice.Provider.COMPATIBLE, "trial-model", "https://model.invalid/v1"), "sk-trial")) }
        collect("长文章", long)
        collect("短文章", "只有一句。")
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("长文章")
        screen.onNodeWithText("最近更新").performClick()
        screen.onNodeWithText("选择多篇").performClick()
        screen.onNodeWithText("全选").performClick()
        screen.onNodeWithText("处理").performClick()
        screen.onNodeWithText("整理…").performClick()
        waitFor("整理1篇？")
        waitFor("1篇正文太短")
        shot("60-plan")
        assertEquals(0, app.session.episodes!!.state.value.jobs.size)
    }

    private fun pair() {
        screen.runOnUiThread { app.session.open(TrialService.LINK); app.session.confirmPairing("合成手机", remember = true) }
        wait { app.session.connection.value != null }
    }

    private fun click(text: String) = screen.onAllNodesWithText(text).onLast().performClick()

    private fun meeting() {
        val service = (app as TrialApp).service
        for ((at, title) in listOf("数据中心的供电", "机柜级液冷", "光互连的下一步").withIndex()) {
            service.put("talk$at", title, "讲了什么。\n\n第二段。")
            service.file("talk$at", "会议", "2026合成大会")
        }
        service.put("paper", "一篇关于推理的论文", "正文")
        service.file("paper", "论文", "某刊")
    }

    @Test fun whatTheServiceHasCanBeDownloaded() {
        meeting()
        start()
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        screen.onNodeWithText("书架").performClick()
        waitFor("4篇")
        screen.onNodeWithText("收藏与分类").performClick()
        waitFor("云端")
        shot("90-shelf-cloud")
        screen.onNodeWithText("云端").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("2026合成大会")
        waitFor("3个议题")
        shot("91-cloud")
        click("选择")
        waitFor("尚未选择")
        screen.onNodeWithText("2026合成大会").performClick()
        waitFor("3个议题")
        screen.onNodeWithText("下载到本机").assertIsDisplayed()
        shot("92-cloud-chosen")
        click("下载到本机")
        waitFor("已下载3篇到本机")
        shot("93-cloud-done")
        click("好")
        waitFor("已下载3篇到本机", gone = true)
    }

    @Test fun talksOfAMeetingCanBeChosen() {
        meeting()
        start()
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        screen.onNodeWithText("会议").performScrollTo().performClick()
        waitFor("阅读大会总结", gone = true)
        waitFor("推荐")
        screen.onNodeWithText("推荐").performScrollTo().performClick()
        waitFor("我的会议")
        screen.onNodeWithContentDescription("合成大会2026，3个议题").performClick()
        waitFor("选择")
        shot("94-meeting")
        click("选择")
        click("全选")
        waitFor("已选3项")
        shot("95-meeting-chosen")
        click("下载到本机")
        waitFor("已下载3篇到本机")
    }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi") fun foldingKeepsWhatIsTicked() {
        meeting()
        start()
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        click("书架")
        waitFor("全部资料")
        click("会议")
        waitFor("推荐")
        screen.onNodeWithText("推荐").performClick()
        waitFor("我的会议")
        screen.onNodeWithContentDescription("合成大会2026，3个议题").performClick()
        waitFor("选择")
        click("选择")
        click("全选")
        waitFor("已选3项")
        fold(isUpright = true)
        screen.onNodeWithText("已选3项").assertIsDisplayed()
        screen.onNodeWithText("下载到本机").assertIsDisplayed()
    }

    private fun share(intent: Intent) = ActivityScenario.launch<ShareActivity>(intent.setClass(app, ShareActivity::class.java))

    @Test fun aSharedPageStandsInTheSheetBeforeItIsSaved() {
        start()
        share(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, "https://www.example.com/power").putExtra(Intent.EXTRA_SUBJECT, "数据中心怎样和城市共用电力")).use { sheet ->
            waitFor("example.com")
            waitFor("保存")
            screen.onAllNodesWithText("Spark").onLast().assertIsDisplayed()
            screen.onNodeWithContentDescription("标题").assertIsDisplayed()
            screen.onNode(hasSetTextAction() and hasText("备注（可选）", substring = true)).performTextInput("记一笔")
            var window: View? = null
            sheet.onActivity { window = it.window.decorView }
            screen.waitForIdle()
            System.getenv("SPARK_SHOTS")?.let { folder ->
                val view = window!!
                val picture = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { screen.runOnUiThread { view.draw(Canvas(it)) } }
                File(folder).mkdirs()
                File(folder, "96-share.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
            }
            screen.onNodeWithText("保存").performClick()
            waitFor("已保存到这台手机")
        }
        waitFor("数据中心怎样和城市共用电力")
    }

    @Test fun nothingSharedCannotBeSaved() {
        start()
        share(Intent(Intent.ACTION_SEND).setType("text/plain")).use {
            waitFor("没有可以收录的内容。")
            screen.onNodeWithText("保存").assertIsNotEnabled()
        }
    }

    @Test fun aCloudHasASquare() {
        val service = (app as TrialApp).service
        service.isCloud = true
        TrialService.PICTURE = java.util.Base64.getEncoder().encodeToString(ByteArrayOutputStream().also { Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray())
        service.put("far", "服务上的文章", "第一段，说说同步。\n\n第二段。\n\n![示意图](https://images.invalid/sample.png)")
        start()
        click("书架")
        assertEquals(0, screen.onAllNodesWithText("公共订阅与广场").fetchSemanticsNodes().size)
        pair()
        waitFor("收藏与分类")
        screen.onNodeWithText("收藏与分类").performClick()
        screen.onAllNodes(androidx.compose.ui.test.hasScrollToNodeAction()).onFirst().performScrollToNode(hasText("公共订阅与广场"))
        shot("a0-shelf")
        waitFor("公共订阅与广场")
        screen.onNodeWithText("公共订阅与广场").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("先在「来源」里关注")
        click("来源")
        waitFor("合成日报")
        screen.onNodeWithContentDescription("关注：合成日报").performClick()
        waitFor("取消关注")
        shot("a1-sources")
        click("最新")
        waitFor("三种做法的比较")
        screen.onNodeWithContentDescription("收录：三种做法的比较").performClick()
        waitFor("阅读")
        shot("a2-latest")
        click("广场")
        waitFor("周末读到的一篇好文章")
        shot("a3-square")
        click("全文")
        wait { screen.onAllNodesWithContentDescription("图片1").fetchSemanticsNodes().isNotEmpty() }
        shot("a4-post")
        // An own article on the service can be recommended.
        click("今天")
        waitFor("服务上的文章")
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("服务上的文章"))
        screen.onAllNodesWithText("服务上的文章")[0].performSemanticsAction(SemanticsActions.OnClick)
        // A wait alone may never draw what the click asked for.
        screen.waitForIdle()
        wait { texts().any { "说说同步" in it.text } }
        waitFor("图片：示意图（在浏览器打开）")
        screen.onNodeWithText("下载图片").assertDoesNotExist()
        screen.onNodeWithContentDescription("更多操作").performClick()
        waitFor("推荐到广场…")
        click("公开划线")
        waitFor("4人划过")
        shot("a5-marks")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("更多操作").performClick()
        click("推荐到广场…")
        waitFor("公开昵称")
        shot("a6-write")
        screen.onNodeWithText("预览").performScrollTo().performClick()
        waitFor("请填写公开昵称")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("公开昵称")).performTextInput("合成读者")
        screen.onNodeWithText("预览").performScrollTo().performClick()
        waitFor("我有权公开这些内容")
        // Nobody should publish what they did not see.
        screen.onNodeWithText("公开昵称：合成读者").assertIsDisplayed()
        shot("a7-preview")
        screen.onNodeWithText("我有权公开这些内容").performScrollTo().performClick()
        screen.onNodeWithText("发布").performScrollTo().performClick()
        waitFor("撤回")
        shot("a8-own")
    }

    private fun openCloudResearch() {
        click("复盘")
        screen.onAllNodes(hasScrollToNodeAction()).onLast().performScrollToNode(hasText("云端研究"))
        click("云端研究")
    }

    @Test fun cloudResearchExplainsTheMissingConnection() {
        start()
        openCloudResearch()
        waitFor("还没有连接Spark Cloud或Spark Team。在“我的”里连接后，就能在这里发起研究，关上这台设备也会继续。")
        shot("phone/cloud-unpaired")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("研究档案")
    }

    private fun prepareCloudResearch(): TrialService {
        val service = (app as TrialApp).service
        service.cloudResearch = true
        service.put("sample", "云端合成样本", "样本甲")
        service.put("shared", "共享合成样本", "样本乙", isShared = true, owner = "other")
        start()
        collect("本机合成样本", "样本丙")
        pair()
        openCloudResearch()
        waitFor("发起研究")
        click("发起研究")
        screen.onNodeWithContentDescription("想弄清什么问题？").performTextInput("样本发生了什么变化？")
        click("选择资料")
        waitFor("云端合成样本")
        screen.onAllNodesWithText("本机合成样本").assertCountEquals(0)
        screen.onAllNodesWithText("共享合成样本").assertCountEquals(0)
        click("云端合成样本")
        waitFor("已选1/10篇")
        shot("phone/cloud-picker")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        screen.onNodeWithText("核对资料和费用").performScrollTo().performClick()
        waitFor("同意并开始")
        screen.onNodeWithText("同意并开始").performScrollTo()
        screen.onNodeWithText("合成模型").assertExists()
        screen.onNodeWithText("0.42美元").assertExists()
        screen.onNodeWithText("3美元").assertExists()
        assertTrue(service.cloudTasks.isEmpty())
        shot("phone/cloud-price")
        return service
    }

    @Test fun cloudResearchStartsOnlyAfterConsent() {
        prepareCloudResearch()
        click("同意并开始")
        waitFor("等待开始")
        screen.onNodeWithText("样本发生了什么变化？").assertExists()
        shot("phone/cloud-list")
    }

    @Test fun cloudResearchReportReturnsToTheTaskList() {
        val service = (app as TrialApp).service
        service.cloudResearch = true
        service.put("report", "合成研究报告", "合成样本增加了两项。")
        service.cloudTasks["topic"] = JSONObject("""{"task":"topic","kind":"topic","question":"合成样本有何变化？",
            "materials":1,"limit":420000,"number":2,"state":"finished","done":1,"all":1,"spent":100000,"at":2,"result":"report"}""")
        start()
        pair()
        openCloudResearch()
        waitFor("报告已写好")
        click("看报告")
        wait { texts().any { "合成样本增加了两项。" in it.text } }
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("看报告")
        screen.onNodeWithText("云端研究").assertIsDisplayed()
        screen.onNodeWithText("看报告").assertIsDisplayed()
    }

    @Test fun cloudTrackingShowsFindingsAndStopsAfterConfirmation() {
        val service = (app as TrialApp).service
        service.cloudResearch = true
        service.put("sample", "合成跟踪资料", "提到了合成对象。")
        start()
        pair()
        openCloudResearch()
        waitFor("发起研究")
        click("发起研究")
        click("定期跟踪")
        screen.onNodeWithContentDescription("要跟踪的名称，每行一个").performTextInput("合成对象")
        screen.onNodeWithText("开始跟踪").performScrollTo().performClick()
        waitFor("正在跟踪，每天查看一次")
        click("看发现")
        waitFor("合成跟踪资料")
        screen.onNodeWithText("提到“合成对象”").assertIsDisplayed()
        screen.onNodeWithText("合成跟踪资料").assertIsDisplayed()
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("看发现")
        click("停止")
        waitFor("停止这项研究？")
        screen.onNodeWithText("停止后不再查看新资料，已有的发现会保留。").assertIsDisplayed()
        screen.onNode(hasText("停止") and hasAnyAncestor(isDialog())).performClick()
        waitFor("已停止")
        screen.onNodeWithText("已停止").assertIsDisplayed()
        screen.onNodeWithText("停止").assertDoesNotExist()
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun cloudResearchFromFoldReview() {
        (app as TrialApp).service.cloudResearch = true
        start()
        pair()
        click("复盘")
        waitFor("研究档案")
        val entry = screen.onNode(hasText("云端研究") and hasAnyAncestor(hasTestTag("overview-rail")))
        entry.assertIsDisplayed()
        shot("fold/cloud-review")
        entry.performClick()
        waitFor("发起研究")
        click("发起研究")
        waitFor("发起云端研究")
        screen.onNodeWithText("选择资料").assertIsDisplayed()
        shot("fold/cloud-form")
    }

    @Test fun cloudResearchKeepsTheUnansweredStartAcrossRecreation() {
        val service = prepareCloudResearch()
        val reply = kotlinx.coroutines.CompletableDeferred<Unit>()
        service.duringStart = {
            reply.await()
            throw dev.sparkcloud.spark2.core.ReadingProblem(dev.sparkcloud.spark2.core.ReadingProblem.Kind.LOST)
        }
        click("同意并开始")
        wait { service.cloudTasks.isNotEmpty() }
        val id = service.cloudTasks.keys.single()
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("请稍候…")
        screen.activityRule.scenario.recreate()
        reply.complete(Unit)
        waitFor("继续刚才的发起")
        click("继续刚才的发起")
        waitFor("没有收到答复，不知道有没有开始。")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("继续刚才的发起")
        click("继续刚才的发起")
        screen.onNodeWithText("再试一次").performScrollTo()
        shot("phone/cloud-retry")
        service.duringStart = null
        screen.onNodeWithText("再试一次").performScrollTo().performClick()
        waitFor("再试一次", gone = true)
        waitFor("等待开始")
        assertEquals(listOf(id), service.cloudTasks.keys.toList())
    }

    @Test fun researchIsReviewedAndFedFromAnArticle() {
        val service = (app as TrialApp).service
        service.hasResearch = true
        service.put("far", "服务上的文章", "第一段，说说同步。\n\n第二段写到**新供应商**已经通过认证。")
        start()
        pair()
        click("今天")
        // A dot on the tab says that something is due.
        wait { screen.onAllNodesWithContentDescription("有到期的复核").fetchSemanticsNodes().isNotEmpty() }
        click("复盘")
        waitFor("待复核")
        wait { listOf("暂无证据", "支持", "反驳").any { screen.onAllNodesWithText(it, substring = true).fetchSemanticsNodes().isNotEmpty() } }
        shot("b0-review")
        click("主要客户会在一年内引入第三家供应商")
        waitFor("主要客户把两家供应商增加到三家，新供应商的份额约一成。")
        shot("b1-judgement")
        click("主要客户把两家供应商增加到三家，新供应商的份额约一成。")
        waitFor("行业周报：供应商名单")
        shot("b2-text")
        screen.onNodeWithContentDescription("返回").performClick()
        click("复核")
        waitFor("状态，目前为部分支持")
        click("获得支持")
        screen.onNodeWithText("核对新版本").performScrollTo().performClick()
        waitFor("请写下理由。")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("理由")).performTextInput("第三家已通过认证")
        shot("b3-review")
        screen.onNodeWithText("核对新版本").performScrollTo().performClick()
        waitFor("确认新版本")
        screen.onNodeWithText("保存新版本").performScrollTo().performClick()
        waitFor("，第三家已通过认证")
        screen.onNodeWithContentDescription("返回").performClick()
        wait { screen.onAllNodesWithContentDescription("有到期的复核").fetchSemanticsNodes().isEmpty() }
        click("复盘")
        waitFor("全部研究项目")
        shot("b4-review")
        screen.onNodeWithText("全部研究项目").performScrollTo().performClick()
        waitFor("供应链重组")
        shot("b5-projects")
        click("供应链重组")
        waitFor("待核实问题")
        shot("b6-overview")
        for ((index, part) in listOf("判断", "指标", "日历", "报告").withIndex()) {
            click(part)
            waitFor(listOf("现有供应商的份额会降到五成以下", "10.2%", "客户公布年度供应商名单", "第三季度复核")[index])
            shot("b7-$index")
        }
        screen.onNodeWithContentDescription("新增").performClick()
        click("录入数值")
        waitFor("已核对原文")
        shot("b8-figure")
        click("取消")
        screen.onNodeWithContentDescription("返回").performClick()
        // From an article, by selecting words.
        click("今天")
        waitFor("服务上的文章")
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("服务上的文章"))
        screen.onAllNodesWithText("服务上的文章")[0].performClick()
        wait { texts().any { "新供应商" in it.text } }
        val words = texts().first { "新供应商" in it.text }
        val at = words.text.indexOf("新供应商")
        select(words, at, at + 4, 2)
        waitFor("加入后，项目的其他参与人可以阅读这篇文章的全文。")
        shot("b9-gather")
        click("反驳")
        screen.onNodeWithText("加入").performScrollTo().performClick()
        waitFor("加入研究", gone = true)
        wait { texts().any { "新供应商" in it.text } }
        val file = app.session.research!!.file("p1")
        assertEquals(listOf("opposes", "opposes", "supports"), file.state.value.proofs("thesis", "t1").map { it.relation })
        // Nothing stays when the service goes.
        screen.runOnUiThread { app.session.disconnect() }
        wait { app.session.connection.value == null }
        assertEquals(null, file.state.value.project)
    }

    @Test fun aResearchProjectLivesOnThePhoneAndGoesToTheService() {
        val service = (app as TrialApp).service
        service.hasResearch = true
        service.takesResearch = true
        service.put("far", "服务上的文章", "第一段。")
        start()
        collect("产能的报道", "开头一段。\n\n新产线的产能在去年翻了一倍。")
        click("复盘")
        waitFor("研究项目")
        shot("c0-review-empty")
        screen.onNodeWithText("全部研究项目").performScrollTo().performClick()
        wait { screen.onAllNodesWithContentDescription("添加").fetchSemanticsNodes().size == 1 }
        shot("c1-projects-empty")
        screen.onNodeWithContentDescription("添加").performClick(); click("新建研究项目")
        waitFor("名称")
        // With one place there is nothing to choose.
        assertEquals(0, screen.onAllNodesWithText("保存在").fetchSemanticsNodes().size)
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("名称")).performTextInput("产能跟踪")
        shot("c2-new")
        screen.onNodeWithText("新建").performScrollTo().performClick()
        waitFor("新建研究项目", gone = true)
        waitFor("存在这部手机")
        val research = app.session.research!!
        val id = research.state.value.projects!!.single().id
        shot("c3-overview")
        var done = false
        screen.runOnUiThread { app.session.work { assertNull(research.file(id).addJudgement("行业会出现产能过剩", java.time.LocalDate.now())); done = true } }
        wait { done }
        screen.onNodeWithContentDescription("返回").performClick()
        click("今天")
        waitFor("产能的报道")
        screen.onAllNodesWithText("产能的报道")[0].performClick()
        wait { texts().any { "翻了一倍" in it.text } }
        val words = texts().first { "翻了一倍" in it.text }
        val at = words.text.indexOf("新产线")
        select(words, at, at + 13, 2)
        waitFor("这篇文章现在的全文会存进项目。")
        shot("c4-gather")
        screen.onNodeWithText("加入").performScrollTo().performClick()
        waitFor("加入研究", gone = true)
        assertEquals(listOf("supports"), research.file(id).state.value.let { it.proofs("thesis", it.judgements.single().id) }.map { it.relation })
        screen.onNodeWithContentDescription("返回").performClick()
        // With a service there are two places, and the project can be put there.
        pair()
        click("复盘")
        // The list of projects was left open there. It reads the service by itself.
        waitFor("供应链重组")
        waitFor("产能跟踪")
        shot("c5-both")
        click("产能跟踪")
        waitFor("存在这部手机")
        screen.onRoot().performTouchInput { swipeUp() }
        waitFor("传到Team…")
        shot("c6-upload")
        screen.onNodeWithText("传到Team…").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("把这个项目传到Team？")
        shot("c7-question")
        screen.onNodeWithText("传到Team").performClick()
        waitFor("已传到Team。")
        shot("c8-uploaded")
        assertEquals(3, research.state.value.projects!!.size)
        // What is open stays when the service goes, as it is no part of it.
        screen.runOnUiThread { app.session.disconnect() }
        wait { app.session.connection.value == null }
        waitFor("存在这部手机")
        assertEquals(listOf("产能跟踪"), research.state.value.projects!!.map { it.name })
    }

    @Test fun theChoiceOfPlaceShowsWithAService() {
        (app as TrialApp).service.hasResearch = true
        start()
        pair()
        click("复盘")
        waitFor("全部研究项目")
        screen.onNodeWithText("全部研究项目").performScrollTo().performClick()
        waitFor("供应链重组")
        screen.onNodeWithContentDescription("添加").performClick(); click("新建研究项目")
        waitFor("保存在")
        waitFor("不会传给服务")
        shot("c9-place")
    }

    @Test fun whatLiesOnTheServiceGoesToTheTrashAfterAQuestion() {
        val service = (app as TrialApp).service
        service.put("far", "服务上的文章", "第一段。", isShared = true)
        start()
        pair()
        click("今天")
        waitFor("服务上的文章")
        screen.onAllNodesWithText("服务上的文章")[0].performClick()
        wait { texts().any { "第一段" in it.text } }
        screen.onNodeWithContentDescription("更多操作").performClick()
        click("移到废纸篓")
        waitFor("共享也会停止")
        shot("a9-leaving")
        screen.onAllNodesWithText("移到废纸篓").fetchSemanticsNodes().let { assertEquals(1, it.size) }
        click("移到废纸篓")
        waitFor("撤销")
        wait { texts().none { "第一段" in it.text } }
        shot("a9-gone")
        click("撤销")
        waitFor("服务上的文章")
    }

    @Test fun theVaultOpensWithItsPassword() {
        val encoder = java.util.Base64.getEncoder()
        fun seal(key: ByteArray, plain: ByteArray, more: ByteArray) = javax.crypto.Cipher.getInstance("AES/GCM/NoPadding").run {
            init(javax.crypto.Cipher.ENCRYPT_MODE, javax.crypto.spec.SecretKeySpec(key, "AES"), javax.crypto.spec.GCMParameterSpec(128, ByteArray(12)))
            updateAAD(more)
            doFinal(plain)
        }
        val outer = javax.crypto.SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(javax.crypto.spec.PBEKeySpec("trial".toCharArray(), ByteArray(16), 100_000, 256)).encoded
        val key = ByteArray(32) { it.toByte() }
        val wrapped = seal(outer, key, "SPKVAULT1".toByteArray())
        val header = """{"version":1,"kdf":{"algorithm":"pbkdf2-sha256","iterations":100000,"salt":"${encoder.encodeToString(ByteArray(16))}"},"wrapped_key":{"nonce":"${encoder.encodeToString(ByteArray(12))}","ciphertext":"${encoder.encodeToString(wrapped.copyOf(32))}","tag":"${encoder.encodeToString(wrapped.copyOfRange(32, 48))}"}}"""
        val picture = ByteArrayOutputStream().also { Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        fun file(name: String, data: ByteArray) = JSONObject().put("path", name).put("data", encoder.encodeToString(data))
        fun pack(id: String, title: String, body: String) = "$id.spark-enc" to "SPKENC1".toByteArray() + ByteArray(12) + seal(key, JSONObject().put("format", "spark-vault-item").put("version", 1).put("kind", "clip").put("title", title).put("source", "合成来源").put("date", "2026-01-02").put("added_at", id)
            .put("files", JSONArray(listOf(file("a.md", body.toByteArray()), file("附件/a.png", picture), file("附件/材料.pdf", byteArrayOf(1)))))
            .put("records", JSONObject().put("excerpts", JSONArray(listOf("一句摘录"))).put("remark", JSONObject().put("note", "一段感想"))).toString().toByteArray(), "SPKENC1".toByteArray() + id.toByteArray())
        val files = listOf(".vault.json" to header.toByteArray(), pack("00000000000000a1", "锁起来的一篇", "## 小标题\n\n正文，**重点**。\n\n![](附件/a.png)"), pack("00000000000000b2", "另一篇", "正文"))
        start()
        click("我的")
        waitFor("保险箱")
        screen.onNodeWithText("保险箱").performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        waitFor("选择压缩包")
        shot("b0-vault-empty")
        screen.runOnUiThread { app.session.work { app.vault.bring(object : dev.sparkcloud.spark2.core.Vault.Source { override fun entries() = files.asSequence().map { (name, data) -> dev.sparkcloud.spark2.core.Vault.Source.Entry(name) { data.inputStream() } } }) } }
        waitFor("2篇，已锁上")
        assertTrue(screen.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE != 0)
        screen.onNode(hasSetTextAction()).performTextInput("wrong")
        click("解锁")
        waitFor("密码不对")
        shot("b1-vault-locked")
        screen.onNode(hasSetTextAction()).performTextInput("trial")
        click("解锁")
        waitFor("锁起来的一篇")
        shot("b2-vault-list")
        click("锁起来的一篇")
        wait { screen.onAllNodesWithContentDescription("图片").fetchSemanticsNodes().isNotEmpty() }
        shot("b3-vault-article")
        screen.onNodeWithText("附件：材料.pdf").performScrollTo().performClick()
        waitFor("关闭")
        click("关闭")
        screen.onNodeWithText("附件：材料.pdf").assertIsDisplayed()
        click("锁上")
        waitFor("已锁上")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.waitForIdle()
        assertEquals(0, screen.activity.window.attributes.flags and android.view.WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Test fun onlyWhatThePersonChoseIsTidiedAway() {
        val picture = ByteArrayOutputStream().also { Bitmap.createBitmap(600, 300, Bitmap.Config.ARGB_8888).apply { eraseColor(0xff4477aa.toInt()) }.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
        start()
        val id = collect("有多余图片的文章", "看图 ![](attachments/used.png)", listOf(NamedFile("used.png", picture), NamedFile("spare.png", picture + 0)))
        runBlocking { app.session.openLibrary()!!.editor(id)!!.let { editor -> editor.open(); editor.change(body = "看图 ![](attachments/used.png)"); editor.save() } }
        click("我的")
        waitFor("清理没有用到的文件")
        screen.onNodeWithText("清理没有用到的文件").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("spare.png")
        // It was collected only now.
        waitFor("清理（0 KB）")
        screen.onNodeWithText("有多余图片的文章").performClick()
        shot("c0-cleanup")
        screen.onNodeWithText("清理（", substring = true).performClick()
        waitFor("删除1张图片？")
        shot("c1-ask")
        click("删除")
        waitFor("没有可以清理的内容")
    }

    @Test fun aServiceIsAskedAboutBeforeAnythingIsSent() {
        val service = (app as TrialApp).service
        service.put("far", "服务上的文章", "第一段，说说同步。\n\n第二段。")
        service.put("open", "共享给别人的文章", "旧的正文", isShared = true)
        service.put("gift", "同事分享的文章", "第一段，说说同步。\n\n第二段。", isShared = true, owner = "colleague")
        start()
        val id = collect("手机上的随手记", "这一条要存到服务。")
        pair()
        waitFor("让这台手机和 Spark Team 保持一致？")
        waitFor("服务上的文章")
        shot("70-sync-question")
        assertEquals(null, service.body(id))
        // What lies on the service stands in the same lists, marked as what is not on the phone.
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("手机上的随手记"))
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("别人分享", substring = true))
        assertEquals(1, screen.onAllNodesWithText("服务上的文章").fetchSemanticsNodes().size)
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("收藏与分类").performClick()
        screen.onNode(hasScrollToNodeAction() and SemanticsMatcher.keyIsDefined(SemanticsProperties.VerticalScrollAxisRange))
            .performScrollToNode(hasText("别人分享"))
        shot("70b-shelf")
        screen.onNodeWithText("别人分享").performSemanticsAction(SemanticsActions.OnClick)
        screen.onNodeWithText("与我分享").assertIsSelected()
        waitFor("同事分享的文章")
        shot("70c-shared")
        screen.onNodeWithText("今天").performClick()
        screen.onNodeWithText("开始同步").performClick()
        wait { service.body(id) == "这一条要存到服务。" }
        waitFor("保持一致", gone = true)

        // Its text can only be changed in the library of the phone, and somebody else reads it on the service.
        screen.runOnUiThread { app.session.work { app.session.openLibrary()!!.editor("open")!!.run { open(); change(body = "新的正文"); save() }; app.session.librarySync.value!!.run(whole = false) } }
        wait { app.session.librarySync.value!!.state.value.held.size == 1 }
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("资料库同步").performScrollTo().performClick()
        waitFor("停止共享并同步")
        shot("71-mine-sync")
        // The bar at the bottom would take a tap on what just scrolled in.
        screen.onNodeWithText("停止共享并同步").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("其他人将看不到这篇")
        shot("72-end-sharing")
        screen.onAllNodesWithText("停止共享并同步")[1].performClick()
        wait { service.body("open") == "新的正文" }

        // What another device wrote about an article shows on its page. This one stays on the service.
        service.marks("gift", """{"m1":{"section":"body","state":"moved","paragraph":1,"start":0,"end":3,"quote":"第二段","note":"别的手机写的","updatedAt":5}}""")
        screen.onNodeWithText("今天").performClick()
        // The page is still being laid out when the tab is tapped.
        waitFor("同事分享的文章")
        // It stands under 值得关注 and under 新到.
        screen.onAllNodesWithText("同事分享的文章").onFirst().performClick()
        wait { texts().any { "说说同步" in it.text } }
        waitFor("正在读取", gone = true)
        shot("73-service-page")
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("加星标").performClick()
        openNotes()
        waitFor("原文改过，这一处的位置变了，请核对。")
        shot("74-service-notes")
        screen.onNodeWithText("位置对，就放在这里").performClick()
        waitFor("请核对", gone = true)
        wait { service.isStarred("gift") }
        screen.onNodeWithText("改笔记").performClick()
        screen.onNode(hasSetTextAction() and hasText("别的手机写的")).performTextReplacement("这台手机改的")
        // It goes up once the typing rests.
        shadowOf(Looper.getMainLooper()).idleFor(java.time.Duration.ofSeconds(2))
        wait { service.note("gift", "m1") == "这台手机改的" }
        shot("75-service-mark")
    }

    /** Gives these answers in the place of a model, so that nothing goes to a real one. */
    private fun answers(vararg texts: String) {
        val left = texts.toMutableList()
        val assistant = app.session.episodes!!.assistant
        val models = assistant.javaClass.getDeclaredField("load").apply { isAccessible = true }
        val reply = Class.forName("${models.type.name.substringBefore('$')}\$Reply").getConstructor(Int::class.java, String::class.java)
        models.set(assistant, java.lang.reflect.Proxy.newProxyInstance(models.type.classLoader, arrayOf(models.type)) { _, _, _ ->
            reply.newInstance(200, JSONObject().put("choices", JSONArray().put(JSONObject().put("finish_reason", "stop").put("message", JSONObject().put("content", left.removeAt(0))))).toString())
        })
    }

    /** A made-up Claude, which also searches. */
    private fun claude(answer: (String) -> String) {
        val assistant = app.session.episodes!!.assistant
        val models = assistant.javaClass.getDeclaredField("load").apply { isAccessible = true }
        val reply = Class.forName("${models.type.name.substringBefore('$')}\$Reply").getConstructor(Int::class.java, String::class.java)
        models.set(assistant, java.lang.reflect.Proxy.newProxyInstance(models.type.classLoader, arrayOf(models.type)) { _, _, args ->
            val question = args[0]
            val body = question.javaClass.getDeclaredMethod("getBody").invoke(question) as String
            val found = JSONObject().put("type", "web_search_tool_result").put("content", JSONArray().put(JSONObject().put("url", "https://example.org/a")).put(JSONObject().put("url", "https://example.org/b")))
            reply.newInstance(200, JSONObject().put("stop_reason", "end_turn").put("content", JSONArray().put(found).put(JSONObject().put("type", "text").put("text", answer(body)))).toString())
        })
    }

    @Test fun recentTopicsAndInstitutionsShowOnTheResearchPage() {
        start()
        for (title in listOf("并网排队", "燃气自备", "长期购电")) collect(title, "说的是数据中心的电力。$title。", link = "https://example.org/${title.hashCode()}")
        screen.runOnUiThread { assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.ANTHROPIC, "claude-sonnet-5-6"), "synthetic")) }
        claude { body ->
            when {
                "过去一年" in body -> """{"findings":[{"fact":"甲：电力够用","url":"https://example.org/b","date":"2026年1月8日"},{"fact":"甲：电力会短缺","url":"https://example.org/a","date":"2026年12月1日"}]}"""
                "web_search" in body -> """{"findings":[{"fact":"并网排队变长","url":"https://example.org/a","date":"12月1日"}]}"""
                "最关注的主题" in body -> """{"topics":[{"name":"数据中心电力","words":["并网","燃气"],"en":["grid"],"articles":[1,2]}]}"""
                "前后说法" in body -> """{"changes":[{"who":"电力，甲","kind":"观点改变","summary":"从电力够用改为会短缺","before":{"from":"W1","text":"电力够用"},"after":{"from":"W2","text":"电力会短缺"}}]}"""
                else -> """{"topics":[{"name":"数据中心电力","lines":[{"text":"并网排队时间越来越长，新机房要多等几年","from":"W1"},{"text":"一些公司改用自备燃气发电来缩短等待","from":"A1"}],"judgement":"接下来看各地电网的扩容进度。","projects":[]}]}"""
            }
        }
        click("复盘")
        waitFor("全部研究项目")
        screen.onNodeWithText("全部研究项目").performScrollTo().performClick()
        waitFor("打开「最近关注」后")
        click("打开…")
        waitFor("每天最多认一次")
        screen.onAllNodes(androidx.compose.ui.test.isToggleable())[0].performClick()
        click("联网与花费")
        waitFor("每日上限")
        shot("n1-spending")
        screen.onAllNodes(androidx.compose.ui.test.isToggleable())[0].performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("读过2篇")
        shot("n2-research")
        click("数据中心电力")
        waitFor("初步判断")
        shot("n3-topic")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("添加").performClick(); click("跟踪的机构")
        waitFor("机构名称或网址")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("机构名称或网址")).performTextInput("某研究所")
        click("添加")
        waitFor("不再跟踪", gone = true)
        shot("n4-orgs")
        screen.onNodeWithContentDescription("返回").performClick()
        // The card stands beside that of the topic.
        wait { app.session.orgViews.state.value.orgs.single().changes.isNotEmpty() }
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction() and androidx.compose.ui.test.SemanticsMatcher.keyIsDefined(androidx.compose.ui.semantics.SemanticsProperties.HorizontalScrollAxisRange)).performScrollToNode(hasText("机构观点"))
        shot("n5-cards")
        click("机构观点")
        waitFor("电力会短缺")
        shot("n6-institutions")
    }

    @Test fun getsThingsDoneFromToday() {
        answers("""{"reply":"好","plans":[{"action":"mark","flag":"starred","on":true,"where":{"title_contains":"周报"}},{"action":"collect","address":"https://example.org/a"},{"action":"subscribe","address":"https://evil.test/feed"},{"action":"review","kind":"reading","days":7}]}""",
                """{"ask":true}""", "周报 电网", "电网排队时间变长 [1]。")
        start()
        for (n in 1..5) collect("周报第${n}期", "这一期讲电网排队。".repeat(30))
        screen.runOnUiThread { assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/trial-model"), "synthetic")) }
        screen.onNodeWithText("提问，或交代一件事").performClick()
        screen.onNode(hasSetTextAction() and hasText("提问，或交代一件事")).performTextInput("周报都加星标，收一下 https://example.org/a，再写近7天的阅读复盘")
        screen.onNodeWithText("发送").performClick()
        waitFor("改了5篇")
        waitFor("正在执行", gone = true)
        shot("127-agent-cards")
        screen.onAllNodesWithText("收录")[0].assertExists()
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("网址要由你写在对话里", substring = true))
        shot("128-agent-more-cards")
        screen.onNode(hasSetTextAction() and hasText("提问，或交代一件事")).performTextInput("电网排队怎么样")
        screen.onNodeWithText("发送").performClick()
        waitFor("电网排队时间变长")
        shot("129-agent-question")
        // The questions asked so far have a page of their own, from where the person comes back.
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("以前的问答").performClick()
        waitFor("存成复盘")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("阅读复盘：近7天")
    }

    @Test fun tidiesTheLibrary() {
        answers("""{"tools":[{"name":"list_articles","args":{"where":{"title_contains":"机器人"}}}]}""",
                """{"reply":"找到这些文章，核对后点执行。","plans":[{"action":"add_tag","tag":"机器人","where":{"title_contains":"机器人"}},{"action":"replace_text","find":"人形","replace":"双足","where":{"title_contains":"机器人"}},{"action":"fold","name":"贴文","where":{"domains":["x.com"]}},{"action":"delete","where":{}}]}""",
                """{"reply":"这个我做不了。没有换图标的动作。暂时没有替代办法。","plans":[]}""")
        start()
        val ids = (1..8).map { collect("机器人进工厂，第${it}篇", "人形机器人走进第 $it 间工厂。") }
        for (n in 1..3) collect("一条贴文 $n", "贴文的内容 $n。", link = "https://x.com/maker/status/$n")
        screen.runOnUiThread { assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/trial-model"), "synthetic")) }
        screen.onNodeWithText("书架").performClick()
        waitFor("11篇")
        screen.onRoot().performTouchInput { swipeUp() }
        shot("119-shelf")
        // The box to ask in stands on 「今天」 alone.
        screen.onAllNodesWithText("提问，或交代一件事").assertCountEquals(0)
        screen.onNodeWithText("今天").performClick()
        screen.onNodeWithText("提问，或交代一件事").performClick()
        waitFor("可以问资料库里的内容")
        shot("120-agent")
        screen.onNode(hasSetTextAction() and hasText("提问，或交代一件事")).performTextInput("给机器人的文章加标签，再把人形换成双足")
        screen.onNodeWithText("发送").performClick()
        waitFor("找到这些文章")
        // Tags and the group are done at once, the replacement waits for a tap.
        waitFor("改了8篇")
        waitFor("已折叠成一组")
        waitFor("正在执行", gone = true)
        shot("121-agent-answer")
        screen.onAllNodesWithText("执行").assertCountEquals(1)
        screen.onNodeWithText("执行").performScrollTo().performClick()
        waitFor("正在执行", gone = true)
        wait { screen.onAllNodesWithText("改了8篇").fetchSemanticsNodes().size == 2 }
        shot("123-agent-all")
        var body = ""
        fun read() { body = ""; screen.runOnUiThread { app.session.work { body = app.session.library!!.content(ids[0]).body } }; wait { body.isNotEmpty() } }
        read()
        assertEquals("双足机器人走进第 1 间工厂。", body.trim().lines().last())
        screen.onNode(hasSetTextAction() and hasText("提问，或交代一件事")).performTextInput("把图标换掉")
        screen.onNodeWithText("发送").performClick()
        waitFor("这个我做不了")
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("做不到的事").performClick()
        waitFor("没有换图标的动作")
        shot("124-tidy-refusals")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("操作记录").performClick()
        waitFor("替换文字")
        screen.onAllNodesWithText("撤销")[0].performClick()
        waitFor("已撤销")
        shot("125-tidy-operations")
        read()
        assertEquals("人形机器人走进第 1 间工厂。", body.trim().lines().last())
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("书架").performClick()
        screen.onAllNodes(hasScrollToNodeAction())[0].performScrollToNode(hasText("全部资料"))
        screen.onAllNodesWithText("全部资料")[0].performSemanticsAction(SemanticsActions.OnClick)
        waitFor("3篇，3篇未读")
        shot("126-folded")
        screen.onNodeWithText("贴文").performClick()
        waitFor("一条贴文 1")
        shot("127-group")
    }

    @Test fun reviewMovesNewTopicToTheHeaderAndKeepsShelfSources() {
        start()
        click("复盘")
        waitFor("新建研究主题")
        screen.onNodeWithText("新建").assertDoesNotExist()
        screen.onNodeWithContentDescription("新建研究项目").assertDoesNotExist()
        screen.onNodeWithText("从书架选材").performScrollTo().performClick()
        waitFor("选择研究主题")
        click("取消")
        screen.onNodeWithText("新建研究主题").performScrollTo().performClick()
        waitFor("名称")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("名称")).performTextInput("样例主题")
        screen.onNodeWithText("新建").performScrollTo().performClick()
        waitFor("研究材料")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("继续研究")
        val header = screen.onNodeWithTag("brain-header").fetchSemanticsNode().boundsInRoot
        val action = screen.onNodeWithText("新建").fetchSemanticsNode().boundsInRoot
        assertTrue(action.center.x > header.center.x && action.center.y in header.top..header.bottom)
        screen.onNodeWithText("新建研究主题").assertDoesNotExist()
        screen.onNodeWithContentDescription("新建研究项目").assertDoesNotExist()
        screen.onNodeWithText("从书架选材").performScrollTo().performClick()
        waitFor("选择研究主题")
        click("取消")
        screen.onNodeWithText("新建").performClick()
        waitFor("新建研究项目")
    }

    @Test fun asksTheLibraryAndWritesReviews() {
        start()
        // As if a model had answered on an earlier day.
        val folder = File(app.filesDir, "Library/Questions/all.library").apply { mkdirs() }
        val id = collect("怎样过早晨", "早晨要留白，不要排满。".repeat(60), link = "https://example.org/morning")
        collect("A quiet morning", "# A quiet morning\n\n" + "People plan a quiet morning and leave most things out of it, which surprised the author a lot.\n\n".repeat(6))
        File(folder, "turns").writeText("""{"turns":[{"question":"早晨怎么过比较好？","answer":"几篇都说要**留白** [1]：\n\n- 不要排满\n- 先喝茶，再看消息","cited":[{"number":1,"title":"怎样过早晨","id":"$id","kind":"剪藏","day":"2026-12-24","source":"剪藏"}],"model":"trial-model","writer":"试用"}],"kept":0}""")
        screen.onNodeWithText("复盘").performClick()
        waitFor("读书笔记")
        shot("60-look-back")
        screen.onNodeWithText("复盘报告").performScrollTo().performClick()
        waitFor("写好的复盘会列在这里")
        shot("60-review")
        screen.onNodeWithText("阅读复盘").performClick()
        waitFor("近7天没有阅读记录")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("剪藏复盘").performClick()
        waitFor("先选一个模型")
        waitFor("会用到1篇")
        screen.onNodeWithText("先选一个模型").performClick()
        waitFor("模型服务")
        screen.runOnUiThread { app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.OPEN_ROUTER, "maker/trial-model"), "synthetic") }
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("会把这1篇的标题")
        shot("61-write")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("向整个资料库提问，回答注明出处")
        screen.onNodeWithText("向 Spark 提问").assertDoesNotExist()
        screen.onNodeWithText("讨论").performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        waitFor("几篇都说要留白")
        shot("62-discussion")
        screen.onNodeWithText("怎样过早晨").performClick()
        wait { texts().any { "早晨要留白" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("存成复盘")
        screen.onNodeWithText("存成复盘").performClick()
        waitFor("已存成一篇复盘")
        screen.onNodeWithText("打开").performClick()
        waitFor("用到的原文1篇")
        shot("63-report")
        screen.onNodeWithText("用到的原文1篇").performClick()
        screen.onAllNodesWithText("怎样过早晨").onLast().performClick()
        wait { texts().any { "早晨要留白" in it.text } }
        repeat(3) { screen.onNodeWithContentDescription("返回").performClick(); screen.waitForIdle() }
        waitFor("读书笔记")
        screen.onNodeWithText("复盘报告").performScrollTo().performClick()
        waitFor("历史报告")
        waitFor("讨论：早晨怎么过比较好？")
        shot("64-reviews")
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("A quiet morning")
        screen.onNodeWithText("A quiet morning").performClick()
        waitFor("翻译成中文")
        shot("65-foreign")
        screen.onNodeWithText("翻译成中文").performClick()
        waitFor("还没有译文的7段")
        shot("66-translate")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("追问…").performClick()
        waitFor("根据这一篇的内容回答")
        screen.onNode(hasSetTextAction() and hasText("输入问题")).performTextInput("作者为什么惊讶？")
        shot("67-follow-up")
        assertEquals("作者为什么惊讶？", app.session.episodes!!.discussion(app.session.openLibrary()!!.list(dev.sparkcloud.spark2.core.ShelfFilter()).state.value.items.first { it.title == "A quiet morning" }.id).draft)
    }

    @Test fun looksBackAtHighlightsAndTopics() {
        start()
        val texts = listOf("具身智能的一年", "机器人进工厂", "芯片的新工艺").map { it to collect(it, "$it。第一段写了四件事。\n\n第二段也值得划线。") }
        val connection = app.session.openLibrary()!!
        var isReady = false
        screen.runOnUiThread { app.session.work {
            for ((at, text) in texts.withIndex()) {
                val page = connection.page(ShelfItem.Key(ResourceKind.DOC, text.second))!!
                page.open()
                page.setTags(listOf(listOf("具身智能", "OpenAI"), listOf("具身智能", "Open AI"), listOf("芯片"))[at])
                if (at < 2) page.highlight(listOf(0, 1).map { dev.sparkcloud.spark2.core.ReaderPage.Range(listOf(it), 0, 5) })
            }
            isReady = true
        } }
        wait { isReady }
        screen.onNodeWithText("复盘").performClick()
        waitFor("读书笔记")
        screen.onNodeWithText("读书笔记").performScrollTo().performClick()
        waitFor("划线最多的主题，共4处")
        shot("100-look-back")
        // As on the iPhone, the page begins with what has words of the person, which nothing has yet.
        screen.onNodeWithText("有批注").performClick()
        screen.onNodeWithText("全部").performClick()
        waitFor("有划线的文章")
        waitFor("具身智能的一年")
        screen.onNodeWithText("具身智能的一年").performClick()
        waitFor("划线和批注")
        screen.onNodeWithText("第二段也值", substring = true).performSemanticsAction(SemanticsActions.OnLongClick)
        screen.onAllNodes(hasSetTextAction()).onLast().performTextInput("以后再看")
        shot("101-remark")
        screen.onNodeWithText("完成").performClick()
        waitFor("以后再看"); waitFor("批注")
        shot("101b-article-notes")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("我批注过的一句")
        waitFor("1处划线，1条批注")
        shot("103-notes")
        screen.onAllNodes(hasScrollToNodeAction()).onLast().performScrollToNode(hasText("查看划线"))
        screen.onNodeWithText("查看划线").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("近7天，4处划线")
        shot("102-marks")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("有划线的文章")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("收藏与分类").performClick()
        screen.onNode(hasScrollToNodeAction() and SemanticsMatcher.keyIsDefined(SemanticsProperties.VerticalScrollAxisRange))
            .performScrollToNode(hasText("主题"))
        screen.onNodeWithText("主题").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("4个")
        screen.onNodeWithText("近期新增").performClick()
        screen.onNodeWithText("近期新增").assertIsSelected()
        screen.onNodeWithText("具身智能", substring = false).performClick()
        waitFor("机器人进工厂")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("近期新增")
        screen.onNodeWithText("近期新增").assertIsSelected()
        screen.onNodeWithText("概览").performClick()
        shot("104-topics")
        screen.onNodeWithText("相近主题").performClick()
        waitFor("不是同一个")
        shot("105-alike")
        screen.onNodeWithText("合并").performClick()
        waitFor("暂无相近主题")
        screen.onNodeWithText("撤销").performClick()
        waitFor("不是同一个")
        screen.onNodeWithText("不是同一个").performClick()
        waitFor("暂无相近主题")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("相近主题", gone = true)
        screen.onNodeWithContentDescription("搜索").performClick()
        screen.onNode(hasSetTextAction()).performTextInput("具身")
        waitFor("具身智能")
        screen.onAllNodesWithText("具身智能").onLast().performClick()
        waitFor("机器人进工厂")
        waitFor("2篇")
        screen.onNodeWithContentDescription("更多操作").performClick()
        shot("106-topic")
        screen.onNodeWithText("分类：机构").performClick()
        screen.onNodeWithText("机器人进工厂").performClick()
        wait { texts().any { "第一段写了四件事" in it.text } }
        screen.onNodeWithContentDescription("更多操作").performClick()
        screen.onNodeWithText("标签").performScrollTo().performClick()
        screen.onNode(hasSetTextAction()).performTextInput("工厂")
        shot("107-tags")
        screen.onNodeWithText("完成").performClick()
        wait { "工厂" in connection.usedTags }
        // It is all there again after the window was made anew.
        screen.onNodeWithContentDescription("返回").performClick()
        screen.activityRule.scenario.recreate()
        waitFor("机器人进工厂")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("5个")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("复盘").performClick()
        screen.onNodeWithText("读书笔记").performScrollTo().performClick()
        waitFor("我批注过的一句")
        screen.onAllNodes(hasScrollToNodeAction()).onLast().performScrollToNode(hasText("不准确"))
        shot("107b-again")
        screen.onNodeWithText("不准确").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("划线最多的主题", gone = true)
        screen.onNodeWithText("我的").performClick()
        shot("108-mine")
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        screen.onNodeWithText("不会随手机备份", substring = true).performScrollTo()
        shot("108b-mine")
        screen.onNodeWithText("开源许可").performClick()
        screen.onNodeWithText("commonmark-java").performScrollTo().performClick()
        waitFor("Redistribution")
        shot("109-license")
    }

    /** An article as it lies in the library, of a category and a source that only a subscription or a service gives. */
    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainFold() = brainWalk("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainInner() = brainWalk("fold")

    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainPhone() = brainWalk("phone")

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainCover() = brainWalk("cover")

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainEmptyFold() = firstCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainEmptyInner() = firstCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainEmptyPhone() = firstCapture("phone")

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainEmptyCover() = firstCapture("cover")

    private fun captureThemePair(mode: String, key: String) {
            for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
                screen.runOnUiThread { app.appearance.look = theme }
                screen.waitForIdle()
                shot("$mode/${theme.name.lowercase()}/$key")
            }
        }

    private fun firstCapture(mode: String) {
        start()
        waitFor("开始收录")
        captureThemePair(mode, "empty")
        screen.onNodeWithText("开始收录").performClick()
        screen.onNodeWithText("新建随手记").performScrollTo().performClick()
        waitFor("存到书架")
        captureThemePair(mode, "write")
        screen.onNode(hasSetTextAction()).performTextInput("独立草稿")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        screen.onNodeWithText("新建随手记").performClick()
        waitFor("独立草稿")
        screen.onNodeWithText("存到书架").performClick()
        waitFor("存到书架", gone = true)
        waitFor("独立草稿")
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainReadingFold() = readingCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainReadingInner() = readingCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainReadingPhone() = readingCapture("phone")

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainReadingCover() = readingCapture("cover")

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainScaleFold() = scaleCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainScaleInner() = scaleCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainScalePhone() = scaleCapture("phone")

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainScaleCover() = scaleCapture("cover")

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainMineFold() = mineCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainMineInner() = mineCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainMinePhone() = mineCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainMineCover() = mineCapture("cover")
    @Test fun brainMaterialsReturnFromReader() {
        val place = Place().apply { tab = Place.Tab.SHELF }
        val request = Place.Over.Materials("test")
        val doc = ShelfItem.Key(ResourceKind.DOC, "entry")
        place.readMaterial(doc, request, "test")
        place.follow(ShelfItem.Key(ResourceKind.DOC, "other"))
        place.leave()
        assertEquals(doc, place.open)
        place.leave()
        assertNull(place.open)
        assertTrue((place.over as Place.Over.Materials).links === request.links)
    }

    @Test fun trackingShowsThePhoneReminderWords() {
        val prefs = app.getSharedPreferences(TrackingAlarm.STORE, 0)
        val store = Tracking(prefs)
        store.schedule(java.time.DayOfWeek.WEDNESDAY, java.time.LocalTime.of(7, 30))
        store.toggle(TrackingAlarm.ENABLED, true)
        start()
        waitFor("我的关注")
        screen.onNode(hasText("我的关注") and androidx.compose.ui.test.hasClickAction()).performScrollTo().performClick()
        waitFor("调整")
        screen.onNodeWithText("调整").performScrollTo().performClick()
        wait { screen.onAllNodesWithText("每日07:30提醒。").fetchSemanticsNodes().size == 1 }
        screen.onNodeWithText("每周").performScrollTo().performClick()
        wait { screen.onAllNodesWithText("每周三07:30提醒。").fetchSemanticsNodes().size == 1 }
        screen.runOnUiThread { prefs.edit().putString("time", "22:00").remove("nextReminder").apply() }
        wait { screen.onAllNodesWithText("检查时刻在免打扰时段内，提醒顺延。").fetchSemanticsNodes().size == 1 }
        waitFor("提醒尚未安排。")
        screen.onNodeWithText("手动").performScrollTo().performClick()
        wait { screen.onAllNodesWithText("手动检查期间不发送提醒。").fetchSemanticsNodes().size == 1 }
    }

    @Test fun brainLocalReminderIsOptInAndCancellable() {
        val prefs = app.getSharedPreferences(TrackingAlarm.STORE, 0)
        prefs.edit().putBoolean("notify", true).apply()
        assertTrue(TrackingAlarm.schedule(app))
        assertTrue(!prefs.contains("nextReminder"))
        shadowOf(app).grantPermissions(android.Manifest.permission.POST_NOTIFICATIONS)
        val store = Tracking(prefs)
        store.toggle(TrackingAlarm.ENABLED, true)
        assertTrue(TrackingAlarm.schedule(app))
        assertTrue(prefs.getLong("nextReminder", 0) > 0)
        store.set("frequency", "手动")
        assertTrue(TrackingAlarm.schedule(app))
        assertTrue(!prefs.contains("nextReminder"))
        store.set("frequency", "每日")
        assertTrue(TrackingAlarm.schedule(app))
        store.toggle(TrackingAlarm.ENABLED, false)
        assertTrue(TrackingAlarm.schedule(app))
        assertTrue(!prefs.contains("nextReminder"))
    }

    @Test fun brainLocalReminderDefersAndRejectsReplays() {
        shadowOf(app).grantPermissions(android.Manifest.permission.POST_NOTIFICATIONS)
        val store = app.getSharedPreferences(TrackingAlarm.STORE, 0)
        val settings = Tracking(store)
        settings.toggle(TrackingAlarm.ENABLED, true)
        settings.set("frequency", "每周")
        settings.schedule(java.time.DayOfWeek.MONDAY, java.time.LocalTime.of(21, 55))
        val monday = java.time.ZonedDateTime.parse("2026-12-28T21:55:00+08:00[Asia/Shanghai]")
        val next = monday.plusDays(1).withHour(7).withMinute(0)
        val alarms = TrackingAlarm()
        val manager = app.getSystemService(android.app.NotificationManager::class.java)
        assertTrue(TrackingAlarm.schedule(app, monday.minusMinutes(5)))
        alarms.deliver(app, monday.toEpochSecond(), monday.plusMinutes(10))
        assertEquals(next.toEpochSecond(), store.getLong("nextReminder", 0))
        assertTrue(manager.activeNotifications.isEmpty())
        alarms.deliver(app, next.toEpochSecond(), next)
        assertEquals(1, manager.activeNotifications.size)
        manager.cancelAll()
        alarms.deliver(app, next.toEpochSecond(), next.plusMinutes(1))
        assertTrue(manager.activeNotifications.isEmpty())
        assertEquals(monday.plusWeeks(1).toEpochSecond(), store.getLong("nextReminder", 0))
        settings.toggle(TrackingAlarm.ENABLED, false)
        TrackingAlarm.schedule(app)
    }

    @Test fun brainTrackingFromReviewDetailKeepsDraft() {
        val p = Place().apply { tab = Place.Tab.REVIEW; look(Side.Notes) }
        p.openTracking(TrackPage.FOLLOW)
        assertEquals(null, p.look)
        p.tracker!!.topic = "光互连"
        p.look(Side.Reports)
        p.openTracking(TrackPage.FOLLOW)
        assertEquals(null, p.look)
        assertEquals("光互连", p.tracker?.topic)
    }

    @Test fun brainTrackingStaysWithItsTab() {
        val before = Place().apply {
            tracker = Place.Tracker(TrackPage.CHECKS)
            tab = Place.Tab.MINE
            tracker = Place.Tracker(TrackPage.SETTINGS)
            tab = Place.Tab.REVIEW
            tracker = Place.Tracker(TrackPage.FOLLOW)
        }
        val after = Place().apply { restore(before.saved()) }
        assertEquals(TrackPage.FOLLOW, after.tracker?.page)
        after.tab = Place.Tab.MINE
        assertEquals(TrackPage.SETTINGS, after.tracker?.page)
        after.tab = Place.Tab.TODAY
        assertEquals(TrackPage.CHECKS, after.tracker?.page)
    }

    @Test fun brainTrackRestores() {
        val item = ShelfItem.Key(ResourceKind.DOC, "lead")
        val before = Place().apply { tracker = Place.Tracker(TrackPage.DISCOVER, item) }
        val page = Place().apply { restore(before.saved()) }.tracker!!
        assertEquals(TrackPage.DISCOVER, page.page)
        assertEquals(item, page.key)
    }

    @Test fun reviewOverviewKeepsItsParentWhenReturningFromNotesAndReports() {
        val place = Place().apply { tab = Place.Tab.REVIEW; look(Side.Overview); look(Side.Notes) }
        val restored = Place().apply { restore(place.saved()) }
        assertEquals(Side.Notes, restored.look)
        restored.turn(Side.Reports)
        restored.endLook()
        assertEquals(Side.Overview, restored.look)
        restored.endLook()
        assertNull(restored.look)
        assertEquals(Place.Tab.REVIEW, restored.tab)
    }

    @Test fun mineSeparatesSettingsFromLibraryManagement() {
        start()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("我的")).performClick()
        waitFor("订阅管理")
        screen.onAllNodesWithText("阅读与外观").assertCountEquals(0)
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        waitFor("阅读与外观")
        screen.onNodeWithText("助手与模型").assertExists()
        screen.onNodeWithText("联网与花费").assertExists()
        screen.onNodeWithText("开源许可").assertExists()
        screen.onAllNodesWithText("订阅管理").assertCountEquals(0)
        screen.onNodeWithText("‹ 我的").performClick()
        waitFor("清理没有用到的文件")
    }

    @Test fun brainMineRestores() {
        val before = Place().apply {
            tab = Place.Tab.MINE
            mineDetail = Place.MineDetail.JOBS
            mineScroll.dispatchRawDelta(204f)
            minePositions.getValue(Place.MineDetail.SETTINGS).dispatchRawDelta(102f)
            jobRows.requestScrollToItem(3, 15)
        }
        val after = Place().apply { restore(before.saved()) }
        assertEquals(Place.MineDetail.JOBS, after.mineDetail)
        assertEquals(204, after.mineScroll.value)
        assertEquals(102, after.minePositions.getValue(Place.MineDetail.SETTINGS).value)
        assertEquals(3, after.jobRows.firstVisibleItemIndex)
        assertEquals(15, after.jobRows.firstVisibleItemScrollOffset)
        after.choose(Place.Tab.MINE)
        assertNull(after.mineDetail)
    }

    private fun mineCapture(mode: String) {
        start()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("我的")).performClick()
        waitFor("订阅管理")
        for ((label, key, content) in listOf(
            Triple("整理任务", "tasks-empty", "还没有整理任务"),
            Triple("资料库同步", "sync-empty", "还未连接"),
            Triple("我的 Mac", "mac", "扫码连接 Mac"),
            Triple("全部设置", "progress", "篇有笔记")
        )) {
            screen.onNodeWithText(label).performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
            waitFor(content)
            screen.onAllNodesWithText("Spark").assertCountEquals(1)
            screen.onNodeWithTag("main-dock").assertExists()
            captureThemePair(mode, key)
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            waitFor("订阅管理")
        }
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        waitFor("资料库同步")
        screen.onNodeWithText("资料库同步").performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        waitFor("本机资料库与")
        assertTrue(!app.session.librarySync.value!!.state.value.isOn)
        captureThemePair(mode, "sync")
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainJoinFold() = joinCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainJoinInner() = joinCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainJoinPhone() = joinCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainJoinCover() = joinCapture("cover")

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainEditionFold() = editionCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainEditionInner() = editionCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainEditionPhone() = editionCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainEditionCover() = editionCapture("cover")

    private fun editionCapture(mode: String) {
        fun click(name: String) = screen.onAllNodesWithText(name)[0].performSemanticsAction(SemanticsActions.OnClick)
        val now = System.currentTimeMillis() / 1000
        lay("a25", "上届报告", "会议", "2025 OCP Summit", now - 365*86400, number = 1)
        lay("a26", "本届报告", "会议", "2026 OCP Summit", now, number = 1)
        lay("b26", "本届讨论", "会议", "2026 OCP Summit", now - 100, number = 2)
        lay("other", "另一场年会", "会议", "2024 Ascent", now - 500, number = 1)
        start()
        var ready = false
        screen.runOnUiThread { app.session.work {
            app.session.research!!.create("供电与散热", "security")
            app.session.research!!.create("算力瓶颈", "security")
            ready = true
        } }
        wait { ready }
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("书架")).performClick()
        waitFor("收藏与分类")
        click("会议")
        waitFor("3场会议")
        click("OCP Summit 2026")
        waitFor("2026年")
        if (mode == "fold") {
            waitFor("2025年")
            screen.onNodeWithContentDescription("收起右栏").performClick()
            waitFor("2025年", gone = true)
        }
        click("2026年")
        waitFor("2025年")
        screen.onNodeWithText("2024年").assertDoesNotExist()
        captureThemePair(mode, "editions")
        click("2025年")
        if (mode != "fold") {
            waitFor("2026年", gone = true)
            click("2025年")
        } else waitFor("2025年")
        click("2026年")
        waitFor("选材")
        click("选材")
        waitFor("供电与散热")
        click("供电与散热")
        waitFor("搜索本场资料")
        waitFor("本届资料 · 2篇")
        screen.onNodeWithText("上届报告").assertDoesNotExist()
        click("本届报告")
        waitFor("已选1")
        captureThemePair(mode, "meetPick")
        click("2025年")
        waitFor("上届报告")
        click("上届报告")
        waitFor("已选2")
        click("切换主题")
        click("算力瓶颈")
        waitFor("已选2")
        click("已选2")
        click("确认保存")
        waitFor("补充材料")
        waitFor("本届报告")
        waitFor("上届报告")
        click("补充材料")
        waitFor("已选0")
        screen.onNodeWithText("确认保存").assertDoesNotExist()
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainResumeFold() = resumeCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainResumeInner() = resumeCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainResumePhone() = resumeCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainResumeCover() = resumeCapture("cover")

    private fun resumeCapture(mode: String) {
        val text = (1..90).joinToString("\n\n") { "观察记录第${it}段。比较排队和验收的时间，以统一口径记录实验周期。" }
        lay("reading", "被打断的阅读", "剪藏", "界面观察", System.currentTimeMillis() / 1000, text)
        start()
        val connection = app.session.openLibrary()!!
        var ready = false
        screen.runOnUiThread { app.session.work {
            val page = connection.page(ShelfItem.Key(ResourceKind.DOC, "reading"))!!
            page.open()
            page.keepPlace(page.state.value.section, 32)
            ready = true
        } }
        wait { ready }
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        screen.onNode(tab and hasText("书架")).performClick()
        waitFor("收藏与分类")
        screen.onNode(tab and hasText("今天")).performClick()
        waitFor("继续阅读")
        screen.onAllNodesWithText("被打断的阅读")[0].performSemanticsAction(SemanticsActions.OnClick)
        screen.waitForIdle()
        wait { texts().any { "观察记录第34段" in it.text } }
        captureThemePair(mode, "resume")
        screen.onRoot().performTouchInput { swipeUp(startY = height * 0.7f, endY = height * 0.45f) }
        screen.waitForIdle()
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("继续阅读")
        val key = ShelfItem.Key(ResourceKind.DOC, "reading")
        val anchor = connection.store.record(key).places.values.first().paragraph
        assertTrue(anchor > 32)
        screen.onAllNodesWithText("被打断的阅读")[0].performSemanticsAction(SemanticsActions.OnClick)
        screen.waitForIdle()
        shot("resume-second-$mode")
        wait { texts().any { "观察记录第${anchor + 1}段" in it.text } }
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainProofFold() = proofCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainProofInner() = proofCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainProofPhone() = proofCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainProofCover() = proofCapture("cover")

    private fun proofCapture(mode: String) {
        val statement = "并行计算可以缩短整个交付周期"
        val paragraphs = listOf("计算用时从三小时缩短至两小时。", "排队和验收仍然需要一天。")
        paragraphs.forEachIndexed { i, text ->
            lay("source$i", "实验记录 ${i + 1}", "剪藏", "测量组", System.currentTimeMillis() / 1000, text)
        }
        start()
        val study = app.session.research!!
        var ready = false
        screen.runOnUiThread { app.session.work {
            val id = study.create("交付周期与并行计算", "security").id!!
            val file = study.file(id)
            file.load()
            assertNull(file.addJudgement(statement, java.time.LocalDate.now()))
            paragraphs.forEachIndexed { i, text ->
                val page = app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, "source$i"))!!
                page.open()
                val source = study.source(page, id)!!
                assertNull(file.addEvidence(source, dev.sparkcloud.spark2.core.ReadingSection.BODY, listOf(text), text,
                    file.state.value.judgements.single(), if (i == 0) "supports" else "opposes"))
            }
            ready = true
        } }
        wait { ready }
        fun press(label: String) {
            wait { screen.onAllNodesWithText(label).fetchSemanticsNodes().isNotEmpty() }
            screen.onAllNodesWithText(label).onLast().performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        }
        fun back() {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("复盘")).performClick()
        press("复核判断")
        waitFor("仍然成立")
        captureThemePair(mode, "judge")
        screen.onNodeWithText("有待验证").performClick()
        waitFor("本次选择 · 有待验证")
        captureThemePair(mode, "verdict")
        press(statement)
        press("逐条核对")
        waitFor("1 / 2")
        press("下一条")
        waitFor("2 / 2")
        captureThemePair(mode, "proofs")
        press("上一条")
        waitFor("1 / 2")
        press("复核")
        waitFor("保留原判断")
        press("保留原判断")
        waitFor("确认保留")
        captureThemePair(mode, "keepB")
        back()
        press("安排复核")
        press("一周后")
        captureThemePair(mode, "deferB")
        press("确认暂缓")
        waitFor("何时再检查", gone = true)
        val file = study.file(study.state.value.projects!!.single().id)
        val deferred = file.state.value.judgements.single()
        assertEquals(java.time.LocalDate.now().plusDays(7).toString(), deferred.text("nextReview"))
        assertEquals("调整复核日期", deferred.text("reason"))
        press("复核")
        press("保留原判断")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("暂时保留的理由")).performTextInput("尚需独立复测")
        press("确认保留")
        waitFor("保留理由已记入研究日记")
        assertEquals(deferred, file.state.value.judgements.single())
        assertTrue(file.state.value.diary.any { it.text("reason").contains("尚需独立复测") })
        back()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("今天")).performClick()
        waitFor("已暂缓")
        captureThemePair(mode, "delayed")
        press("改期")
        waitFor("确认暂缓")
        back()
        waitFor("已暂缓")
        assertEquals(deferred, file.state.value.judgements.single())
        press("改期")
        press("收到新证据时")
        press("确认暂缓")
        waitFor("等待新证据")
        waitFor("何时再检查", gone = true)
        assertEquals("", file.state.value.judgements.single().text("nextReview"))
        val prefs = app.getSharedPreferences(TrackingAlarm.STORE, 0)
        val key = "wait/${file.id}/${deferred.id}"
        val latest = file.state.value.proofs("thesis", deferred.id).maxOf { it.link.seq }
        assertEquals(latest, prefs.getInt(key, -1))
        prefs.edit().putInt(key, 0).apply()
        waitFor("有新证据")
        press("改期")
        press("确认暂缓")
        waitFor("等待新证据")
        assertEquals(latest, prefs.getInt(key, -1))
        wait { screen.onAllNodes(hasText("我的关注") and androidx.compose.ui.test.hasClickAction()).fetchSemanticsNodes().isNotEmpty() }
        screen.onNode(hasText("我的关注") and androidx.compose.ui.test.hasClickAction()).performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        press("暂停跟踪")
        waitFor("恢复跟踪")
        back()
        waitFor("等待新证据 · 跟踪已暂停")
        captureThemePair(mode, "pausedB")
        press("恢复跟踪")
        waitFor("跟踪已暂停", gone = true)
        press("改期")
        press("一周后")
        back()
        waitFor("等待新证据")
        press("现在复核")
        press("复核")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("判断")).performTextReplacement("并行计算缩短计算阶段")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("理由")).performTextInput("增加验收数据")
        press("核对新版本")
        press("保存新版本")
        waitFor("版本记录")
        back()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("今天")).performClick()
        waitFor("查看复核结果")
        captureThemePair(mode, "reviewedB")
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainTrackFold() = trackCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainTrackInner() = trackCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainTrackPhone() = trackCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainTrackCover() = trackCapture("cover")

    private fun trackCapture(mode: String) {
        follow()
        lay("latency", "并行计算的耗时", "剪藏", "测量组", System.currentTimeMillis() / 1000, "仅记录计算耗时，尚未考虑验收。")
        start()
        fun press(label: String) {
            wait { screen.onAllNodesWithText(label).fetchSemanticsNodes().isNotEmpty() }
            screen.onAllNodesWithText(label).onLast().performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        }
        fun back() {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        waitFor("检查未完成")
        captureThemePair(mode, "partial")
        press("补查来源")
        waitFor("重试未查来源")
        captureThemePair(mode, "checks")
        back()
        val study = app.session.research!!
        var ready = false
        screen.runOnUiThread { app.session.work {
            val id = study.create("并行计算的交付周期", "security").id!!
            val file = study.file(id)
            file.load()
            assertNull(file.addTask("每次实验需要多少 GPU 小时？", java.time.LocalDate.now()))
            study.load()
            ready = true
        } }
        wait { ready }
        waitFor("到期未决")
        captureThemePair(mode, "due")
        press("查看待核项")
        waitFor("继续查证")
        captureThemePair(mode, "upcoming")
        back()
        wait { screen.onAllNodes(hasText("我的关注") and androidx.compose.ui.test.hasClickAction()).fetchSemanticsNodes().isNotEmpty() }
        screen.onNode(hasText("我的关注") and androidx.compose.ui.test.hasClickAction()).performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        waitFor("关注对象")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("新增关注对象")).performTextInput("并行计算")
        press("添加")
        waitFor("并行计算")
        captureThemePair(mode, "following")
        press("调整")
        waitFor("检查频率")
        captureThemePair(mode, "settingsBrain")
        back()
        back()
        press("新线索")
        waitFor("少看此类")
        captureThemePair(mode, "discovery")
        press("少看此类")
        waitFor("新线索", gone = true)
        waitFor("到期未决")
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainQuietFold() = quietCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainQuietInner() = quietCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainQuietPhone() = quietCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainQuietCover() = quietCapture("cover")

    private fun quietCapture(mode: String) {
        follow()
        val now = System.currentTimeMillis() / 1000
        File(app.filesDir, "Library/Feeds").listFiles()!!.filter { it.extension == "json" }.forEach { file ->
            val feed = org.json.JSONObject(file.readText())
            feed.remove("failure")
            file.writeText(feed.put("checked", now).put("attempted", now).toString())
        }
        start()
        waitFor("已检查的来源暂无新内容")
        captureThemePair(mode, "quiet")
    }

    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainTrackingSaysWhatArrived() {
        follow()
        val now = System.currentTimeMillis() / 1000
        val feeds = File(app.filesDir, "Library/Feeds").listFiles()!!.filter { it.extension == "json" }
        feeds.forEach { file ->
            val feed = org.json.JSONObject(file.readText())
            feed.remove("failure")
            file.writeText(feed.put("checked", now).put("attempted", now).put("arrived", now).toString())
        }
        start()
        waitFor("个来源有新内容")
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xhdpi")
    fun brainInquiryDraftScope() {
        val place = Place()
        val initial = place.inquiry("a")
        initial.editing = true
        initial.draft = "范围"
        initial.back()
        val first = place.inquiry("a", "1")
        assertEquals("范围", first.draft)
        first.editing = true
        val second = place.inquiry("a", "2")
        assertTrue(second.editing)
        second.draft = null
        second.back()
        assertTrue(!first.editing)
        assertNull(first.draft)
        first.question = "问题"
        first.scope = "旧来源"
        first.ask()
        assertEquals("", first.filter)
        first.followUp()
        first.clarify = true
        first.question = "追问"
        first.back()
        assertEquals("问题", place.inquiry("a", "1").question)
        assertEquals("", first.filter)
        first.followUp()
        assertEquals("追问", first.question)
        first.ask()
        first.followUp()
        assertEquals("", first.question)
        assertEquals("", place.inquiry("a", "2").question)
        assertNull(place.inquiry("b", "1").draft)
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xhdpi")
    fun brainChartKeepsZeroAndTinyPartsVisible() {
        val values = androidx.compose.runtime.mutableStateOf(listOf("0", "4", "3.9", "5.7"))
        screen.runOnUiThread {
            screen.activity.setContent {
                Themed(colors(Palette.CLOUD, false)) {
                    val density = androidx.compose.ui.platform.LocalDensity
                    val enlarged = androidx.compose.ui.unit.Density(density.current.density, 1.6f)
                    androidx.compose.runtime.CompositionLocalProvider(density provides enlarged) {
                        CycleChart(requireNotNull(dev.sparkcloud.spark2.core.CycleComparison.from(values.value)))
                    }
                }
            }
        }
        waitFor("计算0小时")
        screen.onNodeWithText("计算0小时 · 其他4小时").assertIsDisplayed()
        screen.runOnUiThread { values.value = listOf("0.001", "20", "9.25", "0") }
        waitFor("计算0.001小时")
        screen.onNodeWithText("计算9.25小时 · 其他0小时").assertIsDisplayed()
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainEvidenceFold() = evidenceCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainEvidenceInner() = evidenceCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainEvidencePhone() = evidenceCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainEvidenceCover() = evidenceCapture("cover")

    private fun evidenceCapture(mode: String) {
        val titles = listOf("独立复测记录", "首次实验记录", "实验报道", "背景材料")
        val excerpts = listOf("验收和排队抵消了计算提速。", "单次计算从六小时减到四小时。", "报道转述了复测结果。", "不同实验的计时边界不同。")
        titles.forEachIndexed { i, title ->
            lay("study$i", title, if (i < 2) "论文" else "剪藏", "样例研究组", System.currentTimeMillis() / 1000,
                excerpts[i] + "\n\n" + long)
        }
        start()
        val study = app.session.research!!
        var ready = false
        screen.runOnUiThread { app.session.work {
            val id = study.create("交付周期与并行计算", "security").id!!
            val file = study.file(id)
            file.load()
            val day = file.state.value.reviewDay()
            assertNull(file.addJudgement("并行计算可以缩短交付周期", day))
            assertNull(file.review(file.state.value.judgements.single(), "challenged", day, "原方案 · 计算 6.0 小时 · 其他 4.0 小时\n调整后 · 计算 3.9 小时 · 其他 5.7 小时\n测量范围 · 同组任务从提交到验收\n只计单次运行时间，不能推断整轮交付时间。"))
            for (i in titles.indices.reversed()) {
                val page = app.session.openLibrary()!!.page(ShelfItem.Key(ResourceKind.DOC, "study$i"))!!
                page.open()
                assertNull(file.addEvidence(study.source(page, id)!!, dev.sparkcloud.spark2.core.ReadingSection.BODY,
                    listOf(excerpts[i]), excerpts[i], file.state.value.judgements.single(), listOf("opposes", "supports", "context", "context")[i]))
            }
            ready = true
        } }
        wait { ready }
        fun press(label: String) {
            wait { screen.onAllNodesWithText(label).fetchSemanticsNodes().isNotEmpty() }
            screen.onAllNodesWithText(label).onLast().performSemanticsAction(SemanticsActions.OnClick)
        }
        fun back() {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        waitFor("变化详情")
        press("变化详情")
        waitFor(excerpts.first())
        screen.onNodeWithTag("cycle-chart").assertIsDisplayed()
        waitFor("合计9.6小时")
        captureThemePair(mode, "change")
        press(excerpts.first())
        waitFor("关联")
        for ((i, key) in listOf("sourceB", "oldPaper", "retell", "contextB").withIndex()) {
            if (i > 0) {
                if (mode != "fold") press("关联")
                press(titles[i])
            }
            waitFor(excerpts[i])
            captureThemePair(mode, key)
        }
        back()
        press("研究")
        waitFor("深度澄清")
        captureThemePair(mode, "researchB")
        press("编辑")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("研究框架")).performTextReplacement("比较计算和验收时间")
        press("保存框架")
        waitFor("比较计算和验收时间")
        press("深度澄清")
        press("思辨模式")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("查证问题")).performTextInput("验收")
        press("查阅本机材料")
        waitFor("先澄清")
        captureThemePair(mode, "clarifyB")
        if (mode == "fold") {
            screen.onNodeWithContentDescription("全库搜索").performClick()
            screen.waitForIdle()
            back()
            waitFor("先澄清")
            screen.onNodeWithContentDescription("新建或收录").performClick()
            screen.waitForIdle()
            back()
            waitFor("先澄清")
        }
        val dockTab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        screen.onNode(dockTab and hasText("我的")).performClick()
        waitFor("订阅管理")
        screen.onNode(dockTab and hasText("今天")).performClick()
        waitFor("先澄清")
        press("全部材料")
        waitFor("反方提问")
        captureThemePair(mode, "debateB")
        press("只看反证")
        waitFor("核对原段")
        waitFor(excerpts.first())
        captureThemePair(mode, "answerB")
        press("继续追问")
        waitFor("返回上轮查证")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("查证问题")).performTextInput("第二轮问题")
        back()
        waitFor(excerpts.first())
        press("继续追问")
        waitFor("第二轮问题")
        press("查阅本机材料")
        press("全部材料")
        press("全部对照")
        waitFor("查证结果")
        back()
        back()
        back()
        waitFor("返回上轮查证")
        back()
        waitFor(excerpts.first())
        press("核对原段")
        waitFor("关联")
        back()
        waitFor("查证结果")
        press("材料")
        waitFor("从书架选材")
        captureThemePair(mode, "materialsB")
        press("报告")
        waitFor("这个项目还没有生成研究报告")
        back()
        back()
        waitFor("已阅 · 仍待复核")
        captureThemePair(mode, "seenB")
    }

    @Test @Config(qualifiers = "zh-rCN-w810dp-h760dp-xhdpi")
    fun brainRevokedFold() = revokedCapture("fold")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainRevokedInner() = revokedCapture("fold")
    @Test @Config(qualifiers = "zh-rCN-w390dp-h844dp-xhdpi")
    fun brainRevokedPhone() = revokedCapture("phone")
    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun brainRevokedCover() = revokedCapture("cover")

    private fun revokedCapture(mode: String) {
        val service = (app as TrialApp).service
        service.hasResearch = true
        start()
        pair()
        click("今天")
        waitFor("变化详情")
        screen.onNodeWithText("变化详情").performSemanticsAction(SemanticsActions.OnClick)
        fun press(name: String) {
            waitFor(name)
            screen.onAllNodesWithText(name)[0].performSemanticsAction(SemanticsActions.OnClick)
        }
        press("报告")
        waitFor("两家客户启动了新一轮认证")
        captureThemePair(mode, "reportB")
        press("洞见")
        waitFor("份额增长不等于完成认证")
        captureThemePair(mode, "insightB")
        press("全文")
        waitFor("交叉检查供货名单")
        captureThemePair(mode, "fullB")
        waitFor("报告引用关系待核对")
        screen.onNode(hasScrollToNodeAction() and androidx.compose.ui.test.hasAnyDescendant(
            hasText("报告引用关系待核对", substring = true))).performScrollToNode(hasText("主要客户把两家供应商", substring = true))
        screen.onAllNodesWithText("主要客户把两家供应商", substring = true)[0].performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
        waitFor("原文")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("全文")
        waitFor("主要客户把两家供应商")
        press("变化详情")
        waitFor("主要客户把两家供应商")
        screen.onAllNodesWithText("主要客户把两家供应商", substring = true)[0].performSemanticsAction(SemanticsActions.OnClick)
        waitFor("关联")
        waitFor("主要客户把两家供应商")
        val file = app.session.research!!.file("p1")
        val prior = file.state.value.materials.first { it.id == "m1" }
        service.revokeTestMaterial()
        screen.runOnUiThread { app.session.work { file.load() } }
        wait { file.state.value.materials.none { it.readable } }
        waitFor("访问已变更")
        waitFor("主要客户把两家供应商", gone = true)
        waitFor("不得显示的旧摘录", gone = true)
        val judgement = file.state.value.judgements.first { it.id == "t1" }
        assertTrue(!file.mayReview(judgement))
        var checked = false
        screen.runOnUiThread { app.session.work {
            assertNull(file.text(prior.id).text)
            assertTrue(file.review(judgement, "pending", null, "撤权后禁止保存") != null)
            checked = true
        } }
        wait { checked }
        captureThemePair(mode, "revoked")
    }

    private fun joinCapture(mode: String) {
        fun back() {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        fun tab(name: String) = screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText(name)).performClick()
        fun lookup() {
            waitFor("RSS 地址")
            screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("网址")).performTextInput("https://audio.example.org/feed")
            screen.onNodeWithText("查找").performClick()
            waitFor("最近的内容")
        }
        start()
        val host = app.session.openLibrary()!!
        val subs = app.session.subscriptions!!
        var id = ""
        screen.runOnUiThread { app.session.work {
            host.collect(Clip("其他单集", "https://audio.example.org/a", podcast = "实验组"))
            id = host.collect(Clip("独立收录的访谈", "https://audio.example.org/b", podcast = "试验手记", studyPlaylist = true))
            host.set(ReadingFlag.STARRED, true, ShelfItem.Key(ResourceKind.DOC, id))
        } }
        wait { id.isNotBlank() }
        tab("我的")
        screen.onNodeWithText("订阅管理").performScrollTo().performClick()
        screen.onNodeWithContentDescription("添加订阅").performClick()
        lookup()
        waitFor("确认新订阅")
        captureThemePair(mode, "subPreview")
        back()
        assertTrue(subs.state.value.feeds.isEmpty())
        back()
        tab("书架")
        waitFor("收藏与分类")
        screen.onAllNodesWithText("播客")[0].performSemanticsAction(SemanticsActions.OnClick)
        waitFor("2档节目")
        screen.onNodeWithText("全部收录").performClick()
        screen.onNodeWithText("零星学习").performClick()
        waitFor("1期单集")
        waitFor("独立收录的访谈")
        screen.onNodeWithText("其他单集").assertDoesNotExist()
        captureThemePair(mode, "singlePlaylist")
        screen.onNodeWithText("独立收录的访谈").performClick()
        waitFor("订阅节目")
        screen.onNodeWithText("订阅节目").performClick()
        val address = screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("网址"))
        address.performTextInput("https://audio.example.org/other")
        screen.onNodeWithText("查找").performClick()
        waitFor("与当前节目不一致")
        screen.onNodeWithText("确认订阅").assertDoesNotExist()
        address.performTextReplacement("")
        lookup()
        captureThemePair(mode, "oneJoin")
        screen.onNodeWithText("确认订阅").performScrollTo().performClick()
        waitFor("管理订阅")
        waitFor("最近的内容", gone = true)
        screen.onNodeWithText("查看节目").performClick()
        waitFor("搜索节目内容")
        waitFor("已订阅")
        captureThemePair(mode, "oneJoined")
        screen.onNodeWithText("管理订阅").performClick()
        waitFor("暂停订阅")
        back()
        // What a subscription brings stands in the library at once.
        fun title(number: Int) = kotlinx.coroutines.runBlocking { host.known("https://audio.example.org/$number") }?.title
        assertEquals("复测记录第1期", title(1))
        (app as TrialApp).feedRound = 2
        screen.onNodeWithContentDescription("刷新全部").performClick()
        wait { title(2) == "复测记录第2期" && subs.state.value.progress == null }
        waitFor("待选", gone = true)
        captureThemePair(mode, "subChecked")
        screen.onNodeWithContentDescription("「试验手记」的设置").performClick()
        screen.onNodeWithText("退订").performScrollTo().performClick()
        waitFor("已经收到的文章")
        screen.onNodeWithText("确认退订").performClick()
        wait { subs.state.value.feeds.isEmpty() }
        // Removal completes before Compose replaces the settings panel's back handler.
        waitFor("订阅管理")
        screen.waitForIdle()
        back()
        waitFor("订阅节目")
        waitFor("独立收录的访谈")
        assertTrue(host.store.record(ShelfItem.Key(ResourceKind.DOC, id)).starred?.value == true)
        captureThemePair(mode, "subRetained")
        screen.onNodeWithText("订阅节目").performScrollTo().performClick()
        lookup()
        screen.onNodeWithText("确认订阅").performScrollTo().performClick()
        waitFor("管理订阅")
        waitFor("最近的内容", gone = true)
        assertTrue(subs.candidates(subs.state.value.feeds.single()).isEmpty())
        assertEquals("复测记录第1期" to "复测记录第2期", title(1) to title(2))
        assertEquals(id, kotlinx.coroutines.runBlocking { host.known("https://audio.example.org/b") }?.id)
        back()
        waitFor("1期单集")
    }

    private fun scaleCapture(mode: String) {
        val now = System.currentTimeMillis() / 1000
        for (i in 1..208) lay("episode$i", "第 $i 次测试的记录", "播客", "研究现场第${i}组", now - i)
        for (i in 1..1920) lay("paper$i", "并行实验的计时边界 · 样本 $i", "论文", "第${i % 12}研究室", now - 500 - i)
        start()
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("书架")).performClick()
        waitFor("收藏与分类")
        screen.onAllNodesWithText("播客")[0].performSemanticsAction(SemanticsActions.OnClick)
        waitFor("研究现场第1组")
        waitFor("208档节目")
        captureThemePair(mode, "podcastScale")
        screen.onNode(hasSetTextAction()).performTextInput("第208组")
        waitFor("1档节目")
        waitFor("第 208 次测试的记录")
        screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
        waitFor("收藏与分类")
        screen.onAllNodesWithText("论文")[0].performSemanticsAction(SemanticsActions.OnClick)
        waitFor("并行实验的计时边界 · 样本 1")
        waitFor("1920篇")
        captureThemePair(mode, "paperScale")
    }

    @Test fun brainPodcastScopeRestores() {
        val before = Place().apply {
            tab = Place.Tab.SHELF
            part = dev.sparkcloud.spark2.core.ShelfFilter(category = "播客")
            picks["media.播客.mode"] = "talk"
            picks["media.播客.query"] = "实验"
            picks["media.播客.filter"] = "单集收录"
            picks["media.播客.topic"] = "工程开发"
            over = Place.Over.PodcastScope(listOf("单集收录"), mapOf("单集收录" to "999 期"), "工程开发")
        }
        val after = Place().apply { restore(before.saved()) }
        assertEquals(before.picks.toMap(), after.picks.toMap())
        assertTrue((after.over as Place.Over.PodcastScope).counts.isEmpty())
    }

    private fun readingCapture(mode: String) {
        val title = "智能体权限的设计方法"
        val now = System.currentTimeMillis() / 1000
        lay("spoken", title, "播客", "实验节目", now, made + "\n\n" + both)
        lay("prior", "往期讨论", "播客", "实验节目", now - 100, "往期内容")
        start()
        val study = app.session.research!!
        var projectId: String? = null
        screen.runOnUiThread { app.session.work {
            val id = requireNotNull(study.create("海边阅读", "security").id)
            val file = study.file(id)
            file.load()
            assertNull(file.addJudgement("段落提到了书", java.time.LocalDate.now()))
            projectId = id
        } }
        wait { projectId != null }
        waitFor(title)
        screen.onAllNodesWithText(title)[0].performClick()
        waitFor("展开")
        waitFor("对照")
        screen.onNodeWithText("小结").performClick()
        wait { texts().any { "第12点" in it.text } }
        if (mode == "fold") {
            assertEquals(1, screen.onAllNodesWithText("Spark").fetchSemanticsNodes().size)
            waitFor("正读")
        }
        captureThemePair(mode, "summary")
        screen.onNodeWithText("整理稿").performClick()
        if (mode != "fold") screen.onNodeWithText("章节目录").performClick()
        else screen.onNodeWithText("章节").performClick()
        waitFor("第 3 章")
        captureThemePair(mode, "chapters")
        screen.onNodeWithText("第 3 章").performClick()
        wait { texts().any { "这是第 3 章" in it.text } }
        val readerTab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        val before = screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot
        screen.onNode(readerTab and hasText("我的")).performClick()
        waitFor("订阅管理")
        screen.onNode(readerTab and hasText("今天")).performClick()
        wait { texts().any { "这是第 3 章" in it.text } }
        assertEquals(before, screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot)
        screen.onNodeWithText("小结").performClick()
        wait { texts().any { "第12点" in it.text } }
        screen.onNodeWithText("整理稿").performClick()
        wait { texts().any { "这是第 3 章" in it.text } }
        val paragraph = texts().first { "这是第 3 章" in it.text }
        select(paragraph, 0, 8, 0)
        waitFor("撤销")
        screen.onNodeWithText("笔记").performClick()
        waitFor("读后感")
        screen.mainClock.advanceTimeBy(6000)
        waitFor("撤销", gone = true)
        captureThemePair(mode, "annotations")
        screen.onAllNodesWithText("章节").onLast().performClick()
        screen.onNodeWithText("Reading at the sea").performScrollTo().performClick()
        wait { texts().any { "first paragraph" in it.text } && texts().any { "第一段讲海" in it.text } }
        waitFor("查看原话")
        captureThemePair(mode, "bilingual")
        screen.onNodeWithText("中文").performClick()
        wait { texts().none { "first paragraph" in it.text } && texts().any { "第一段讲海" in it.text } }
        screen.onNodeWithText("查看原话").performClick()
        waitFor("回到对应段落")
        captureThemePair(mode, "original")
        screen.onAllNodesWithText("引用到复盘").onLast().performClick()
        waitFor("选择研究主题")
        captureThemePair(mode, "cite")
        screen.onNodeWithText("选择研究主题").performClick()
        waitFor("这篇文章现在的全文会存进项目。")
        val file = study.file(requireNotNull(projectId))
        val thesis = file.state.value.judgements.single().id
        assertTrue(file.state.value.proofs("thesis", thesis).isEmpty())
        screen.onNodeWithText("加入").performScrollTo().performClick()
        waitFor("加入研究", gone = true)
        var excerpt: String? = null
        screen.runOnUiThread { app.session.work {
            file.load()
            val proof = file.state.value.proofs("thesis", thesis).single()
            excerpt = file.quote(proof).orEmpty()
        } }
        wait { excerpt != null }
        assertTrue(excerpt.orEmpty(), "第一段讲海" in excerpt.orEmpty())
        waitFor("查看原话")
    }

    private fun brainWalk(mode: String) {
        follow()
        val feed = File(app.filesDir, "Library/Feeds/C.json")
        val pending = org.json.JSONArray()
        for ((i, title) in listOf("观察实验耗时", "重做一次实验").withIndex()) {
            pending.put(org.json.JSONObject().put("title", title).put("key", "queue$i")
                .put("text", "记录样例，等待时间与计算时间分别记录。".repeat(6)))
        }
        feed.writeText(org.json.JSONObject(feed.readText()).put("group", "工程开发").put("pending", pending).toString())
        val now = System.currentTimeMillis() / 1000
        val examples = listOf(
            Triple("剪藏", "计算与等待，为什么要分开计时？", "实验观察"),
            Triple("论文", "并行实验的真实耗时：从提交到验收", "研究室"),
            Triple("随手记", "把等待时间也算进去", ""),
            Triple("播客", "怎样衡量一轮试验的成本", "show.example.net"),
            Triple("会议", "并行调度的测量边界", "2026 OCP Summit"),
            Triple("信息", "小规模复测中的差异", "news.example.com"),
            Triple("简报", "本周实验记录", "本机"),
            Triple("播客", "从一次长期观察说起", "show.example.net"),
            Triple("会议", "重复观测与数据偏移", "2026 OCP Summit"),
            Triple("信息", "并行与调度", "news.example.com"))
        examples.forEachIndexed { i, (category, title, source) ->
            lay("sample$i", title, category, source, now - i * 600, "测量需要统一口径。**GPU 成本**也要单列。\n\n> 原话保留常规字重。\n\n把排队和验收时间算在内，比较完整的实验周期。\n\n" + long)
        }
        lay("year2023", "往年实验的等待时间", "剪藏", "往年实验室", 1687000000L, "记录了排队和验收的时间。")
        val single = File(app.filesDir, "Library/Documents/sample3/entry.json")
        single.writeText(org.json.JSONObject(single.readText()).put("singleEpisode", true).put("summary", "单集摘要：比较排队与实际运行时间。").toString())
        // The queue stays for what could not be put away.
        app.session.subscriptions!!.requireSelection()
        start()
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        fun goto(name: String) {
            screen.onNode(tab and hasText(name)).performClick()
            screen.waitForIdle()
            assertSingleSparkBrand()
        }
        fun capture(key: String) {
            captureThemePair(mode, key)
            if (key in listOf("today", "shelf", "review", "mine")) {
                val line = screen.onNodeWithTag("brain-first-line").fetchSemanticsNode().boundsInRoot
                val header = screen.onNodeWithTag("brain-header").fetchSemanticsNode().boundsInRoot
                assertEquals("$mode $key left", header.left, line.left, 1f)
                assertEquals("$mode $key top", if (mode == "fold") header.bottom else header.top, line.top, 1f)
                if (key == "mine") {
                    val stats = screen.onNodeWithTag("brain-stats").fetchSemanticsNode().boundsInRoot
                    val group = screen.onNodeWithTag("brain-group-内容").fetchSemanticsNode().boundsInRoot
                    assertEquals(line.left, stats.left, 1f)
                    assertEquals(line.right, stats.right, 1f)
                    assertEquals(stats.left, group.left, 1f)
                    assertEquals(stats.right, group.right, 1f)
                }
            }
        }
        fun back() {
            screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
            screen.waitForIdle()
        }
        waitFor("专注阅读")
        waitFor("本周实验记录")
        capture("today")
        screen.onNodeWithContentDescription("搜索").performClick()
        if (mode == "fold") waitFor("全库搜索")
        screen.onNode(hasSetTextAction()).performTextInput("实验")
        waitFor(examples[1].second)
        capture("find")
        screen.onNodeWithText("取消").performClick()
        waitFor("专注阅读")
        screen.onNodeWithText("专注阅读").performClick()
        waitFor("读全文")
        capture("focus")
        screen.onNodeWithText("下一篇").performScrollTo().performClick()
        waitFor("2 / ")
        screen.onNodeWithText("稍后再读").performScrollTo().performClick()
        waitFor("移出稍后再读")
        screen.onNodeWithText("读全文").performScrollTo().performClick()
        wait { texts().any { "统一口径" in it.text } }
        back()
        waitFor("移出稍后再读")
        back()
        waitFor("专注阅读")
        if (mode == "fold") {
            screen.onNodeWithText("关注").assertExists()
            screen.onNodeWithContentDescription("收起右栏").performClick()
            screen.onNodeWithTag("overview-rail").assertDoesNotExist()
            capture("today-closed")
            screen.onNodeWithContentDescription("显示右栏").performClick()
            screen.onNodeWithText("关注").assertExists()
        }
        screen.onNodeWithContentDescription("收录").performClick()
        waitFor("收录播客单集")
        capture("addMenu")
        screen.onNodeWithText("收录播客单集").performClick()
        screen.onNodeWithContentDescription("单集链接").assertExists()
        capture("oneAdd")
        for ((label, value) in listOf("单集链接" to "https://show.example.net/e", "节目名称" to "试验手记", "单集标题" to "一轮测试")) {
            screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription(label)).performTextInput(value)
        }
        screen.onNodeWithText("预览").performClick()
        waitFor("确认收录")
        capture("onePreview")
        screen.onNodeWithText("确认收录").performClick()
        waitFor("阅读这期")
        capture("oneSaved")
        back()
        waitFor("专注阅读")
        goto("书架")
        waitFor(examples.first().second)
        capture("shelf")
        screen.onNodeWithText("专注阅读").performClick()
        waitFor("1 / 5")
        screen.onNodeWithText("下一篇").performClick()
        waitFor("2 / 5")
        screen.activityRule.scenario.recreate()
        waitFor("2 / 5")
        back()
        waitFor("收藏与分类")
        screen.onNodeWithContentDescription("筛选与排序").performClick()
        waitFor("不限年份")
        screen.onNodeWithText("全年").assertIsNotEnabled()
        back()
        waitFor("收藏与分类")
        screen.onNodeWithText("收藏与分类").performClick()
        capture("library")
        val host = app.session.openLibrary()!!
        screen.runOnUiThread { host.set(ReadingFlag.STARRED, true, ShelfItem.Key(ResourceKind.DOC, "sample0")) }
        for ((name, key) in listOf("星标" to "stars", "稍后再读" to "later")) {
            screen.onAllNodesWithText(name)[0].performScrollTo().performClick()
            waitFor("专注阅读")
            capture(key)
            screen.onNodeWithText("专注阅读").performClick()
            waitFor("读全文")
            waitFor("1 / 1")
            back()
            waitFor("专注阅读")
            back()
            waitFor("收藏与分类")
        }
        screen.onNodeWithText("收藏与分类").performClick()
        screen.onNodeWithContentDescription("搜索").performClick()
        screen.onNode(hasSetTextAction()).performTextInput("实验")
        waitFor(examples[1].second)
        capture("shelf-query")
        screen.onNodeWithText("筛选与排序").performClick()
        waitFor("不限年份")
        screen.onNodeWithText("不限年份").performClick()
        waitFor("2023")
        screen.onNodeWithText("2023").performClick()
        waitFor("未打开")
        screen.onNodeWithText("未打开").performClick()
        waitFor("选择来源")
        capture("narrow")
        screen.onNodeWithText("选择来源").performClick()
        waitFor("往年实验室")
        capture("sources")
        screen.onNodeWithText("往年实验室").performClick()
        waitFor("应用（1篇）")
        screen.onNodeWithText("应用（1篇）").performClick()
        waitFor("清除筛选")
        waitFor("往年实验的等待时间")
        screen.onAllNodesWithText(examples[1].second).assertCountEquals(0)
        capture("filtered")
        screen.onNodeWithText("专注阅读").performClick()
        waitFor("1 / 1")
        back()
        waitFor("清除筛选")
        screen.onNodeWithText("往年实验的等待时间").performClick()
        wait { texts().any { "记录了排队" in it.text } }
        back()
        waitFor("清除筛选")
        screen.onNodeWithText("清除筛选").performClick()
        waitFor(examples[1].second)
        screen.onNode(hasSetTextAction()).performTextReplacement("往年实验室")
        waitFor("往年实验的等待时间")
        screen.onNodeWithText("取消").performClick()
        for ((label,key) in listOf("剪藏" to "clips", "随手记" to "jots", "论文" to "papers", "信息" to "articles", "简报" to "digests")) {
            if (label == "简报" && mode == "phone") screen.onNodeWithTag("sibling-tabs").performScrollToNode(hasText(label))
            screen.onAllNodesWithText(label)[0].performSemanticsAction(SemanticsActions.OnClick)
            if (label == "信息") {
                waitFor("news.example.com")
                capture("feeds")
                if (mode != "fold") screen.onNodeWithText("来源分类").performClick()
                waitFor("技术")
                capture("feedTopics")
                screen.onNodeWithText("技术").performClick()
                waitFor("news.example.com")
                capture("feedGroup")
                if (mode == "fold") {
                    screen.onNodeWithTag("overview-rail").assertDoesNotExist()
                    screen.onNodeWithContentDescription("收起右栏").performClick()
                    screen.onNodeWithContentDescription("显示右栏").performClick()
                    waitFor("技术")
                }
                screen.onNodeWithText("固定").performClick()
                if (mode != "fold") screen.onNodeWithText("技术").performClick()
                screen.onNodeWithText("已固定").performClick()
                waitFor("取消固定")
                capture("pinned")
                screen.onAllNodesWithText("news.example.com")[0].performClick()
                waitFor(examples[5].second)
                capture("feed")
                back()
                waitFor("按文章")
                screen.onNodeWithText("按文章").performClick()
            }
            val title = examples.first { it.first == label }.second
            waitFor(title)
            capture(key)
            if (label == "论文") {
                screen.onNodeWithText("仅文字").performClick()
                waitFor(title)
                capture("textPaper")
                screen.onAllNodesWithText(title)[0].performClick()
                wait { texts().any { "统一口径" in it.text } }
                capture("paperRead")
                back()
                waitFor("有 PDF")
                val file = pdf(listOf("A Study of Tests", "This sentence is long enough for a title and a paragraph."), listOf("Page two"))
                collect("sample.pdf", "", listOf(NamedFile("sample.pdf", file)))
                screen.onNodeWithText("有 PDF").performClick()
                waitFor("PDF")
                wait { screen.onAllNodesWithText("PDF").fetchSemanticsNodes().isNotEmpty() }
                screen.onAllNodesWithText(title).assertCountEquals(0)
                capture("hasPDF")
            }
            if (label == "信息" || label == "剪藏") {
                screen.onAllNodesWithText(title)[0].performClick()
                wait { texts().any { "统一口径" in it.text } }
                capture(if (label == "信息") "feedArticle" else "article")
                if (label == "剪藏") {
                    screen.onNode(tab and hasText("我的")).performClick()
                    waitFor("订阅管理")
                    screen.onNode(tab and hasText("书架")).performClick()
                    wait { texts().any { "统一口径" in it.text } }
                }
                if (label == "剪藏") {
                    fun articleBody() = texts().first { "统一口径" in it.text }
                    val fonts = app.appearance.fonts
                    val body = articleBody()
                    assertEquals(fonts.typeface(ReadingStyle.TEXT), body.typeface)
                    assertTrue(!body.paint.isFakeBoldText)
                    val originalWords = texts().first { "原话保留常规字重" in it.text }
                    assertEquals(body.typeface, originalWords.typeface)
                    assertTrue(!originalWords.paint.isFakeBoldText)
                    val content = body.text as android.text.Spanned
                    val emphasis = content.getSpans(0, content.length, NativeEmphasis::class.java).single()
                    assertEquals("GPU 成本", content.toString().substring(content.getSpanStart(emphasis), content.getSpanEnd(emphasis)))
                    val saved = app.appearance.style
                    val other = fonts.all.single { it.title == "思源黑体" }.id
                    screen.runOnUiThread { app.appearance.style = saved.copy(body = other) }
                    screen.waitForIdle()
                    assertEquals(fonts.typeface(other), articleBody().typeface)
                    capture("font-source-han")
                    screen.runOnUiThread { app.appearance.style = saved }
                    screen.waitForIdle()
                    assertEquals(fonts.typeface(saved.body), articleBody().typeface)
                }
                if (label == "信息") {
                    if (mode != "fold") screen.onNodeWithText("目录").performClick()
                    screen.onNodeWithText("同源文章").performClick()
                    waitFor(examples.last().second)
                    capture("peerArticles")
                    screen.onNodeWithText(examples.last().second).performClick()
                    waitFor(examples.last().second)
                    back()
                    waitFor(title)
                    if (mode != "fold") screen.onNodeWithText("目录").performClick()
                    waitFor(examples.last().second)
                    if (mode != "fold") back()
                }
                back()
                waitFor(title)
            }
            back()
            waitFor("收藏与分类")
        }
        for (category in listOf("播客", "会议")) {
            val meeting = category == "会议"
            screen.onAllNodesWithText(category)[0].performSemanticsAction(SemanticsActions.OnClick)
            waitFor(if (meeting) "1场会议" else "2档节目")
            if (mode == "fold") {
                val rail = screen.onNodeWithTag("browse-rail").fetchSemanticsNode().boundsInRoot
                assertEquals(rail.left / 2f, screen.onNodeWithTag("main-dock").fetchSemanticsNode().boundsInRoot.center.x, 2f)
            }
            capture(if (meeting) "meet" else "shows")
            screen.onNodeWithText("最近更新").performClick()
            screen.onNodeWithText("按标题").performClick()
            screen.onNodeWithText("专注阅读").performClick()
            waitFor(if (meeting) "1 / 2" else "1 / 3")
            back()
            waitFor(if (meeting) "按会议" else "按节目")
            if (mode == "fold") {
                screen.onNodeWithContentDescription("收起右栏").performClick()
                screen.onNodeWithContentDescription("显示右栏").performClick()
            }
            if (meeting) {
                if (mode != "fold") screen.onNodeWithText("年份").performClick()
                waitFor("全部年份")
                if (mode != "fold") {
                    val bottom = screen.onRoot().fetchSemanticsNode().boundsInRoot.bottom
                    for (tag in listOf("filter-drawer", "filter-mask")) {
                        assertEquals(bottom, screen.onNodeWithTag(tag).fetchSemanticsNode().boundsInRoot.bottom, 1f)
                    }
                    screen.onNodeWithTag("main-dock").assertDoesNotExist()
                }
                capture("meetYears")
                screen.onNodeWithText("2026").performSemanticsAction(SemanticsActions.OnClick)
                waitFor("1场会议")
                screen.onNodeWithTag("main-dock").assertExists()
            } else {
                screen.onNodeWithText("固定").assertDoesNotExist()
                screen.onAllNodesWithText("show.example.net")[0].performClick()
                waitFor("固定")
                screen.onNodeWithText("固定").performClick()
                waitFor("取消固定")
                back()
                waitFor("全部收录")
                screen.onNodeWithText("全部收录").performClick()
                screen.onNodeWithText("按分类筛选").performClick()
                waitFor("全部分类")
                capture("showTopics")
                screen.onNodeWithText("已固定").performClick()
                waitFor("1档节目")
                screen.onAllNodesWithText("show.example.net")[0].performClick()
                waitFor("取消固定")
                screen.onNodeWithText("取消固定").performClick()
                back()
                waitFor("没有匹配的内容")
                if (mode != "fold") screen.onNodeWithText("已固定").performClick()
                screen.onNodeWithText("工程开发").performClick()
                waitFor("1档节目")
                screen.onNodeWithText("全部收录").performClick()
                waitFor("收录范围")
                capture("podFilter")
                screen.onNodeWithText("收录播客单集").performScrollTo().performClick()
                for ((field, value) in listOf("单集链接" to "https://show.example.net/e", "节目名称" to "试验手记", "单集标题" to "另一个标题")) {
                    screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription(field)).performTextInput(value)
                }
                screen.onNodeWithText("预览").performClick()
                waitFor("打开已有单集")
                screen.onNodeWithText("确认收录").assertDoesNotExist()
                back()
                back()
                waitFor("1档节目")
                screen.onNodeWithText("全部收录").performClick()
                screen.onNodeWithText("单集收录").performClick()
                waitFor("2期单集")
                capture("singles")
                screen.onNode(hasSetTextAction()).performTextInput("统一口径")
                waitFor("1期单集")
                screen.onNodeWithText("单集收录").performClick()
                waitFor("收录范围")
                wait { screen.onAllNodes(hasText("单集收录") and hasText("1期")).fetchSemanticsNodes().isNotEmpty() }
                back()
                screen.onNode(hasSetTextAction()).performTextReplacement("")
                waitFor("2期单集")
                screen.onNodeWithText(examples[3].second).performClick()
                wait { texts().any { "统一口径" in it.text } }
                capture("oneReader")
                back()
                waitFor("按节目")
                screen.onNodeWithText("按节目").performClick()
                screen.onNodeWithText("单集收录").performClick()
                screen.onNodeWithText("已订阅").performSemanticsAction(SemanticsActions.OnClick)
                waitFor("1档节目")
                capture("podFollowing")
                screen.onAllNodesWithText("已订阅")[0].performClick()
                screen.onNodeWithText("未订阅").performSemanticsAction(SemanticsActions.OnClick)
                waitFor("试验手记")
                capture("podUnfollowed")
                screen.onNodeWithText("未订阅").performClick()
                screen.onNodeWithText("全部收录").performSemanticsAction(SemanticsActions.OnClick)
            }
            screen.onNodeWithText(if (meeting) "按资料" else "按单集").performClick()
            waitFor(if (meeting) "2篇资料" else "3期单集")
            if (!meeting) waitFor("单集摘要：比较排队与实际运行时间。")
            capture(if (meeting) "meetingDocs" else "episodesList")
            val title = if (meeting) examples.first { it.first == category }.second else examples.last { it.first == category }.second
            screen.onAllNodesWithText(title)[0].performClick()
            wait { texts().any { "统一口径" in it.text } }
            capture(if (meeting) "talk" else "podcast")
            if (mode != "fold") screen.onNodeWithText("目录").performClick()
            run {
                screen.onNodeWithText(if (meeting) "同场资料" else "往期节目").performClick()
                val peer = if (meeting) examples.last { it.first == category }.second else examples.first { it.first == category }.second
                waitFor(peer)
                if (meeting) {
                    screen.onNodeWithText(peer).performClick()
                    wait { texts().any { "统一口径" in it.text } }
                    waitFor(peer)
                    if (mode != "fold") screen.onNodeWithText("目录").performClick()
                    waitFor(title)
                }
                capture(if (meeting) "sameEvent" else "episodes")
                if (mode != "fold") back()
                if (meeting) {
                    back()
                    waitFor(title)
                }
            }
            back()
            waitFor(if (meeting) "按会议" else "按节目")
            screen.onNodeWithText(if (meeting) "按会议" else "按节目").performClick()
            waitFor(if (meeting) "1场会议" else "2档节目")
            screen.onAllNodesWithText(if (meeting) "OCP Summit 2026" else "show.example.net")[0].performClick()
            waitFor(if (meeting) "搜索这场会议" else "搜索节目内容")
            val header = screen.onNodeWithTag("media-detail-title").fetchSemanticsNode().boundsInRoot
            val up = screen.onNodeWithContentDescription("返回").fetchSemanticsNode().boundsInRoot
            assertTrue("header overlaps return button", header.top >= up.bottom)
            screen.onNodeWithTag("media-detail-cover").assertDoesNotExist()
            capture(if (meeting) "meeting" else "program")
            if (!meeting) {
                screen.onNodeWithText("固定").performClick()
                waitFor("取消固定")
                screen.onNodeWithText("取消固定").performClick()
                waitFor("固定")
                screen.onNodeWithText("选材").performClick()
                waitFor("选择研究主题")
                back()
                waitFor("搜索节目内容")
            }
            back()
            waitFor(if (meeting) "按会议" else "按节目")
            back()
            waitFor("收藏与分类")
        }
        goto("复盘")
        waitFor("研究主题")
        capture("review")
        for ((label, key) in listOf("读书笔记" to "notes", "复盘报告" to "reports", "全部研究项目" to "topics")) {
            screen.onAllNodesWithText(label)[0].performScrollTo().performClick()
            screen.waitForIdle()
            capture(key)
            back()
            waitFor("研究主题")
        }
        screen.onNodeWithText("新建研究主题").performScrollTo().performClick()
        waitFor("名称")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("名称")).performTextInput("完整实验周期")
        capture("newTopic")
        screen.onAllNodesWithText("新建").onLast().performScrollTo().performClick()
        waitFor("存在这部手机")
        waitFor("研究材料")
        capture("topicB")
        screen.onNodeWithText("研究材料").performClick()
        waitFor("补充材料")
        screen.onNodeWithText("补充材料").performClick()
        waitFor(examples.first().second)
        screen.onNodeWithText(examples.first().second).performClick()
        screen.onNodeWithText("随手记").performClick()
        waitFor(examples[2].second)
        screen.onNodeWithText(examples[2].second).performClick()
        waitFor("已选2")
        capture("select")
        screen.onNodeWithText("已选2").performClick()
        waitFor("确认保存")
        waitFor(examples.first().second)
        capture("basket")
        screen.onNodeWithText("确认保存").performClick()
        waitFor("补充材料")
        waitFor(examples[2].second)
        capture("materials")
        back()
        waitFor("研究材料")
        val study = app.session.research!!
        val file = study.file(study.state.value.projects!!.single().id)
        val original = "排队时间决定实验周期"
        val revision = "排队和验收时间共同决定实验周期"
        var ready = false
        screen.runOnUiThread { app.session.work {
            assertNull(file.addJudgement(original, java.time.LocalDate.now()))
            assertNull(file.review(file.state.value.judgements.single(), "pending", null, "原方案 · 计算 6.0 小时 · 其他 4.0 小时\n调整后 · 计算 3.9 小时 · 其他 5.7 小时\n测量范围 · 同组任务从提交到验收\n完成第一轮测量"))
            ready = true
        } }
        wait { ready }
        fun press(label: String) { screen.onAllNodesWithText(label).onLast().performScrollTo().performClick() }
        waitFor(original)
        press(original)
        waitFor("版本记录")
        press("复核")
        waitFor("理由")
        screen.onNodeWithTag("cycle-chart").assertIsDisplayed()
        capture("decision")
        fun field(label: String) = screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription(label))
        field("判断").performTextReplacement(revision)
        press("添加计时对照")
        screen.onNodeWithText("安排复核").assertDoesNotExist()
        field("测量范围（可选）").performScrollTo().performTextInput("同组任务")
        dev.sparkcloud.spark2.core.CycleComparison.Field.entries.zip(listOf("6", "4", "4", "5")).forEach { (key, value) ->
            field(key.label).performScrollTo().performTextInput(value)
        }
        field("理由").performScrollTo().performTextInput("补入了验收数据")
        capture("revision")
        goto("今天")
        screen.onNode(tab and hasText("复盘")).performClick()
        waitFor("补入了验收数据")
        waitFor(revision)
        press("核对新版本")
        waitFor("保存新版本")
        capture("confirmB")
        assertEquals(original, file.state.value.judgements.single().text("statement"))
        screen.activityRule.scenario.recreate()
        waitFor("确认新版本")
        waitFor("合计9小时")
        waitFor("补入了验收数据")
        press("保存新版本")
        waitFor("版本记录")
        waitFor(revision)
        val recorded = dev.sparkcloud.spark2.core.CycleComparison.read(file.state.value.judgements.single().text("reason"))
        assertEquals("同组任务", recorded?.scope)
        capture("doneB")
        press("版本记录")
        waitFor("第2版")
        capture("history")
        press("第2版")
        waitFor("恢复这版判断")
        capture("archiveB")
        press("恢复这版判断")
        waitFor("理由")
        field("理由").performTextInput("验收数据需要复查")
        press("核对新版本")
        waitFor("保存新版本")
        capture("restoreB")
        back()
        back()
        assertEquals(revision, file.state.value.judgements.single().text("statement"))
        waitFor("恢复这版判断")
        back()
        back()
        goto("我的")
        waitFor("订阅管理")
        capture("mine")
        screen.onNodeWithText("全部设置").performScrollTo().performClick()
        for ((label, key) in listOf("阅读与外观" to "settings", "助手与模型" to "assistant", "联网与花费" to "costs")) {
            screen.onNodeWithText(label).performScrollTo().performSemanticsAction(SemanticsActions.OnClick)
            if (key == "assistant") waitFor("模型服务")
            if (key == "settings") {
                val preview = screen.onNodeWithContentDescription("版式示例").fetchSemanticsNode().boundsInRoot
                val appearance = screen.onNodeWithText("外观").assertIsDisplayed().fetchSemanticsNode().boundsInRoot
                val font = screen.onNodeWithText("正文字体").fetchSemanticsNode().boundsInRoot
                assertTrue(preview.bottom <= appearance.top && appearance.bottom <= font.top)
            }
            screen.waitForIdle()
            capture(key)
            back()
            waitFor("全部设置")
        }
        back()
        waitFor("订阅管理")
        screen.onNodeWithText("订阅管理").performScrollTo().performClick()
        waitFor("技术")
        capture("subs")
        screen.onAllNodesWithText("播客")[0].performClick()
        waitFor("待选2期")
        screen.onNodeWithText("待选2期").performClick()
        waitFor("观察实验耗时")
        screen.onNodeWithText("核对（0）").assertIsNotEnabled()
        screen.onNodeWithText("全选").performClick()
        waitFor("核对（2）")
        screen.onNodeWithText("取消全选").performClick()
        screen.onNodeWithText("核对（0）").assertIsNotEnabled()
        screen.onNodeWithText("观察实验耗时").performClick()
        screen.onNodeWithText("重做一次实验").performClick()
        waitFor("核对（2）")
        capture("queue")
        screen.onNodeWithText("预览所选").performClick()
        waitFor("已选2篇资料")
        capture("intakeB")
        goto("今天")
        screen.onNode(tab and hasText("我的")).performClick()
        waitFor("已选2篇资料")
        screen.onAllNodesWithText("Spark").assertCountEquals(if (mode == "fold") 1 else 0)
        screen.onNodeWithText("查看收录计划").performScrollTo().performClick()
        waitFor("确认收录（2）")
        screen.onNodeWithText("查看收录计划").assertDoesNotExist()
        screen.onNode(tab and hasText("今天")).assertDoesNotExist()
        back()
        waitFor("返回选择")
        back()
        waitFor("核对（2）")
        val dockBeforePlan = screen.onNodeWithTag("main-dock").fetchSemanticsNode()
        val beforeBounds = dockBeforePlan.boundsInRoot
        screen.onNodeWithText("核对（2）").performClick()
        waitFor("确认收录（2）")
        screen.onNodeWithText("预览所选").assertDoesNotExist()
        screen.onNode(tab and hasText("今天")).assertDoesNotExist()
        val sameDock = SemanticsMatcher("收录页原有的底栏") { it.id == dockBeforePlan.id }
        assertEquals(beforeBounds, screen.onNode(sameDock, useUnmergedTree = true).fetchSemanticsNode().boundsInRoot)
        capture("plan")
        back()
        screen.onNodeWithText("核对（2）").performClick()
        screen.onNodeWithText("确认收录（2）").performScrollTo().performClick()
        waitFor("已收录2项")
        waitFor("观察实验耗时")
        capture("tasks")
        screen.onNodeWithText("查看入库结果").performClick()
        waitFor("在书架中查看")
        capture("receiptB")
        screen.onNodeWithText("查看相同正文").performClick()
        waitFor("相同正文 · 2篇")
        capture("sameTextGroup")
        back()
        screen.onNodeWithText("仅看本次").performClick()
        waitFor("搜索本次收录")
        capture("receiptOnly")
        back()
        back()
        waitFor("查看入库结果")
        screen.onNodeWithText("观察实验耗时").performClick()
        wait { texts().any { "记录样例" in it.text } }
        back()
        waitFor("已收录2项")
        waitFor("重做一次实验")
        back()
        waitFor("show.example.net")
        screen.onNodeWithContentDescription("「show.example.net」的设置").performClick()
        waitFor("暂停订阅")
        capture("subDetail")
        screen.onNodeWithText("退订").performScrollTo().performClick()
        waitFor("已经收到的文章")
        capture("subStop")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("暂停订阅").performScrollTo().performClick()
        screen.onNodeWithText("保存").performClick()
        waitFor("已暂停")
        screen.onNodeWithText("暂停").performClick()
        capture("subPaused")
        screen.onNodeWithText("全部状态").performClick()
        screen.onNodeWithText("信息").performClick()
        capture("subFeeds")
        screen.onNodeWithText("未收录").performClick()
        waitFor("blog.example.org")
        screen.onNodeWithText("news.example.com").assertDoesNotExist()
        capture("subEmpty")
        screen.onNodeWithContentDescription("「blog.example.org」的设置").performClick()
        waitFor("暂停订阅")
        capture("subEmptyDetail")
        back()
        screen.onNodeWithText("全部状态").performClick()
        screen.onNodeWithContentDescription("添加订阅").performClick()
        capture("subAdd")
        back()
        back()
        goto("今天")
        waitFor("收起入库结果")
        capture("repost")
        screen.onNodeWithText("在书架中查看").performScrollTo().performClick()
        waitFor("收藏与分类")
        waitFor("观察实验耗时")
        capture("caseShelf")
    }

    private fun lay(id: String, title: String, category: String, source: String, updated: Long, body: String = "这是正文。", track: String? = null, number: Int? = null, seconds: Int = 1500, link: String? = null) {
        val folder = File(app.filesDir, "Library/Documents/$id")
        File(folder, "files").mkdirs()
        File(folder, "body-1.md").writeText(body)
        val entry = org.json.JSONObject(mapOf("version" to 1, "id" to id, "title" to title, "rev" to 1, "created" to updated, "updated" to updated,
                                              "category" to category, "source" to source, "summary" to "", "seconds" to seconds))
        track?.let { entry.put("track", it) }
        number?.let { entry.put("number", it) }
        link?.let { entry.put("link", it) }
        File(folder, "entry.json").writeText(entry.toString())
    }

    @Test fun allShelfDoesNotCallASummaryOnlyLibraryEmpty() {
        lay("summary", "合成节目", "播客", "合成节目", 499, "## 节目总结")
        start()
        screen.onNodeWithText("书架").performClick()
        waitFor("暂无可展示的文章。节目总结和大会总结可在播客或会议中查看。")
        screen.onNodeWithText("收录第一篇").assertDoesNotExist()
    }

    @Test fun allShelfKeepsEpisodesAndTalksWithoutOverviewRows() {
        lay("a", "大会总结：合成大会", "会议", "", 500)
        lay("b", "合成节目", "播客", "合成节目", 499, "## 节目总结")
        lay("c", "合成节目第九期", "播客", "合成节目", 498, "## 节目总结")
        lay("d", "同场发言", "会议", "合成大会", 497)
        start()
        screen.onNodeWithText("书架").performClick()
        waitFor("同场发言")
        screen.onNodeWithText("合成节目第九期").assertExists()
        screen.onNodeWithText("合成节目").assertDoesNotExist()
        screen.onNodeWithText("大会总结：合成大会").assertDoesNotExist()
    }

    @Test fun theShelfStandsInItsOrder() {
        lay("s1", "随手写的一条", "随手记", "", System.currentTimeMillis() / 1000)
        start()
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        fun top(name: String) = screen.onAllNodesWithText(name).fetchSemanticsNodes().first().positionInRoot
        val tabs = listOf("全部", "剪藏", "随手记", "播客", "会议", "论文", "信息", "简报")
        val locations = tabs.dropLast(1).map(::top)
        assertEquals(locations.sortedBy { it.x }, locations)
        assertEquals(1, locations.map { it.y }.distinct().size)
        screen.onNodeWithTag("sibling-tabs").performScrollToNode(hasText("简报"))
        assertTrue(top("简报").x > top("信息").x)
        assertEquals(top("信息").y, top("简报").y)
        screen.onNodeWithText("收藏与分类").performClick()
        val links = listOf("星标", "稍后再读", "保险箱", "主题", "报告", "废纸篓")
        val heights = links.map { top(it).y }
        assertEquals(heights.sorted(), heights)
        shot("110-shelf-order")
        screen.onAllNodes(androidx.compose.ui.test.hasScrollToNodeAction()).onFirst().performScrollToNode(hasText("废纸篓"))
        shot("111-shelf-bottom")
    }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun unfoldedMediaShelves() = checkMediaPages("inner")

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun coverMediaShelves() = checkMediaPages("cover")

    private fun checkMediaPages(mode: String) {
        fun assertAlignedWithHeading(top: Float, title: String) {
            val label = screen.onNodeWithText(title).fetchSemanticsNode().boundsInRoot
            // Approximate the visible CJK glyph top, excluding line spacing.
            val halfEm = with(screen.density) { Spark.row.fontSize.toPx() / 2 }
            assertEquals(title, label.center.y - halfEm, top, screen.density.density * 1.5f)
        }
        val wide = mode == "inner"
        val now = System.currentTimeMillis() / 1000
        val events = listOf("2026 OCP Summit", "2026 Hot Chips", "2026 GTC", "2025 OCP Summit", "2025 ISSCC", "2025 SC")
        val shows = listOf("硅谷101", "声东击西", "知行小酒馆", "科技早知道", "忽左忽右", "无人知晓")
        val subjects = listOf("下一代数据中心的供电设计", "重新思考芯片互连", "从训练走向推理", "液冷系统的下一步", "存储器的能耗挑战", "高性能计算的新进展")
        val episodes = listOf("城市里的自动驾驶走到了哪一步", "把实验室的想法带到工厂", "怎样读懂一份财报", "眼镜里的人工智能", "建筑如何改变城市", "从一次长期观察说起")
        for (i in shows.indices) {
            lay("event$i", subjects[i], "会议", events[i], now - i * 5000, track = "主会场")
            lay("show$i", episodes[i], "播客", shows[i], now - i * 5000, seconds = 2700 + i * 60)
        }
        lay("showExtra", "芯片公司的工程师", "播客", shows.first(), now - 90000)
        start()
        var ready = false
        screen.runOnUiThread { app.session.work {
            app.session.research!!.create("节目研究", "security")
            ready = true
        } }
        wait { ready }
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("书架")).performClick()
        for (category in listOf("会议", "播客")) {
            val meeting = category == "会议"
            screen.onAllNodesWithText(category)[0].performSemanticsAction(SemanticsActions.OnClick)
            waitFor(if (meeting) "按会议" else "按节目")
            screen.onNodeWithText("推荐").performScrollTo().performClick()
            val title = if (meeting) "我的会议" else if (wide) "我的播客" else "我的节目"
            waitFor(title)
            fun capture(stage: String) {
                for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
                    screen.runOnUiThread { app.appearance.look = theme }
                    screen.waitForIdle()
                    shot("$mode-$category-$stage-$theme")
                }
            }
            capture("home")
            if (wide) {
                val banner = screen.onNodeWithTag("media-banner").fetchSemanticsNode().boundsInRoot
                assertAlignedWithHeading(banner.top, title)
                val metadata = screen.onAllNodes(hasText(if (meeting) "OCP Summit 2026" else "硅谷101"),
                    useUnmergedTree = true).fetchSemanticsNodes().minBy { it.positionInRoot.x }
                val heading = screen.onNodeWithText("最近更新").fetchSemanticsNode()
                assertEquals(heading.positionInRoot.x, metadata.positionInRoot.x, 1f)
            }
            if (wide) screen.onNodeWithText("换一批").performClick()
            val first = if (meeting) "OCP Summit 2026，1个议题" else "硅谷101，2期"
            screen.onNodeWithContentDescription(first).performClick()
            waitFor(if (meeting) "搜索这场会议" else "搜索节目内容")
            if (wide) {
                // A meeting that was held more than once has its editions beside it.
                if (meeting) screen.onAllNodesWithText("历届").onFirst().assertIsDisplayed()
                else {
                    screen.onNodeWithText("推荐阅读").assertIsDisplayed()
                    screen.onNodeWithText("其他节目").assertIsDisplayed()
                }
                screen.onNodeWithContentDescription(first).assertDoesNotExist()
            }
            val heading = screen.onNodeWithTag("media-detail-title").fetchSemanticsNode().boundsInRoot
            val backButton = screen.onNodeWithContentDescription("返回").fetchSemanticsNode().boundsInRoot
            assertTrue("header must clear navigation", heading.top >= backButton.bottom)
            assertEquals("left edge", (if (wide) 26f else 21f) * screen.density.density, heading.left, screen.density.density)
            screen.onNodeWithTag("media-detail-cover").assertDoesNotExist()
            capture("detail")
            if (!meeting) {
                screen.onNode(hasSetTextAction()).performTextInput("工程师")
                waitFor("芯片公司的工程师")
                screen.onAllNodesWithText(episodes.first()).assertCountEquals(0)
                if (wide) {
                    fold(isUpright = true)
                    screen.onNode(hasSetTextAction() and hasText("工程师")).assertExists()
                    screen.onNodeWithText("芯片公司的工程师").assertIsDisplayed()
                    shot("book-podcast-filter")
                    folds.overrideWindowLayoutInfo(androidx.window.testing.layout.TestWindowLayoutInfo(emptyList()))
                    waitFor("推荐阅读")
                    screen.onNode(hasSetTextAction() and hasText("工程师")).assertExists()
                }
                screen.onNodeWithText("选材").performClick()
                waitFor("节目研究")
                screen.onNodeWithText("节目研究").performClick()
                waitFor("工程师")
                waitFor("节目资料 · 1篇")
                screen.onNodeWithText(episodes.first()).assertDoesNotExist()
                screen.onNodeWithText("芯片公司的工程师").performClick()
                waitFor("已选1")
                screen.onNodeWithText("已选1").performClick()
                waitFor("确认保存")
                screen.onNodeWithText("确认保存").performClick()
                waitFor("补充材料")
                waitFor("芯片公司的工程师")
                screen.runOnUiThread { screen.activity.onBackPressedDispatcher.onBackPressed() }
                waitFor("工程师")
                screen.onNodeWithContentDescription("清空").performClick()
                waitFor(episodes.first())
            }
            screen.onNodeWithContentDescription("返回").performClick()
            waitFor(title)
            repeat(2) { screen.onNodeWithContentDescription("返回").performClick() }
        }
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xhdpi")
    fun largeMediaCoversAndSearch() {
        val previousScale = screen.activity.resources.configuration.fontScale
        try {
            org.robolectric.RuntimeEnvironment.setFontScale(1.6f)
            for (i in 1..4) lay("brief$i", "第${i}期", "播客", "节目$i", 1800000000L - i)
            start()
            screen.onNodeWithText("书架").performClick()
            screen.onNodeWithText("播客").performScrollTo().performClick()
            waitFor("按节目")
            screen.onNodeWithText("推荐").performScrollTo().performClick()
            waitFor("我的节目")
            val last = screen.onNodeWithContentDescription("节目4，1期")
            last.performScrollTo()
            assertTrue(last.fetchSemanticsNode().boundsInRoot.top >
                screen.onNodeWithContentDescription("节目1，1期").fetchSemanticsNode().boundsInRoot.top)
            shot("large-covers")
            last.performClick()
            waitFor("搜索节目内容")
            screen.onNode(hasSetTextAction()).performTextInput("第4")
            waitFor("第4期")
        } finally {
            org.robolectric.RuntimeEnvironment.setFontScale(previousScale)
        }
    }

    @Test fun podcastPageOpensEpisodeFormDirectly() {
        lay("episode", "合成单集", "播客", "合成节目", 500)
        start()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("播客").performScrollTo().performClick()
        waitFor("按节目")
        screen.onNodeWithText("收录单集").assertIsDisplayed().performClick()
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("单集链接")).assertIsDisplayed()
    }

    private fun openEmptyPodcastForm() {
        start()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("播客").performScrollTo().performClick()
        waitFor("暂无播客资料")
        screen.onNodeWithText("收录单集").assertIsDisplayed().performClick()
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("单集链接")).assertIsDisplayed()
    }

    @Test fun emptyPodcastPageOpensEpisodeFormDirectly() {
        openEmptyPodcastForm()
        screen.onNodeWithText("收录播客单集").assertIsDisplayed()
    }

    @Test fun pastedVideoFillsEpisodeTitleAndShow() {
        openEmptyPodcastForm()
        (app as TrialApp).videoReply.complete("""{"title":"合成视频","author_name":"合成频道"}""")
        screen.onNode(hasSetTextAction() and hasContentDescription("单集链接"))
            .performTextReplacement("https://www.youtube.com/watch?v=fixture0001")
        waitFor("合成视频")
        screen.onNode(hasContentDescription("单集标题") and hasText("合成视频")).assertExists()
        screen.onNode(hasContentDescription("节目名称") and hasText("合成频道")).assertExists()
    }

    @Test fun videoReplyKeepsTitleTypedWhileWaiting() {
        openEmptyPodcastForm()
        screen.onNode(hasSetTextAction() and hasContentDescription("单集链接"))
            .performTextReplacement("https://www.youtube.com/watch?v=fixture0001")
        screen.onNode(hasSetTextAction() and hasContentDescription("单集标题")).performTextReplacement("手填标题")
        (app as TrialApp).videoReply.complete("""{"title":"合成视频","author_name":"合成频道"}""")
        waitFor("合成频道")
        screen.onNode(hasContentDescription("单集标题") and hasText("手填标题")).assertExists()
    }

    @Test fun changingVideoIgnoresOldReplyAndKeepsManualShow() {
        openEmptyPodcastForm()
        val link = screen.onNode(hasSetTextAction() and hasContentDescription("单集链接"))
        val watch = "https://www.youtube.com/watch?v="
        link.performTextReplacement(watch + "fixture0001")
        screen.onNode(hasSetTextAction() and hasContentDescription("节目名称")).performTextReplacement("手填节目")
        link.performTextReplacement(watch + "fixture0002")
        screen.waitForIdle()
        (app as TrialApp).videoReply.complete("""{"title":"旧视频","author_name":"旧频道"}""")
        waitFor("第二个视频")
        screen.onNode(hasContentDescription("节目名称") and hasText("手填节目")).assertExists()
    }

    @Test fun meetingPageHasNoEpisodeLink() {
        lay("meeting", "合成议题", "会议", "合成大会", 500)
        start()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("会议").performScrollTo().performClick()
        waitFor("按会议")
        screen.onNodeWithText("收录单集").assertDoesNotExist()
    }

    @Test fun filteredMediaSelectionOnlyPicksMatches() {
        val service = (app as TrialApp).service
        listOf("城市与交通", "数据与能源").forEachIndexed { i, title ->
            service.put("episode$i", title, "一期节目。")
            service.file("episode$i", "播客", "工程笔记")
        }
        start()
        pair()
        screen.runOnUiThread { app.session.librarySync.value!!.turn(false) }
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        screen.onNodeWithText("播客").performScrollTo().performClick()
        waitFor("按节目")
        waitFor("工程笔记")
        screen.onNodeWithText("工程笔记").performClick()
        waitFor("搜索节目内容")
        screen.onNode(hasSetTextAction()).performTextInput("能源")
        waitFor("1期")
        screen.onNodeWithText("数据与能源").assertIsDisplayed()
        screen.onNodeWithText("城市与交通").assertDoesNotExist()
        click("选择")
        click("全选")
        waitFor("已选1项")
        screen.onNodeWithContentDescription("清空").performClick()
        waitFor("城市与交通")
        screen.onNodeWithText("数据与能源").assertIsOn()
        screen.onNodeWithText("城市与交通").assertIsOff()
        screen.onNodeWithText("已选1项").assertIsDisplayed()
        screen.onNodeWithText("下载到本机").assertIsDisplayed()
    }

    @Test fun meetingsAndProgrammesStandAsSuch() {
        val now = System.currentTimeMillis() / 1000
        val meeting = "2026 OCP APAC Summit"
        lay("m1", "Opening Remarks | $meeting", "会议", meeting, now - 500, track = "主会场", number = 1, seconds = 480)
        lay("m2", "Liquid cooling for dense racks presented by Ann Lee | $meeting", "会议", meeting, now - 400, track = "散热", number = 2)
        lay("m3", "Power delivery at rack scale | $meeting", "会议", meeting, now - 300, track = "散热", number = 3)
        lay("ms", "大会总结 $meeting", "会议", meeting, now - 100, body = "# 大会总结\n\n## 大会概览\n\n重点是散热和新材料。")
        lay("m4", "A talk of another meeting", "会议", "2026 Ascent", now - 90_000, number = 1)
        val show = "All-In"
        lay("p1", "芯片还缺多久，以及谁在花钱", "播客", show, now - 3_000, seconds = 4200)
        lay("p2", "机器人进工厂的第一年", "播客", show, now - 3_000_000, seconds = 3600)
        lay("p3", "一分钟看懂液冷", "播客", show, now - 2_000, seconds = 60, link = "https://www.youtube.com/shorts/bbbbbbbbbbb")
        lay("p4", "AI的电费谁来付", "播客", show, now - 1_000, body = "<!-- summit2md -->\n\n### 主题综述\n\n几期节目都谈到电费。", seconds = 0)
        lay("p0", "All-In 节目总结", "播客", show, now - 800, body = "# 节目总结\n\n介绍。")
        lay("q1", "数据库的下一个十年", "播客", "硅谷早知道", now - 9_000)
        start()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("会议").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("按会议")
        screen.onNodeWithText("推荐").performClick()
        waitFor("我的会议")
        waitFor("最近更新")
        val recentLeft = screen.onNodeWithText("最近更新").fetchSemanticsNode().positionInRoot.x
        val rowLeft = screen.onAllNodesWithText("Power delivery at rack scale", useUnmergedTree = true).onLast().fetchSemanticsNode().positionInRoot.x
        assertTrue("recent=$recentLeft, title=$rowLeft", kotlin.math.abs(rowLeft - recentLeft) < 8f)
        screen.onAllNodesWithText("大会总结 $meeting").assertCountEquals(0)
        shot("120-meetings")
        screen.onNodeWithText("全部会议").performClick()
        waitFor("按会议时间")
        screen.onNodeWithText("最近更新").performClick()
        shot("120-archive")
        screen.onNodeWithText("全部资料").performClick()
        waitFor("全部资料")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("按会议时间")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("我的会议")
        screen.onNodeWithText("全部 ›").performClick()
        waitFor("会议名称或年份")
        screen.onNode(hasSetTextAction()).performTextInput("OCP")
        waitFor("Ascent 2026", gone = true)
        screen.onNodeWithContentDescription("OCP APAC Summit 2026，3个议题").performClick()
        waitFor("阅读大会总结")
        shot("121-meeting")
        click("分会与日期")
        screen.onNodeWithText("散热").performClick()
        waitFor("presented by Ann Lee")
        shot("122-track")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("按日期").performClick()
        waitFor("Power delivery at rack scale")
        screen.onNode(hasSetTextAction()).performTextInput("liquid")
        waitFor("1个结果")
        shot("123-meeting-search")
        screen.onNodeWithText("Liquid cooling for dense racks").performClick()
        wait { texts().any { "这是正文" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("1个结果")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("OCP")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("我的会议")
        repeat(2) { screen.onNodeWithContentDescription("返回").performClick() }
        screen.onNodeWithText("播客").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("按节目")
        screen.onNodeWithText("推荐").performScrollTo().performClick()
        waitFor("我的节目")
        shot("124-podcasts")
        screen.onNodeWithText("全部单集").performScrollTo().performClick()
        waitFor("数据库的下一个十年")
        screen.onNodeWithText("芯片还缺多久，以及谁在花钱").performClick()
        wait { texts().any { "这是正文" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("按节目")
        screen.onNodeWithText("按时间").performClick()
        waitFor("一分钟看懂液冷")
        screen.onAllNodesWithText("AI的电费谁来付").assertCountEquals(0)
        screen.onAllNodesWithText("All-In 节目总结").assertCountEquals(0)
        shot("125-by-time")
        screen.onNodeWithContentDescription("返回").performClick()
        waitFor("我的节目")
        screen.onNodeWithContentDescription("All-In，3期").performClick()
        waitFor("阅读节目总结")
        waitFor("简讯")
        shot("126-show")
        screen.onNode(hasSetTextAction()).performTextInput("机器人")
        waitFor("机器人进工厂的第一年")
        screen.onNodeWithText("简讯").performClick()
        waitFor("没有匹配的内容")
        screen.onNodeWithContentDescription("清空").performClick()
        waitFor("一分钟看懂液冷")
        screen.onNodeWithText("综述").performClick()
        waitFor("AI的电费谁来付")
        waitFor("机器人进工厂的第一年", gone = true)
        shot("127-roundups")
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        // The page of the reports lists what Spark 1.0 wrote about one theme.
        screen.onNodeWithText("复盘").performClick()
        screen.onNodeWithText("复盘报告").performScrollTo().performClick()
        waitFor("主题综述")
        shot("128-reports")
    }

    /** A PDF with these pages of lines. */
    private fun pdf(vararg pages: List<String>): ByteArray {
        com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(app)
        return com.tom_roush.pdfbox.pdmodel.PDDocument().use { file ->
            for (lines in pages) com.tom_roush.pdfbox.pdmodel.PDPage().also(file::addPage).let { page ->
                com.tom_roush.pdfbox.pdmodel.PDPageContentStream(file, page).use { words ->
                    words.beginText()
                    words.setFont(com.tom_roush.pdfbox.pdmodel.font.PDType1Font.HELVETICA, 11f)
                    words.newLineAtOffset(50f, 740f)
                    lines.forEach { words.showText(it); words.newLineAtOffset(0f, -16f) }
                    words.endText()
                }
            }
            file.documentInformation.title = "A Study of Tests"
            ByteArrayOutputStream().also(file::save).toByteArray()
        }
    }

    private fun stored(id: String, body: String, entry: String) = File(app.filesDir, "Library/Documents/$id").run {
        mkdirs()
        File(this, "body-1.md").writeText(body)
        File(this, "entry.json").writeText("""{"id":"$id","rev":1,"created":1,"updated":1,$entry}""")
    }

    @Test fun aPdfBecomesAPaperAndASiteMayAskForAProof() {
        val long = "This sentence of the paper is long enough to fill a line of the page almost to"
        val data = pdf(List(8) { long } + "its end.", listOf("The second page says a little more."))
        assertNull(PdfText.open(app, "%PDF-1.4 broken".toByteArray()))
        stored("chat", "原网页：https://mp.weixin.qq.com/s/abc\n\n这里只存了链接，没有抓取正文。", """"title":"一篇公众号文章","category":"剪藏","link":"https://mp.weixin.qq.com/s/abc","page":{"address":"https://mp.weixin.qq.com/s/abc","reason":"微信要求先验证，没有给出正文。可以打开网页自己验证，再读取。"}""")
        stored("post", "原网页：https://x.com/a/status/20\n\n这里只存了链接，没有抓取正文。", """"title":"一条帖子","category":"信息","source":"某源","feed":"f","link":"https://x.com/a/status/20","page":{"address":"https://x.com/a/status/20"}""")
        start()
        collect("study.pdf", "", listOf(NamedFile("study.pdf", data)))
        waitFor("A Study of Tests")
        screen.onAllNodesWithText("A Study of Tests")[0].performClick()
        wait { texts().any { "almost to its end." in it.text } }
        shot("90-paper")
        screen.runOnUiThread { assertNull(app.session.episodes!!.assistant.save(ModelChoice(ModelChoice.Provider.COMPATIBLE, "trial-model", "https://model.invalid/v1"), "sk-trial")) }
        screen.onNodeWithText("写导读").performClick()
        waitFor("论文全文会发给")
        shot("91-guide")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("原文").performClick()
        waitFor("PDF")
        shot("90b-versions")
        // The pages themselves need the library of a real Android.
        screen.onAllNodesWithText("原文").onLast().performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onAllNodesWithText("一篇公众号文章")[0].performClick()
        waitFor("微信要求先验证")
        shot("92-refused")
        screen.onNodeWithText("打开网页验证").performClick()
        waitFor("关闭后不保留登录")
        shot("93-proof")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onAllNodesWithText("一条帖子")[0].performClick()
        waitFor("FxTwitter")
        shot("94-post")
    }

    @Test fun shareDistinguishesSelectionBodyAndLink() = kotlinx.coroutines.runBlocking {
        val link = "https://example.org/article"
        val selection = Incoming.from(android.content.Intent(android.content.Intent.ACTION_PROCESS_TEXT)
            .putExtra(android.content.Intent.EXTRA_PROCESS_TEXT, link), app)
        assertEquals(link, selection.text)
        check(selection.selection && !selection.linkOnly)
        val empty = Incoming.from(android.content.Intent(android.content.Intent.ACTION_PROCESS_TEXT)
            .putExtra(android.content.Intent.EXTRA_REFERRER_NAME, link), app)
        check(empty.isEmpty)
        check(Incoming.of(link + "#tab=1&token=sample", "", emptyList(), app).blocked)
        val article = "首段包含对现象的描述。".repeat(12) + "\n\n" + "后续段落独立列出论据。".repeat(12)
        val received = Incoming.of(article + "\n" + link, "实验", emptyList(), app)
        assertEquals(article, received.text)
        assertEquals(link, received.address)
        check(!received.linkOnly)
        check(Incoming.of("摘要 · 点击查看 " + link, "", emptyList(), app).linkOnly)
        check(Incoming.of(link + "?access_token=example", "", emptyList(), app).blocked)
    }

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun brainSearchAndFiltersAcrossFold() {
        lay("search", "跨屏阅读", "剪藏", "样例来源", System.currentTimeMillis() / 1000)
        start()
        waitFor("跨屏阅读")
        screen.onNodeWithContentDescription("搜索").performClick()
        waitFor("全库搜索")
        screen.onNode(hasSetTextAction()).performTextInput("跨屏")
        waitFor("跨屏阅读")
        screen.onNodeWithText("筛选与排序").performClick()
        waitFor("选择来源")
        screen.onNodeWithText("全库搜索").assertDoesNotExist()
        screen.onNodeWithText("选择来源").performClick()
        waitFor("样例来源")
        screen.onNode(hasSetTextAction()).performTextInput("样例")
        fun resize(size: String) {
            org.robolectric.RuntimeEnvironment.setQualifiers("zh-rCN-" + size + "-xhdpi")
            screen.activityRule.scenario.recreate()
            waitFor("样例来源")
            val width = size.substringAfter("w").substringBefore("dp").toFloat()
            assertEquals(width * screen.density.density, screen.onRoot().fetchSemanticsNode().boundsInRoot.width, 2f)
            shot("b25-" + size)
            screen.onNode(hasSetTextAction()).assertTextContains("样例")
            screen.onNodeWithText("全库搜索").assertDoesNotExist()
        }
        resize("w411dp-h960dp")
        resize("w750dp-h832dp")
        screen.onNodeWithText("返回").performClick()
        screen.onNodeWithText("取消").performClick()
        waitFor("全库搜索")
        screen.onNode(hasSetTextAction()).assertTextContains("跨屏")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithTag("main-dock").assertExists()
    }

    @Test fun brainFilterDraftSurvivesRecreationAndCancelsCleanly() {
        val scope = ShelfFilter(category = "信息")
        val search = Place.Find(scope, "工艺").apply { filtering = true }
        val draft = requireNotNull(search.options)
        draft.filter = scope.copy(year = 2023, month = 9, opened = false)
        draft.order = dev.sparkcloud.spark2.core.ShelfOrder.entries.last()
        draft.picking = true
        draft.query = "期刊"
        val restored = Place.Find.restored(search.saved(), emptyList())
        assertEquals(scope, restored.scope)
        assertEquals("工艺", restored.words)
        val pending = requireNotNull(restored.options)
        assertEquals(draft.filter, pending.filter)
        assertEquals(draft.order, pending.order)
        assertTrue(pending.picking)
        assertEquals("期刊", pending.query)
        restored.filtering = false
        restored.filtering = true
        assertEquals(scope, restored.options?.filter)
        assertEquals("", restored.options?.query)
    }

    @Test fun restoredScopeKeepsExplicitFalseAndBlankSearch() {
        val scope = dev.sparkcloud.spark2.core.ShelfFilter(category = "会议", source = "会场", year = 2023, month = 6, opened = false)
        val restored = Place.Find.restored(Place.Find(scope, "").saved(), emptyList())
        assertEquals(scope, restored.scope)
        assertEquals("", restored.words)
        assertEquals(dev.sparkcloud.spark2.core.ShelfFilter(category = "会议"), restored.cleared)
    }
}
