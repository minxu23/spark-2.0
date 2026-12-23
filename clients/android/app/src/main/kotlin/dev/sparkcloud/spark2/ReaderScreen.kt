package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.ResourceKind
import kotlinx.coroutines.launch

@Composable
fun ReaderScreen(page: ReaderPage, covered: Boolean, back: () -> Unit) = key(page) {
    val state by page.state.collectAsStateWithLifecycle()
    val scope = rememberCoroutineScope()
    val open: () -> Unit = { scope.launch { page.open() } }
    BackHandler(!covered, back)
    // Also when the app comes back, because the article may have been changed or withdrawn.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { open() }
    Column(Modifier.fillMaxSize().background(Spark.colors.paper).statusBarsPadding()) {
        Box(Modifier.fillMaxWidth().heightIn(min = 50.dp).padding(horizontal = 9.dp), Alignment.Center) {
            Box(Modifier.align(Alignment.CenterStart)) { BackButton(back) }
            if (state.sections.size > 1) Drafts(state, page)
        }
        val problem = state.problem
        when {
            state.document != null -> key(state.section) { Article(page, state, open) }
            problem != null -> Page { Note(problem, "重试", open) }
            else -> Box(Modifier.fillMaxSize(), Alignment.Center) { Working("正在读取…") }
        }
    }
}

@Composable
private fun Drafts(state: ReaderPage.State, page: ReaderPage) =
    Row(Modifier.clip(RoundedCornerShape(8.dp)).background(Spark.colors.side).selectableGroup()) {
        state.sections.forEach { section ->
            val chosen = section == state.section
            Box(Modifier.heightIn(min = 48.dp).selectable(chosen, role = Role.Tab) { page.show(section) }.padding(3.dp)
                    .clip(RoundedCornerShape(6.dp)).background(if (chosen) Spark.colors.soft else Spark.colors.side)
                    .heightIn(min = 42.dp).padding(horizontal = 18.dp), Alignment.Center) {
                Text(when {
                    section == ReadingSection.SUMMARY -> "小结"
                    page.item.kind == ResourceKind.JOB -> "整理稿"
                    else -> "正文"
                }, color = if (chosen) Spark.colors.accent else Spark.colors.muted, fontWeight = if (chosen) FontWeight.SemiBold else FontWeight.Medium)
            }
        }
    }

@Composable
private fun Article(page: ReaderPage, state: ReaderPage.State, open: () -> Unit) {
    val section = state.section
    // The title is the first row, so every block sits one further down.
    val rows = rememberLazyListState((page.place(section) ?: -1) + 1)
    LaunchedEffect(rows) { snapshotFlow { rows.firstVisibleItemIndex }.collect { page.keepPlace(section, it - 1) } }
    LaunchedEffect(state.document?.rev) { page.loadPictures() }
    val bottom = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
    LazyColumn(Modifier.fillMaxSize(), rows, PaddingValues(start = 21.dp, end = 21.dp, bottom = 60.dp + bottom),
               horizontalAlignment = Alignment.CenterHorizontally) {
        item {
            Column(Modifier.widthIn(max = 666.dp).fillMaxWidth().padding(top = 16.dp, bottom = 24.dp), Arrangement.spacedBy(10.dp)) {
                val document = state.document
                SelectionContainer { Heading(document?.title ?: page.item.title, Spark.title.copy(fontSize = 27.sp, lineHeight = 38.sp)) }
                Meta(page.item.kind.title + " · " + dayText(document?.updated ?: page.item.updated))
                state.problem?.let { Note(it, "重试", open) }
                if (state.current.isEmpty()) Note("这份资料没有可读的文字。")
            }
        }
        itemsIndexed(state.current) { _, block ->
            Box(Modifier.widthIn(max = 666.dp).fillMaxWidth()) { BlockView(block, page, state) }
        }
    }
}
