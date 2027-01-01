package dev.sparkcloud.spark2

import android.content.Context
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.*
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.Alignment
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.foundation.lazy.*
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import kotlinx.coroutines.*

internal class MaterialDraft(initial: Set<String>, selecting: Boolean, words: String, filter: String) {
    var base = initial
    val chosen = mutableStateOf(initial)
    fun merge(latest: Set<String>, additive: Boolean): Set<String> =
        if (additive) latest + chosen.value
        else (latest - (base - chosen.value)) + (chosen.value - base)
    val editing = mutableStateOf(selecting)
    val query = mutableStateOf(words)
    val category = mutableStateOf(filter)
    val collection = mutableStateOf<ShelfFilter.Collected?>(null)
    val rows = LazyListState()
}

/** Local references only. Evidence and quotes continue to use ResearchFile and its source validation. */
@Composable
internal fun BrainMaterials(connection: Connection, place: Place, request: Place.Over.Materials) {
    val study = research
    RefreshResearch(study)
    val projects = study?.state?.collectAsStateWithLifecycle()?.value?.projects.orEmpty()
        .filter { Research.isOnPhone(it.id) && it.isOpen }
    val id = request.selectedProject
    val project = projects.firstOrNull { it.id == id }
    val close = { place.over = request.back }
    val podcast = request.podcast != null
    val groupCategory = if (podcast) "播客" else "会议"
    val searchKey = if (podcast) "show.words " + request.podcast else "words " + request.meeting
    val groupQuery = request.groupWords ?: place.picks[searchKey].orEmpty()
    val groupName = request.groupName
    val fromGroup = groupName != null
    val groups = place.gathered[groupCategory].orEmpty()
    val group = groups.firstOrNull { it.name == groupName }
    val editions = remember(group, groups, podcast) {
        if (podcast) emptyList() else group?.editionsIn(groups).orEmpty()
    }
    if (project == null || !connection.isLocal) {
        BackHandler(onBack = close)
        Sheet("选择研究主题", "取消", close) {
            if (!connection.isLocal) Note("请先打开本机资料库。")
            else {
                projects.forEach { p -> PlainButton(p.name) { request.selectedProject = p.id } }
                if (study != null) PlainButton("新建研究项目") { place.over = Place.Over.NewProject(request) }
            }
        }
        return
    }
    key(project.id) {
        val context = LocalContext.current
        val scope = rememberCoroutineScope()
        val refs = remember { context.getSharedPreferences("local-reading-lists", Context.MODE_PRIVATE) }
        var stored by remember { mutableStateOf(refs.getStringSet(project.id, emptySet()).orEmpty().toSet()) }
        val search = place.find?.takeIf { !fromGroup && request.project == null && place.tab == Place.Tab.SHELF }
        val initial = search?.scope ?: place.part?.takeIf {
            !fromGroup && request.project == null && place.tab == Place.Tab.SHELF &&
                it.category.isNotEmpty() && it.category in shelfCategories && it.source.isEmpty()
        } ?: ShelfFilter()
        val draft = request.drafts.getOrPut(project.id) {
            MaterialDraft(if (fromGroup) request.groupChoice - stored else stored,
                request.project == null || request.resumeSelection, search?.words.orEmpty(), initial.category)
        }
        var editing by draft.editing
        var chosen by draft.chosen
        var category by draft.category
        val collection = draft.collection.value ?: initial.list
        fun filter(name: String, list: ShelfFilter.Collected = ShelfFilter.Collected.ALL) {
            category = name
            draft.collection.value = list
            editing = true
        }
        LaunchedEffect(draft, stored, editing) {
            if (!editing) { draft.base = stored; chosen = stored }
        }
        var basket by remember { mutableStateOf(false) }
        var saving by remember { mutableStateOf(false) }
        val selectableRows = draft.rows
        val basketRows = rememberLazyListState()
        var problem by remember { mutableStateOf<String?>(null) }
        val back = {
            if (!saving) when {
                basket -> basket = false
                editing && request.project != null -> { chosen = stored; editing = false }
                else -> close()
            }
        }
        BackHandler(onBack = back)
        fun save() {
            if (saving) return
            saving = true
            val selection = draft.merge(refs.getStringSet(project.id, emptySet()).orEmpty(), fromGroup)
            scope.launch {
                val ok = withContext(Dispatchers.IO) { refs.edit().putStringSet(project.id, selection).commit() }
                saving = false
                if (ok) { draft.base = selection; chosen = selection; stored = selection; editing = false; basket = false; problem = null }
                else problem = "材料清单没有保存，请重试。"
            }
        }
        Box(Modifier.fillMaxSize()) {
            Box(if (basket) Modifier.clearAndSetSemantics {} else Modifier) {
                BrainDetail(place, if (editing) "选材" else "研究材料", if (editing && !basket) "取消选材" else "返回", back, {
                    if (!editing) PlainButton("补充材料") { draft.base = stored; chosen = if (fromGroup) emptySet() else stored; editing = true }
                    else if (fromGroup && chosen.isEmpty()) Meta("已选 0")
                }, enabled = !saving && !basket, sidebar = if (saving || basket) null else if (fromGroup) ({
                    SideTitle(group?.media?.series ?: groupCategory)
                    editions.forEach { edition ->
                        SideLine(edition.media.year + " 年", isNow = groupName == edition.name) {
                            request.groupName = edition.name
                            selectableRows.requestScrollToItem(0)
                        }
                    }
                }) else ({
                    SideTitle("收藏")
                    listOf(ShelfFilter.Collected.STARRED, ShelfFilter.Collected.LATER, ShelfFilter.Collected.NOTES).forEach { list ->
                        SideLine(ShelfFilter(list = list).title, isNow = collection == list) { filter("", list) }
                    }
                    SideTitle("书架")
                    SideLine("全部资料", isNow = category.isEmpty() && collection == ShelfFilter.Collected.ALL) { filter("") }
                    shelfEntries.forEach { (name, icon) ->
                        SideLine(name, icon = icon, isNow = category == name) { filter(name) }
                    }
                    SideLine("简报", isNow = category == "简报") { filter("简报") }
                })) {
                    BrainBlock {
                        BrainLine(project.name, if (fromGroup && editing && !basket && projects.size > 1) "切换主题" else null) {
                            request.groupChoice = chosen
                            request.selectedProject = null
                        }
                        Meta("本机阅读清单只保存文章链接。添加证据请在原文中选段，点「加入研究」。")
                        problem?.let { Note(it) }
                    }
                    var query by draft.query
                    if (editing && fromGroup) {
                        val talks = remember(group, groupQuery) {
                            if (podcast) group?.episodeMaterials(groupQuery).orEmpty() else group?.materials(groupQuery).orEmpty()
                        }
                        BrainBlock {
                            BrainLine(group?.media?.title ?: groupCategory + "已不可用")
                            if (editions.size > 1 && (place.shape != Shape.OPEN || !place.aside || !Spark.colors.isCloudPalette)) Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                                editions.forEach { edition ->
                                    BrainTab(edition.media.year + " 年", groupName == edition.name) { request.groupName = edition.name }
                                }
                            }
                            SearchCapsule(groupQuery, { request.groupWords = it }, if (podcast) "搜索本节目单集" else "搜索本场资料")
                            Meta(if (podcast) "节目资料 · ${talks.size} 篇" else "本届资料 · ${talks.size} 篇")
                        }
                        LazyColumn(Modifier.weight(1f).padding(horizontal = 21.dp), state = selectableRows) {
                            items(talks, key = { it.item.id }) { talk ->
                                val key = talk.item.id
                                SelectionRow(talk.title, if (key in stored) "已在研究材料中" else talk.track.orEmpty(), key in chosen || key in stored, enabled = key !in stored) { on ->
                                    chosen = if (on) chosen + key else chosen - key
                                }
                            }
                            if (talks.isEmpty()) item { Meta(if (podcast) "本节目暂无匹配资料" else "本场暂无匹配资料") }
                        }
                    } else if (editing) {
                        BrainBlock {
                            SearchCapsule(query, { query = it }, "搜索标题、正文或来源")
                            if (place.shape != Shape.OPEN || !place.aside || !Spark.colors.isCloudPalette)
                                Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(16.dp)) {
                                (listOf("") + shelfEntries.map { it.first } + "简报").forEach { name ->
                                    BrainTab(name.ifEmpty { "全部" }, collection == ShelfFilter.Collected.ALL && category == name) { filter(name) }
                                }
                            }
                        }
                        if (collection != ShelfFilter.Collected.ALL) BrainBlock {
                            BrainLine(ShelfFilter(list = collection).title, "清除筛选") { filter("") }
                        }
                        val list = remember(connection, initial, category, collection) {
                            connection.contextList(initial.inDirectory(category).copy(list = collection))
                        }
                        val results by list.state.collectAsStateWithLifecycle()
                        LaunchedEffect(list, query) { if (query.isNotEmpty()) delay(200); list.reload(query.trim(), search?.sorting ?: dev.sparkcloud.spark2.core.ShelfOrder.NEWEST) }
                        val matches = results.items.filter { it.canBeMaterial }
                        LazyColumn(Modifier.weight(1f).padding(horizontal = 21.dp), state = selectableRows) {
                            items(matches, key = { it.id }) { row ->
                                SelectionRow(row.title, row.source.orEmpty(), row.id in chosen) { on ->
                                    chosen = if (on) chosen + row.id else chosen - row.id
                                }
                            }
                            results.problem?.let { item { Note(it) } }
                            if (results.hasMore && results.problem == null && query.trim() == results.query) item {
                                LaunchedEffect(list, results.items.size) { list.loadMore() }
                                Working("正在读取…")
                            } else if (matches.isEmpty() && results.loaded && !results.loading) item { Meta("暂无可选的本机文章") }
                        }
                    } else {
                        LazyColumn(Modifier.weight(1f).padding(horizontal = 21.dp), state = request.links) {
                            if (chosen.isEmpty()) item { Meta("尚未选材") }
                            items(chosen.toList(), key = { it }) { key ->
                                val row by produceState<ShelfItem?>(null, key) {
                                    val doc = ShelfItem.Key(ResourceKind.DOC, key)
                                    if (!connection.isGone(doc)) value = connection.row(doc)
                                }
                                row?.let { found -> SideLine(found.title, found.source) { connection.page(found); place.readMaterial(found.key, request, project.id) } }
                                    ?: Meta("资料不可用")
                                HorizontalDivider(color = Spark.colors.rule)
                            }
                        }
                    }
                    if (editing && (!fromGroup || chosen.isNotEmpty())) {
                        BrainBlock {
                            SaveButton("已选 ${chosen.size}", true) { basket = true }
                            Spacer(Modifier.height(12.dp))
                        }
                    }
                }
            }
            if (basket) CapturePanel("已选资料 · ${chosen.size}", back) {
                LazyColumn(Modifier.fillMaxWidth().heightIn(max = 320.dp), state = basketRows) {
                    if (chosen.isEmpty()) item { Meta("尚未选材") }
                    items(chosen.toList(), key = { it }) { id ->
                        val row by produceState<ShelfItem?>(null, connection, id) {
                            val doc = ShelfItem.Key(ResourceKind.DOC, id)
                            if (!connection.isGone(doc)) value = connection.row(doc)
                        }
                        BrainLine(row?.title ?: "资料不可用", if (saving) null else "移除") { chosen = chosen - id }
                        HorizontalDivider(color = Spark.colors.rule)
                    }
                }
                problem?.let { Note(it) }
                PlainLink("继续选材", back)
                SaveButton(if (saving) "保存中…" else "确认保存", !saving && (!fromGroup || chosen.isNotEmpty()), ::save)
            }
        }
    }
}

/** A check mark selects an item for the current operation, never a persistent setting. */
@Composable
internal fun SelectionRow(title: String, detail: String, on: Boolean, enabled: Boolean = true, change: (Boolean) -> Unit) {
    val check = onAccent()
    Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).toggleable(on, enabled, Role.Checkbox, onValueChange = change)
        .padding(vertical = 14.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Box(Modifier.padding(top = 2.dp).size(21.dp).then(
            if (on) Modifier.background(Spark.colors.accent, CircleShape)
            else Modifier.border(1.dp, Spark.colors.muted, CircleShape)), contentAlignment = Alignment.Center) {
            if (on) androidx.compose.material3.Icon(androidx.compose.ui.res.painterResource(R.drawable.check), null, Modifier.size(17.dp), check)
        }
        Column(Modifier.weight(1f), Arrangement.spacedBy(5.dp)) {
            Text(title, style = Spark.body, fontWeight = FontWeight.Medium)
            if (detail.isNotBlank()) Meta(detail)
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
}
