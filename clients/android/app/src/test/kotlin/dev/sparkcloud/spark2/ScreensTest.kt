package dev.sparkcloud.spark2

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
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.click
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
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
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.DeviceStore
import dev.sparkcloud.spark2.core.ModelChoice
import dev.sparkcloud.spark2.core.ModelKeys
import dev.sparkcloud.spark2.core.NamedFile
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
class TrialApp : SparkApp() {
    val service = TrialService()
    override val transport = service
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

    private fun shot(name: String) {
        val folder = System.getenv("SPARK_SHOTS") ?: return
        val picture = picture()
        File(folder).mkdirs()
        File(folder, "$name.png").outputStream().use { picture.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    /** The main thread of these tests stands still while a test waits. */
    private fun wait(fits: () -> Boolean) = screen.waitUntil(10_000) { shadowOf(Looper.getMainLooper()).idle(); fits() }

    private fun waitFor(text: String, gone: Boolean = false) = wait { screen.onAllNodesWithText(text, substring = true).fetchSemanticsNodes().isEmpty() == gone }

    private fun texts(view: View = screen.activity.window.decorView): List<TextView> =
        if (view is TextView) listOf(view) else if (view is ViewGroup) (0 until view.childCount).flatMap { texts(view.getChildAt(it)) } else emptyList()

    private fun start() {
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
        waitFor("粘贴链接")
        shot("02-today-empty")
        screen.onNodeWithContentDescription("收录").performClick()
        screen.onNode(hasSetTextAction() and hasText("想到什么写什么", substring = true)).performTextInput("第一条随手记\n\n这里是正文。")
        shot("03-add")
        screen.onNodeWithText("存下").performScrollTo().performClick()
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
        waitFor("粘贴链接")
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
        waitFor("占用")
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
        screen.onNodeWithText("划线 1").performClick()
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
        waitFor("收藏")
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
        waitFor("收藏")
        val nodes = listOf("收藏", "星标", "稍后再读", "读书笔记", "最近阅读",
            "书架", "剪藏", "随手记", "会议", "播客", "论文", "信息", "报告")
        val railStart = screen.onRoot().fetchSemanticsNode().boundsInRoot.width * 0.65f
        val positions = nodes.map { name ->
            screen.onAllNodesWithText(name).fetchSemanticsNodes()
                .first { it.boundsInRoot.left > railStart }.boundsInRoot.top
        }
        assertEquals(positions.sorted(), positions)
        assertEquals(nodes.size, positions.distinct().size)
        screen.onNodeWithText("剪藏").performClick()
        waitFor("这里还没有资料")
        click("复盘")
        waitFor("最近的研究")
        waitFor("收藏")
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
        for (label in listOf("我的", "内容", "设置")) assertEquals(label, edge, outerLeft(label), 1f)
        val status = screen.onAllNodesWithText("本机资料库", substring = true).fetchSemanticsNodes()
            .filter { it.boundsInRoot.width > 0f }.minBy { it.boundsInRoot.top }
        assertEquals(edge, status.boundsInRoot.left, 1f)
        assertEquals(edge - 12f, outerLeft("订阅"), 1f)
    }

    private fun verifyDockCentres() {
        start()
        waitFor("收藏")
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
        waitFor("写下一个判断")
        fun leftOf(label: String) = screen.onAllNodesWithText(label, substring = label == "写下一个判断", useUnmergedTree = true)
            .fetchSemanticsNodes().minOf { it.boundsInRoot.left }
        val left = leftOf("复盘")
        assertEquals(left, leftOf("还没有研究项目"), 1f)
        assertEquals(left, leftOf("写下一个判断"), 1f)
        assertEquals(left - 12f, outerLeft("向资料库提问"), 1f)
        assertEquals(left - 12f, outerLeft("读书笔记"), 1f)
        assertTrue(leftOf("读书笔记") > left)
        screen.onNodeWithText("会议").performClick()
        screen.onNodeWithTag("overview-rail").assertDoesNotExist()
        assertEquals(root.center.x, dockCentre(), 2f)
        screen.onNode(dockTab and hasText("我的")).performClick()
        verifyMineEdge((root.width - 702f * 2f).coerceAtLeast(0f) / 2f + 84f)
        assertEquals(root.center.x, dockCentre(), 2f)
    }

    @Test @Config(qualifiers = "zh-rCN-w832dp-h750dp-land-xhdpi") fun onATableTheLowerHalfHasTheButtons() {
        start()
        collect("从机柜到电网", towers)
        waitFor("收藏")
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

    @Test fun theIconChangesAfterThePersonHasLeft() {
        start()
        val kept = app.getSharedPreferences("appearance", android.content.Context.MODE_PRIVATE)
        fun shown() = app.packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(app.packageName), 0).map { it.activityInfo.name.substringAfterLast('.') }
        assertEquals(listOf("MainActivity"), shown())
        screen.onNodeWithText("我的").performClick()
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
        screen.onNodeWithText("一篇").performClick()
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
        screen.onNodeWithText("一篇").performClick()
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
        waitFor("粘贴链接")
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

    @Test fun subscriptionsStandInGroupsAndOpenTheirArticles() {
        follow()
        start()
        shared("新闻一篇", "正文", "news.example.com")
        waitFor("新闻一篇")
                shot("30-today-feeds")
        screen.onNodeWithText("我的").performClick()
        screen.onNodeWithText("订阅").performScrollTo().performClick()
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
        screen.onNodeWithText("news.example.com").performClick()
        waitFor("甲篇")
        screen.onNodeWithText("最近更新").performClick()
        waitFor("不再折成一行")
        shot("42-menu")
        screen.onNodeWithText("不再折成一行").performClick()
        screen.onNodeWithContentDescription("搜索").performClick()
        screen.onNode(hasSetTextAction()).performTextInput("量子计算机")
        waitFor("1篇")
        waitFor("这里说到量子计算机。")
        shot("43-search")
        screen.onNodeWithText("甲篇").performClick()
        wait { texts().any { "量子计算机" in it.text } }
        screen.onNodeWithContentDescription("返回").performClick()
        // The search is still there, and what was looked for is kept.
        waitFor("这里说到量子计算机。")
        screen.onNodeWithContentDescription("清空").performClick()
        waitFor("最近搜索")
        shot("43b-recent")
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
    }

    private val long = "这一段写得足够长，才值得写小结。".repeat(40)

    @Test fun aModelIsChosenBeforeTheFirstSummary() {
        start()
        collect("长文章", long)
        waitFor("长文章")
        screen.onNodeWithText("长文章").performClick()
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
        screen.onNodeWithText("长文章").performClick()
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
        waitFor("音频大约 30 MB")
        shot("58-listen")
        screen.onNodeWithText("取消").performClick()
        screen.onNodeWithText("整理稿").performClick()
        screen.onNodeWithText("文字记录").performClick()
        waitFor("我们下期再见")
        waitFor("1:01:40")
        shot("59-words")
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
        // At xhdpi the card starts 6dp before the heading; the text itself lines up.
        assertEquals(outerLeft("推荐") - 6f * screen.density.density, pane.left, 1f)
        val pickText = screen.onAllNodesWithText(pick.title, useUnmergedTree = true)[0].fetchSemanticsNode()
        assertEquals(outerLeft("推荐"), pickText.boundsInRoot.left, 1f)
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
        waitFor("2篇未读")
        shot("83-shelf")
        screen.onNodeWithText("剪藏").performClick()
        waitFor("2篇，2篇未读")
        shot("84-category")
        screen.onNodeWithText("论文").performClick()
        waitFor("小模型如何")
        waitFor("成本之外", gone = true)
        screen.onNodeWithContentDescription("搜索").performClick()
        waitFor("最近打开")
        screen.activityRule.scenario.recreate()
        waitFor("最近打开")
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
        waitFor("还没有资料")
        fun left(text: String) = screen.onAllNodesWithText(text).fetchSemanticsNodes().first().boundsInRoot.left
        assertEquals(left("今天"), left("选一个模型，才能写今日简报"), 1f)
        assertEquals(left("今天"), left("开始"), 1f)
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
            waitFor(when (page) { "书架" -> "分类"; "复盘" -> "最近的研究"; else -> "新到" })
            fun title() = screen.onAllNodesWithText(page).fetchSemanticsNodes()
                .filter { it.config.getOrNull(SemanticsProperties.Role) != Role.Tab && it.boundsInRoot.height > 0f }
                .minBy { it.boundsInRoot.left }.boundsInRoot
            val large = title()
            toolbar.assertDoesNotExist()
            if (page == "书架") {
                val label = "共14篇资料 · 14篇未读"
                screen.onNodeWithText(label).assertIsDisplayed()
                assertEquals(large.left, outerLeft(label), 1f)
                val summary = screen.onNodeWithText(label).fetchSemanticsNode().boundsInRoot
                fun tile(name: String) = screen.onAllNodesWithText(name).fetchSemanticsNodes()
                    .minBy { it.boundsInRoot.left }.boundsInRoot
                // At xhdpi, reserve at least 14dp after the summary and 9dp before search.
                assertTrue(tile("星标").top - summary.bottom >= 28f)
                assertTrue(tile("搜索").top - tile("会议").bottom >= 18f)
                screen.onNodeWithText("共14篇").assertDoesNotExist()
            }
            val prefix = "$mode-$theme-$page"
            shot("$prefix-top")
            val initial = picture()
            // Sample the clear left margin behind both the pinned title and the list.
            fun assertWash(dy: Int) {
                val current = picture()
                val layer = screen.onNodeWithTag("overview-wash").fetchSemanticsNode()
                assertEquals(-dy.toFloat(), layer.positionInRoot.y, 1f)
                assertEquals(1280, layer.size.height)
                for (y in listOf(12, 302, 450)) {
                    val expected = initial.getPixel(5, y + dy)
                    assertEquals("$prefix background at y=$y after $dy px", expected, current.getPixel(5, y))
                }
            }
            val actions = when (page) {
                "书架" -> listOf("收录")
                "复盘" -> listOf("搜索")
                else -> listOf("搜索", "收录")
            }
            fun controls() = actions.map {
                screen.onNodeWithContentDescription(it).fetchSemanticsNode().boundsInRoot
            }
            val fixed = controls()
            fun assertPinned() {
                toolbar.assertDoesNotExist()
                assertEquals(large, title())
                assertEquals(fixed, controls())
            }
            val home = if (page == "今天") screen.onNodeWithText("提问，或交代一件事").fetchSemanticsNode().boundsInRoot else null
            val marker = when (page) {
                "书架" -> "分类"
                "复盘" -> "最近的研究"
                else -> "新到"
            }
            fun markerY() = screen.onNodeWithText(marker).fetchSemanticsNode().boundsInRoot.top
            val initialY = markerY()
            scroll(if (mode == "cover" && page == "书架") 48f else 96f)
            assertPinned()
            // A short shelf on the tall cover screen can reach its end before 96px.
            val moved = initialY - markerY()
            assertTrue("$prefix start=$initialY moved=$moved", moved > 0f)
            assertWash(moved.toInt())
            scroll(16f - moved)
            assertPinned()
            if (home != null) {
                assertEquals(home.top - 16f, screen.onNodeWithText("提问，或交代一件事").fetchSemanticsNode().boundsInRoot.top, 1f)
                val section = screen.onNodeWithText("新到").fetchSemanticsNode().boundsInRoot
                assertEquals(large.left, section.left, 1f)
                val article = screen.onAllNodesWithText("为专注而设计", useUnmergedTree = true)
                    .fetchSemanticsNodes().map { it.boundsInRoot }.first { it.top > section.top }
                assertEquals(section.left, article.left, 1f)
            }
            val leading = if (mode == "inner") "推荐" else "新到"
            val distance = if (page == "今天") screen.onNodeWithText(leading).fetchSemanticsNode().boundsInRoot.top - fixed.first().bottom - 36f else 550f
            // Sample at the same phase of the renderer's gradient dithering.
            val movement = (distance.toInt() / 8) * 8
            scroll(movement.toFloat())
            assertPinned()
            if (home != null) screen.onNodeWithText(leading).assertIsDisplayed()
            shot("$prefix-up")
            if (home != null) {
                assertWash(16 + movement)
                scroll(800f - 16f - movement)
                assertPinned()
                assertWash(800)
                shot("$prefix-mid")
                scroll(480f)
                assertPinned()
                assertEquals(initial.getPixel(5, 1300), picture().getPixel(5, 12))
                scroll(-864f)
                assertPinned()
                assertWash(416)
            }
            scroll(-48f)
            assertPinned()
            shot("$prefix-return")
            if (home != null) {
                screen.onNodeWithContentDescription("搜索").performClick()
                val field = screen.onNode(hasSetTextAction())
                assertEquals(home.height, field.fetchSemanticsNode().boundsInRoot.height, 1f)
                shot("$prefix-search")
                field.performTextInput("光互连")
                assertEquals(home.height, field.fetchSemanticsNode().boundsInRoot.height, 1f)
                screen.onNodeWithContentDescription("清空").performClick()
                screen.onNodeWithText("取消").performClick()
                assertPinned()
            }
            scroll(-6000f)
            assertPinned()
            assertWash(0)
        }
    }

    @Test fun phoneOverviewsShareTheShelfEdge() = checkOverviews(false)

    @Test @Config(qualifiers = "zh-rCN-w411dp-h960dp-xhdpi")
    fun foldCoverOverviewsShareTheShelfEdge() = checkOverviews(false, "fold-cover")

    @Test @Config(qualifiers = "zh-rCN-w750dp-h832dp-xhdpi")
    fun unfoldedOverviewsShareTheShelfEdge() = checkOverviews(true)

    private fun checkOverviews(unfolded: Boolean, mode: String = if (unfolded) "inner" else "cover") {
        fun titleTop(label: String) = screen.onAllNodesWithText(label).fetchSemanticsNodes()
            .filter { it.config.getOrNull(SemanticsProperties.Role) != Role.Tab }.minBy { it.boundsInRoot.left }.boundsInRoot.top
        start()
        val tab = SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab)
        for (theme in listOf(DayNight.LIGHT, DayNight.DARK)) {
            screen.runOnUiThread { app.appearance.look = theme }
            screen.onNode(tab and hasText("书架")).performClick()
            waitFor("稍后再读")
            // At xhdpi the 6dp optical inset is 12 physical pixels.
            val frame = outerLeft("搜索")
            val edge = frame + 12f
            val top = titleTop("书架")
            assertTrue(top >= (if (unfolded) 48f else 132f)) // 24dp or 66dp at xhdpi.
            assertEquals(edge, outerLeft("书架"), 1f)
            assertEquals(edge, outerLeft("分类"), 1f)
            assertEquals(edge, outerLeft("暂无资料"), 1f)
            assertEquals(frame, outerLeft("星标"), 1f)
            shot("$mode-shelf-$theme")
            screen.onNode(tab and hasText("今天")).performClick()
            waitFor("还没有资料")
            assertEquals(frame, outerLeft("提问，或交代一件事"), 1f)
            for (label in listOf("今天", "开始", "还没有资料")) assertEquals(label, edge, outerLeft(label), 1f)
            assertEquals("今天", top, titleTop("今天"), 1f)
            shot("$mode-today-$theme")
            screen.onNode(tab and hasText("复盘")).performClick()
            waitFor("还没有研究项目")
            for (label in listOf("向资料库提问", "读书笔记")) assertEquals(label, frame, outerLeft(label), 1f)
            for (label in listOf("复盘", "还没有研究项目")) assertEquals(label, edge, outerLeft(label), 1f)
            assertEquals("复盘", top, titleTop("复盘"), 1f)
            shot("$mode-review-$theme")
            screen.onNode(tab and hasText("我的")).performClick()
            val width = screen.onRoot().fetchSemanticsNode().boundsInRoot.width
            verifyMineEdge(if (unfolded) (width - 702f * 2f).coerceAtLeast(0f) / 2f + 84f else edge)
            assertEquals("我的", top, titleTop("我的"), 1f)
            val row = screen.onNodeWithText("阅读与外观").fetchSemanticsNode().boundsInRoot
            val image = picture()
            val y = row.center.y.toInt()
            val card = image.getPixel(row.center.x.toInt(), y)
            val paper = image.getPixel(5, y)
            val surfaces = colors(Palette.CLOUD, theme == DayNight.DARK).overview
            assertEquals(surfaces.paper.toArgb(), paper)
            assertEquals(surfaces.soft.toArgb(), card)
            assertTrue(androidx.core.graphics.ColorUtils.calculateContrast(card, paper) > 1.14)
            shot("$mode-mine-$theme")
        }
    }

    @Test fun readingSlidersFollowReadingOrder() {
        start()
        screen.onNodeWithText("我的").performClick()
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
        waitFor("稍后再读")
        shot("91-night-shelf")
        screen.onNodeWithText("我的").performClick()
        shot("92-night-mine")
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
                for (ground in listOf(colors.side, colors.mark, colors.hit)) reads(colors.ink, ground)
                for (ground in listOf(colors.swipe, colors.beside, colors.grave)) reads(androidx.compose.ui.graphics.Color.White, ground)
                reads(colors.accent, colors.side)
                shot("c-$name-${palette.ordinal}${if (look == DayNight.DARK) "n" else "d"}")
            }
        }
        waitFor("智能体权限的设计方法")
        screen.onAllNodesWithText("智能体权限的设计方法")[0].performTouchInput { down(center); repeat(8) { moveBy(androidx.compose.ui.geometry.Offset(50f, 0f)); advanceEventTime(40) }; up() }
        everyLook("today")
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("搜索").performClick()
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
        waitFor("云端")
        waitFor("4篇")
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
        waitFor("我的会议")
        screen.onNodeWithContentDescription("合成大会 2026，3个议题").performClick()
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
        waitFor("我的会议")
        screen.onNodeWithContentDescription("合成大会 2026，3个议题").performClick()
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
            screen.onNodeWithText("Spark").assertIsDisplayed()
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
        service.put("far", "服务上的文章", "第一段，说说同步。\n\n第二段。")
        start()
        click("书架")
        assertEquals(0, screen.onAllNodesWithText("公共订阅与广场").fetchSemanticsNodes().size)
        pair()
        waitFor("分类")
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("公共订阅与广场"))
        shot("a0-shelf")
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
        waitFor("今天复核")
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
        screen.onNodeWithText("保存").performScrollTo().performClick()
        waitFor("请写下理由。")
        screen.onNode(hasSetTextAction() and androidx.compose.ui.test.hasContentDescription("理由")).performTextInput("第三家已通过认证")
        shot("b3-review")
        screen.onNodeWithText("保存").performScrollTo().performClick()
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
        click("保险箱")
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
        waitFor("与我分享")
        shot("70b-shelf")
        // Under the fold since 云端 stands above it.
        screen.onNodeWithText("与我分享").performSemanticsAction(SemanticsActions.OnClick)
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
        screen.onNodeWithText("同事分享的文章").performClick()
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
        waitFor("共11篇资料")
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
        screen.onNodeWithText("全部资料").performSemanticsAction(SemanticsActions.OnClick)
        waitFor("3篇，3篇未读")
        shot("126-folded")
        screen.onNodeWithText("贴文").performClick()
        waitFor("一条贴文 1")
        shot("127-group")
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
        screen.onNodeWithText("复盘报告").performClick()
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
        waitFor("资料提问")
        screen.onNode(hasText("资料提问", substring = true)).performClick()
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
        screen.onNodeWithText("复盘报告").performClick()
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
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("主题"))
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
        screen.onNodeWithText("不会随手机备份", substring = true).performScrollTo()
        shot("108b-mine")
        screen.onNodeWithText("开源许可").performClick()
        screen.onNodeWithText("commonmark-java").performScrollTo().performClick()
        waitFor("Redistribution")
        shot("109-license")
    }

    /** An article as it lies in the library, of a category and a source that only a subscription or a service gives. */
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

    @Test fun theShelfStandsInItsOrder() {
        lay("s1", "随手写的一条", "随手记", "", System.currentTimeMillis() / 1000)
        start()
        screen.onNodeWithText("书架").performClick()
        waitFor("全部资料")
        fun top(name: String) = screen.onAllNodesWithText(name).fetchSemanticsNodes().first().positionInRoot
        val tiles = listOf("星标", "保险箱", "会议", "播客").map(::top)
        assertEquals(tiles[0].y, tiles[1].y)
        assertEquals(tiles[2].y, tiles[3].y)
        assert(tiles[0].y < tiles[2].y && tiles[0].x < tiles[1].x && tiles[2].x < tiles[3].x)
        val rows = listOf("稍后再读", "随手记", "剪藏", "论文", "信息", "报告", "简报", "全部资料")
        val heights = rows.map { top(it).y }
        assertEquals(heights.sorted(), heights)
        shot("110-shelf-order")
        screen.onNode(androidx.compose.ui.test.hasScrollToNodeAction()).performScrollToNode(hasText("废纸篓"))
        assertEquals(top("主题").y, top("废纸篓").y)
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
        screen.onNode(SemanticsMatcher.expectValue(SemanticsProperties.Role, Role.Tab) and hasText("书架")).performClick()
        for (category in listOf("会议", "播客")) {
            val meeting = category == "会议"
            screen.onAllNodesWithText(category)[0].performSemanticsAction(SemanticsActions.OnClick)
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
                val metadata = screen.onAllNodes(hasText(if (meeting) "OCP Summit 2026 · 主会场" else "硅谷101 · ", substring = true),
                    useUnmergedTree = true).fetchSemanticsNodes().minBy { it.positionInRoot.x }
                val heading = screen.onNodeWithText("最近更新").fetchSemanticsNode()
                assertEquals(heading.positionInRoot.x, metadata.positionInRoot.x, 1f)
            }
            if (wide) screen.onNodeWithText("换一批").performClick()
            val first = if (meeting) "OCP Summit 2026，1个议题" else "硅谷101，2期"
            screen.onNodeWithContentDescription(first).performClick()
            waitFor(if (meeting) "搜索这场会议" else "搜索节目内容")
            if (wide) {
                screen.onNodeWithText("推荐阅读").assertIsDisplayed()
                screen.onNodeWithText(if (meeting) "其他会议" else "其他节目").assertIsDisplayed()
                screen.onNodeWithContentDescription(first).assertDoesNotExist()
            }
            val cover = screen.onNodeWithTag("media-detail-cover").fetchSemanticsNode().boundsInRoot
            val back = screen.onNodeWithContentDescription("返回").fetchSemanticsNode().boundsInRoot
            assertTrue("gap=${cover.top - back.bottom}", cover.top - back.bottom >= 28f * screen.density.density)
            if (wide) assertAlignedWithHeading(cover.top, "推荐阅读")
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
                screen.onNodeWithContentDescription("清空").performClick()
                waitFor(episodes.first())
            }
            screen.onNodeWithContentDescription("返回").performClick()
            waitFor(title)
            screen.onNodeWithContentDescription("返回").performClick()
        }
    }

    @Test @Config(qualifiers = "zh-rCN-w360dp-h720dp-xhdpi")
    fun largeMediaCoversAndSearch() {
        org.robolectric.RuntimeEnvironment.setFontScale(1.6f)
        for (i in 1..4) lay("brief$i", "第${i}期", "播客", "节目$i", 1800000000L - i)
        start()
        screen.onNodeWithText("书架").performClick()
        screen.onNodeWithText("播客").performScrollTo().performClick()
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
        waitFor("我的节目")
        screen.onNodeWithContentDescription("工程笔记，2期").performClick()
        waitFor("搜索节目内容")
        screen.onNode(hasSetTextAction()).performTextInput("能源")
        waitFor("1期")
        click("选择")
        click("全选")
        waitFor("已选1项")
        screen.onNodeWithContentDescription("清空").performClick()
        waitFor("城市与交通")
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
        screen.onNodeWithContentDescription("返回").performClick()
        screen.onNodeWithText("播客").performSemanticsAction(SemanticsActions.OnClick)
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
}
