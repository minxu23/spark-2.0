package dev.sparkcloud.spark2

import dev.sparkcloud.spark2.core.SparkText
import dev.sparkcloud.spark2.core.CycleComparison

import androidx.activity.compose.BackHandler
import dev.sparkcloud.spark2.core.ReviewSchedule
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ArticleText
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ReadingSection
import dev.sparkcloud.spark2.core.Research
import dev.sparkcloud.spark2.core.ResearchDue
import dev.sparkcloud.spark2.core.ResearchFile
import dev.sparkcloud.spark2.core.ResearchPeriod
import dev.sparkcloud.spark2.core.ResearchRecord
import dev.sparkcloud.spark2.core.ResearchWords
import java.time.LocalDate
import kotlinx.coroutines.launch

/** The research projects of this phone and of the connected service. */
internal val research: Research? @Composable get() {
    val session = session
    // A service may bring research, or take its own away.
    session.connection.collectAsStateWithLifecycle().value
    return session.research
}

/** What is due may change over night, and on other devices. */
@Composable
internal fun RefreshResearch(research: Research?) {
    val scope = rememberCoroutineScope()
    val service = session.connection.collectAsStateWithLifecycle().value
    LaunchedEffect(research, service) { if (research?.isRead == false) research.load() }
    LifecycleEventEffect(Lifecycle.Event.ON_START) { if (research?.state?.value?.projects != null) scope.launch { research.load() } }
}

/** 「2026-03-01」 as people read it. */
internal fun dayText(date: String): String = runCatching { LocalDate.parse(date) }.getOrNull()?.let { (if (it.year == LocalDate.now().year) "" else "${it.year}年") + "${it.monthValue}月${it.dayOfMonth}日" } ?: date

private fun dueText(date: String, today: String) = if (date <= today) "今天复核" else "${dayText(date)}复核"

// Lists

/** One line for the project whose judgement has waited longest. */
@Composable
internal fun ReviewRow(project: String, due: ResearchDue, count: Int, open: () -> Unit) = LineRow("研究，$project", if (count > 1) "${count}项待复核" else "今天复核", due.label, open = open)

@Composable
internal fun LineRow(kind: String, state: String, title: String, isWarm: Boolean = false, about: String = "", quoted: Boolean = false, open: (() -> Unit)?) =
    Column(Modifier.widthIn(max = 708.dp).fillMaxWidth().then(if (open == null) Modifier else Modifier.clickable(role = Role.Button, onClick = open)).padding(horizontal = LocalRowSurface.current.inset)) {
        Column(Modifier.padding(vertical = 14.dp), Arrangement.spacedBy(7.dp)) {
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
                Text(kind, Modifier.weight(1f), if (isWarm) Spark.colors.warm else Spark.colors.ink, style = Spark.meta, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Meta(state)
            }
            Text(title, style = Spark.row, fontFamily = if (quoted) readingQuoteFamily() else null, fontWeight = if (quoted) FontWeight.Normal else FontWeight.Medium, maxLines = 4, overflow = TextOverflow.Ellipsis)
            if (about.isNotEmpty()) Meta(about)
        }
        RowDivider()
    }

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun ColumnScope.ResearchLines(reload: suspend () -> Unit, rows: androidx.compose.foundation.lazy.LazyListState = rememberLazyListState(), content: LazyListScope.() -> Unit) {
    val scope = rememberCoroutineScope()
    var pulled by remember { mutableStateOf(false) }
    PullToRefreshBox(pulled, { pulled = true; scope.launch { try { reload() } finally { pulled = false } } }, Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(Modifier.fillMaxSize(), state = rows, contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally, content = content)
    }
}

/** One of the five pages of a project. */
@Composable
internal fun ColumnScope.ProjectPage(place: Place, look: Side.Project, back: () -> Unit) {
    val file = research?.let { remember(it, look.id) { it.file(look.id) } }
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    val project = state?.project
    var menu by remember { mutableStateOf(false) }
    SubTop(project?.name ?: "研究项目", back, Side.Project.Part.entries.map { one -> Sibling(one.title, one == look.part) { if (one != look.part) place.turn(look.copy(part = one)) } }) {
        if (project?.isOpen == true) {
            PictureButton(R.drawable.add, "新增") { menu = true }
            DropdownMenu(menu, { menu = false }, containerColor = Spark.colors.bar) {
                for (kind in Place.Over.AddRecord.Kind.entries) if (kind != Place.Over.AddRecord.Kind.DIARY || project.hasDiary)
                    DropdownMenuItem({ Text(kind.title) }, { menu = false; place.over = Place.Over.AddRecord(look.id, kind) })
            }
        }
    }
    if (file == null || state == null) return Inset { Note("连接支持研究项目的服务后可以使用。") }
    LaunchedEffect(file) { file.load() }
    val scope = rememberCoroutineScope()
    ResearchLines(file::load) {
        state.problem?.let { item("problem") { Inset { if (state.isGone) Note(it) else Note(it, "重试") { scope.launch { file.load() } } } } }
        if (project == null) { if (state.problem == null) item("loading") { Inset { Working("正在读取…") } }; return@ResearchLines }
        item("name") { Wide { Text(project.name, Modifier.padding(top = 8.dp), style = Spark.heading); Meta(listOfNotNull(project.topic, if (state.isOnPhone) "存在这部手机" else null, if (project.isOpen) null else "只能查看").joinToString("，"), Modifier.padding(top = 4.dp, bottom = 6.dp)) } }
        if (look.part == Side.Project.Part.OVERVIEW) clashes(state, file, state.clashes)
        when (look.part) {
            Side.Project.Part.OVERVIEW -> {
                if (state.isOnPhone && project.isOpen) item("local-materials") {
                    Wide {
                        if (state.judgements.isEmpty()) {
                            val form = place.inquiry(project.id)
                            BackHandler(enabled = form.editing) { form.back() }
                            ResearchFramework(file, project.name, form)
                            Meta("先从书架选材，再打开原文选段加入研究。自动选材尚未接入。")
                        }
                        PlainLink("研究材料") { place.over = Place.Over.Materials(project.id) }
                        if (state.judgements.size == 1) PlainLink("研究框架与提问") {
                            place.over = Place.Over.Evidence(project.id, state.judgements.single().id, EvidencePage.RESEARCH)
                        }
                        if (state.judgements.size == 1) PlainLink("证据和资料") {
                            place.over = Place.Over.Evidence(project.id, state.judgements.single().id, EvidencePage.MATERIALS)
                        }
                    }
                }
                overview(state, place, file)
                if (state.isOnPhone) item("upload") { UploadRow(look.id) }
            }
            Side.Project.Part.JUDGEMENTS -> {
                if (state.judgements.isEmpty()) item("empty") { Inset { Note("尚未记录") } }
                items(state.judgements, { it.id }) { Judgement(state, it) { place.look(Side.Judgement(look.id, it.id)) } }
            }
            Side.Project.Part.FIGURES -> {
                if (state.figures.isEmpty()) item("empty") { Inset { Note("尚未记录") } }
                items(state.figures, { it.metric.id }) { FigureRow(state, it) }
            }
            Side.Project.Part.CALENDAR -> {
                if (state.days.isEmpty()) item("empty") { Inset { Note("尚未记录") } }
                items(state.days, { "${it.record.type} ${it.record.id}" }) { day ->
                    val open: (() -> Unit)? = when (day.record.type) {
                        "thesis" -> ({ place.look(Side.Judgement(look.id, day.record.id)) })
                        "task" -> ({ place.over = Place.Over.CloseTask(look.id, day.record.id) })
                        else -> null
                    }
                    LineRow(day.kind, dayText(day.date) + if (day.isDue) "，已到期" else "", day.title, open = open)
                }
            }
            Side.Project.Part.REPORTS -> {
                if (state.reports.isEmpty()) item("empty") { Inset { Note("尚未记录") } }
                items(state.reports, { it.id }) { report ->
                    val material = state.materials.firstOrNull { it.id == report.text("material") }
                    LineRow("报告", dayText(report.text("asOf")), report.text("title"), about = if (material?.readable == true) "" else if (state.isOnPhone) "原文不在这部手机上" else "原文不在服务上，或你无权查看",
                            open = if (material?.readable == true) ({ place.over = Place.Over.ProjectText(look.id, material.id, null) }) else null)
                }
            }
        }
    }
}

/** Records that the phone and the Mac each changed. The person says which version counts. */
private fun LazyListScope.clashes(state: ResearchFile.State, file: ResearchFile, clashes: List<ResearchFile.Clash>) {
    if (clashes.isEmpty()) return
    item("clashes title") { SectionTitle("手机和 Mac 都改过") }
    items(clashes, { "clash ${it.key}" }) { clash -> ClashRows(state, file, clash) }
}

@Composable
private fun ClashRows(state: ResearchFile.State, file: ResearchFile, clash: ResearchFile.Clash) = Wide {
    var problem by remember(clash.key) { mutableStateOf<String?>(null) }
    var isSaving by remember(clash.key) { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    problem?.let { Note(it) }
    clash.versions.forEachIndexed { index, version ->
        Column(Modifier.fillMaxWidth().padding(vertical = 10.dp), Arrangement.spacedBy(6.dp)) {
            val over = clash.overtaken
            Meta(if (over == null) "第${index + 1}版，${shortDay(version.at)}改的"
                 else (if ((index == 0) == over.lostOnMac) "Mac " else "手机") + "上改的，${shortDay(version.at)}" + (if (index == 1) "，现在显示的" else ""))
            Text(state.words(version).joinToString("\n"))
            if (state.project?.isOpen == true) PlainButton(if (isSaving) "正在保存…" else "保留这一版") {
                if (!isSaving) { isSaving = true; scope.launch { problem = file.settle(version, clash); isSaving = false } }
            }
        }
        HorizontalDivider(color = Spark.colors.rule)
    }
}

@Composable
private fun Judgement(state: ResearchFile.State, one: ResearchRecord, open: () -> Unit) {
    val next = one.text("nextReview")
    LineRow(ResearchWords.status(one.text("status")), if (next.isEmpty() || !state.isActive(one)) "" else dueText(next, state.today), one.text("statement"),
            about = state.proofs("thesis", one.id).size.let { if (it == 0) "" else "${it}条证据" }, open = open)
}

private fun LazyListScope.overview(state: ResearchFile.State, place: Place, file: ResearchFile) {
    fun fact(key: String, title: String, words: String) = item(key) { Wide { Column(Modifier.padding(vertical = 12.dp)) { Fact(title, words.ifEmpty { "尚未记录" }) }; HorizontalDivider(color = Spark.colors.rule) } }
    val confirmed = state.confirmed
    if (confirmed == null) fact("confirmed", "最近确认的判断", "") else item("confirmed") {
        Column { Wide { Meta("最近确认的判断", Modifier.padding(top = 12.dp)) }; Judgement(state, confirmed) { place.look(Side.Judgement(file.id, confirmed.id)) } }
    }
    fact("news", "此后的变化", if (confirmed != null && state.news.isEmpty()) "没有变化" else state.news.joinToString("，"))
    item("tasks title") { SectionTitle("待核实问题") }
    if (state.tasks.isEmpty()) item("no tasks") { Wide { Text("尚未记录") } }
    items(state.tasks, { "task ${it.id}" }) { task -> Entry(task.text("question"), detail = task.text("due").let { if (it.isEmpty()) "" else dayText(it) }) { place.over = Place.Over.CloseTask(file.id, task.id) } }
    fact("event", "下一事件", state.days.firstOrNull { it.record.type == "event" && it.date >= state.today }?.let { "${dayText(it.date)}，${it.title}" }.orEmpty())
    if (state.project?.hasDiary == true) {
        item("diary title") { SectionTitle("研究日记") }
        if (state.diary.isEmpty()) item("no diary") { Wide { Text("尚未记录") } }
        items(state.diary, { "diary ${it.id}" }) { one ->
            Wide { Column(Modifier.padding(vertical = 12.dp)) { Fact("${shortDay(one.at)}，${ResearchWords.actions[one.text("action")] ?: one.text("action")}", one.text("reason")) }; HorizontalDivider(color = Spark.colors.rule) }
        }
    }
}

/** Puts a project of this phone on the connected service, where there is one that takes it. */
@Composable
private fun UploadRow(project: String) {
    val research = research ?: return
    val name = research.targetName ?: return
    var done by remember(project, name) { mutableStateOf<Long?>(null) }
    var isKnown by remember(project, name) { mutableStateOf(false) }
    var asks by remember { mutableStateOf(false) }
    val sending = rememberSaving("没有传完")
    LaunchedEffect(project, name, sending.busy) { if (!sending.busy) { done = research.uploaded(project); isKnown = true } }
    if (!isKnown) return
    Wide {
        val day = done
        if (day != null) Meta("${shortDay(day)}已传到$name。以后两边各改各的，这部手机上的改动不会再传过去。", Modifier.padding(vertical = 14.dp)) else {
            sending.problem?.let { Text(it, Modifier.padding(top = 12.dp), Spark.colors.warm) }
            if (sending.busy) Meta("正在传到$name…", Modifier.padding(vertical = 14.dp)) else PlainButton("传到$name…") { asks = true }
        }
    }
    if (asks) Question({ asks = false }, { PlainButton("传到$name") { asks = false; sending.run({}) { research.upload(project) } } }, dismissButton = { PlainButton("取消") { asks = false } }, title = { Text("把这个项目传到$name？") },
                       text = { Text("判断、证据、待办、指标、日记和引用的原文会一起传上去，参与这个项目的人能读到原文。Mac 上添的条件、信号和研究对象不传。手机上的这一份保留，之后两边不再互相同步。") })
}

@Composable
private fun FigureRow(state: ResearchFile.State, figure: ResearchFile.Figure) = Wide {
    var isOpen by remember(figure.metric.id) { mutableStateOf(false) }
    Column((if (figure.values.size > 1) Modifier.clickable(onClickLabel = if (isOpen) "收起" else "展开各期", role = Role.Button) { isOpen = !isOpen } else Modifier).padding(vertical = 12.dp), Arrangement.spacedBy(6.dp)) {
        Text(figure.metric.text("name"), style = Spark.strongRow)
        if (figure.values.isEmpty()) Meta("尚未记录")
        for (one in if (isOpen) figure.values else figure.values.take(1)) Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(12.dp)) {
            Meta(one.period + if (one.text("confirmed") == "true") "" else "，未核对", Modifier.weight(1f))
            Text(state.value(one), fontWeight = FontWeight.Medium)
        }
        if (figure.values.size > 1 && !isOpen) Meta("共${figure.values.size}期")
    }
    HorizontalDivider(color = Spark.colors.rule)
}

/** One judgement with everything for and against it. */
@Composable
internal fun ColumnScope.JudgementPage(place: Place, look: Side.Judgement, back: () -> Unit) {
    val file = research?.let { remember(it, look.project) { it.file(look.project) } }
    SubTop("判断", back)
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    if (file == null || state == null) return Inset { Note("连接支持研究项目的服务后可以使用。") }
    LaunchedEffect(file) { file.load() }
    val scope = rememberCoroutineScope()
    var selected by look.selectedProof
    ResearchLines(file::load, look.rows) {
        state.problem?.let { item("problem") { Inset { if (state.isGone) Note(it) else Note(it, "重试") { scope.launch { file.load() } } } } }
        val project = state.project ?: return@ResearchLines run { if (state.problem == null) item("loading") { Inset { Working("正在读取…") } } }
        val one = state.record("thesis", look.id) ?: return@ResearchLines run { item("gone") { Inset { Note("这条判断已被删除。") } } }
        val next = one.text("nextReview")
        clashes(state, file, state.clashes.filter { it.versions.first().type == "thesis" && it.versions.first().id == one.id })
        item("head") {
            Wide {
                Meta(project.name, Modifier.padding(top = 10.dp))
                Text(one.text("statement"), Modifier.padding(top = 10.dp, bottom = 12.dp), style = Spark.heading)
                Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), Arrangement.spacedBy(2.dp)) {
                        Text(ResearchWords.status(one.text("status")), fontWeight = FontWeight.Medium)
                        Meta("下次复核：" + if (next.isEmpty() || !state.isActive(one)) "未设定" else if (next <= state.today) "今天" else dayText(next))
                    }
                    if (file.mayReview(one)) Pill("复核") { place.over = Place.Over.Review(look.project, look.id) }
                }
                if (place.kept?.let { it.project == file.id && it.id == one.id } == true)
                    Meta("保留理由已记入研究日记")
                if (Research.isOnPhone(file.id) && project.isOpen) {
                    PlainLink("证据和资料") { place.over = Place.Over.Evidence(file.id, one.id, EvidencePage.MATERIALS) }
                    History(file, one, look) { old -> place.over = Place.Over.Review(file.id, one.id, old, one.rev) }
                }
                if (!state.referencesAvailable(one.id)) Note("部分依据不可用，暂不能复核或恢复版本。")
                else if (project.isOpen && !file.mayReview(one)) Meta("由负责人或${state.name(one.text("owner"))}复核", Modifier.padding(top = 4.dp))
                HorizontalDivider(Modifier.padding(top = 12.dp), color = Spark.colors.rule)
                Column(Modifier.padding(vertical = 12.dp)) { Fact("最近确认", if (one.rev > 1) "${shortDay(one.at)}，${one.text("reason")}" else "尚未确认") }
            }
        }
        val proofs = state.proofs("thesis", one.id)
        item("proofs title") { ProofNavigator(proofs, file, selected, { selected = it }) { proof, material ->
            place.over = Place.Over.ProjectText(look.project, material, proof.place)
        } }
        if (proofs.any { it.link.id == selected }) item("proof actions") {
            BrainBlock {
                if (file.mayReview(one)) PlainLink("记录判断") { place.over = Place.Over.Review(file.id, one.id) }
                if (Research.isOnPhone(file.id)) PlainLink("查看全部材料") { place.over = Place.Over.Materials(file.id) }
            }
        }
        if (proofs.isEmpty()) item("no proofs") { Wide { Text("尚未记录"); Meta("阅读时选中文字，点「加入研究」。", Modifier.padding(top = 4.dp)) } }
        if (proofs.none { it.link.id == selected }) items(proofs, { it.link.id }) { proof -> ProofRow(file, proof) { place.over = Place.Over.ProjectText(look.project, it, proof.place) } }
    }
}

@Composable
private fun ProofNavigator(proofs: List<ResearchFile.Proof>, file: ResearchFile, selected: String?, select: (String?) -> Unit,
                           open: (ResearchFile.Proof, String) -> Unit) {
    val i = proofs.indexOfFirst { it.link.id == selected }
    SectionTitle("证据") {
        if (proofs.isNotEmpty()) PlainLink(if (i < 0) "逐条核对" else "全部证据") {
            select(if (i < 0) proofs.first().link.id else null)
        }
        Meta("${proofs.size}条")
    }
    if (i < 0) return
    val proof = proofs[i]
    BrainBlock {
        Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
            if (i > 0) PlainLink("上一条") { select(proofs[i - 1].link.id) } else Meta("上一条")
            Meta("${i + 1} / ${proofs.size}")
            if (i < proofs.lastIndex) PlainLink("下一条") { select(proofs[i + 1].link.id) } else Meta("下一条")
        }
    }
    key(proof.link.id) { ProofRow(file, proof) { open(proof, it) } }
}

@Composable
internal fun ProofRow(file: ResearchFile, proof: ResearchFile.Proof, open: (String) -> Unit) {
    val material = proof.material
    if (material?.readable != true) {
        Inset { Note("访问已变更，原文和摘录已隐藏。") }
        return
    }
    key(file, material.id, material.digest, proof.evidence.id, proof.evidence.rev) {
        val quote by produceState<String?>(null) { value = file.quote(proof).orEmpty() }
        val words = quote
        val relation = ResearchWords.relations[proof.relation] ?: proof.relation
        LineRow(relation, shortDay(proof.link.at),
            when { words == null -> "…"; words.isEmpty() -> material.title; else -> remember(words) { ArticleText.plain(words) } },
            quoted = !words.isNullOrEmpty(), isWarm = proof.relation == "opposes",
            about = listOfNotNull(material.title.takeUnless { words.isNullOrEmpty() }, proof.place.title).filter { it.isNotBlank() }.joinToString("，"),
            open = { open(material.id) })
    }
}

/** The stored text of a material, at the place that was quoted. */
@Composable
internal fun ProjectTextScreen(over: Place.Over.ProjectText, close: () -> Unit) {
    val file = research?.let { remember(it, over.project) { it.file(over.project) } }
    BackHandler(onBack = close)
    SheetFrame("原文", "返回", close) {
        if (file == null) return@SheetFrame Inset { Note("这份材料已不可用。") }
        ProjectPassage(file, over.material, over.position)
    }
}

internal class PassagePosition(val rows: androidx.compose.foundation.lazy.LazyListState = androidx.compose.foundation.lazy.LazyListState()) { var positioned = false }

@Composable
internal fun ColumnScope.ProjectPassage(file: ResearchFile, id: String, position: dev.sparkcloud.spark2.core.ResearchPlace?,
                                         list: PassagePosition? = null) {
    val current by file.state.collectAsStateWithLifecycle()
    val allowed = current.materials.firstOrNull { it.id == id && it.readable }
    if (allowed == null) return Inset { Note("访问已变更，原文和摘录已隐藏。") }
    key(file, id, allowed.digest) {
        val answer by produceState<ResearchFile.Result?>(null) { value = file.text(id) }
        val text = answer?.text
        if (text == null) { Inset { answer?.problem?.let { Note(it) } ?: Working("正在读取…") } } else {
            val parts = remember(text, position) { text.parts(position) }
            val chosen = remember(text, position) { text.quoted(position) }
            val saved = list ?: remember { PassagePosition() }
            val rows = saved.rows
            LaunchedEffect(saved) {
                if (!saved.positioned && chosen != null && chosen.first > 0) rows.scrollToItem(chosen.first + 1)
                saved.positioned = true
            }
            LazyColumn(Modifier.weight(1f).fillMaxWidth(), rows, PaddingValues(bottom = 40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                item { Wide { Text(text.title, Modifier.padding(vertical = 14.dp), style = Spark.heading) } }
                itemsIndexed(parts) { index, part ->
                    Wide {
                        val highlighted = chosen != null && index in chosen
                        val quote = if (highlighted) Modifier.background(Spark.colors.mark, RoundedCornerShape(8.dp))
                            .padding(horizontal = 10.dp, vertical = 8.dp) else Modifier
                        Column(Modifier.fillMaxWidth().padding(vertical = 7.dp).then(quote)) {
                            PlainArticle(part, Spark.body.copy(fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal))
                        }
                    }
                }
            }
        }
    }
}

// Changes

/** Runs a change that goes on when the page closes. Its words stay until the service has them. */
private class Saving(private val failed: String, private val start: (suspend () -> Unit) -> Unit, private val tell: (String) -> Unit) {
    /** Once the page has closed, another one may lie there. */
    var isShown = true
    var busy by mutableStateOf(false)
    var problem by mutableStateOf<String?>(null)
    fun run(done: () -> Unit, change: suspend () -> String?) {
        if (busy) return
        busy = true
        start { try { problem = change(); if (isShown) { if (problem == null) done() } else problem?.let { tell("$failed：$it") } } finally { busy = false } }
    }
}

@Composable
private fun rememberSaving(failed: String = "没有保存"): Saving {
    val session = session
    val context = LocalContext.current
    val saving = remember(session) { Saving(failed, { run -> session.work { run() } }) { tell(context, it) } }
    DisposableEffect(saving) { saving.isShown = true; onDispose { saving.isShown = false } }
    return saving
}

@Composable
private fun Saving.Bottom(title: String, enabled: Boolean = true, run: () -> Unit) {
    problem?.let { Text(it, color = Spark.colors.warm) }
    val label = if (busy) "正在保存…" else title
    if (Spark.colors.isCloudPalette) SaveButton(label, enabled && !busy, run)
    else PrimaryButton(label, enabled && !busy, run)
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun <T> Choices(title: String, all: Collection<T>, now: T?, name: (T) -> String, choose: (T) -> Unit) = Column {
    if (title.isNotEmpty()) Meta(title)
    FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) { all.forEach { one -> Choice(name(one), one == now) { choose(one) } } }
}

internal enum class Later(val title: String, val months: Long?) { MONTH("1个月后", 1), QUARTER("3个月后", 3), HALF("半年后", 6), NONE("不设定", null);
    fun day(today: String): LocalDate? = months?.let { (runCatching { LocalDate.parse(today) }.getOrNull() ?: LocalDate.now()).plusMonths(it) }
}

@Composable
internal fun NewProjectScreen(done: (String) -> Unit, close: () -> Unit) {
    val research = research
    var name by remember { mutableStateOf("") }
    var kind by remember { mutableStateOf(ResearchWords.kinds.keys.first()) }
    var onService by remember { mutableStateOf(false) }
    val saving = rememberSaving()
    val cancel = { if (!saving.busy) close() }
    BackHandler(onBack = cancel)
    CapturePanel("新建研究项目", cancel) {
        Field(name, { name = it }, "名称", hint = "名称")
        Choices("类型", ResearchWords.kinds.keys, kind, { ResearchWords.kinds.getValue(it) }) { kind = it }
        val service = session.connection.collectAsStateWithLifecycle().value
        val isTwo = remember(research, service) { research?.hasTwoPlaces == true }
        if (isTwo) {
            Choices("保存在", listOf(false, true), onService, { if (it) "连接的 ${service?.service?.title ?: "服务"}" else "这部手机" }) { onService = it }
            Meta(if (onService) "存在服务上，断开连接后手机上看不到。" else "只存在这部手机上，不会传给服务。卸载 Spark 会一起删掉。")
        } else Meta("存在这部手机上，不需要连接服务。卸载 Spark 会一起删掉。")
        var made = ""
        saving.Bottom("新建", research != null) { saving.run({ done(made) }) { research!!.create(name, kind, isTwo && onService).let { made = it.id.orEmpty(); it.problem } } }
    }
}

@Composable
private fun History(file: ResearchFile, one: ResearchRecord, look: Side.Judgement, restore: (ResearchRecord) -> Unit) {
    var showing by look.historyVisible
    PlainButton(if (showing) "收起版本记录" else "版本记录") { showing = !showing }
    if (!showing) return
    var attempt by remember(file, one.id, one.rev) { mutableStateOf(0) }
    val versions by produceState<List<ResearchRecord>?>(null, file, one.id, one.rev, attempt) {
        value = null
        if (attempt > 0) file.load()
        value = file.judgementHistory(one.id).orEmpty()
    }
    val records = versions ?: return Working("正在读取…")
    if (records.firstOrNull()?.rev != one.rev) {
        return Note("版本已变化或暂时无法读取。", "重试") { attempt++ }
    }
    var opened by look.expandedRevision
    for (record in records) {
        val current = record.rev == one.rev
        PlainButton("第${record.rev}版" + if (current) " · 当前" else "") {
            opened = if (opened == record.rev) null else record.rev
        }
        if (opened == record.rev) {
            Text(record.text("statement"), style = Spark.body)
            Meta(listOf(shortDay(record.at), record.text("reason")).filter { it.isNotBlank() }.joinToString(" · "))
            if (!current && file.mayReview(one)) PlainButton("恢复这版判断") { restore(record) }
        }
    }
}

/** Status, next day and reason are kept together. */
internal enum class ReviewAction(val title: String) {
    EDIT("复核判断"), KEEP("保留原判断"), DEFER("安排复核")
}

/** One draft per route. A refresh cannot silently rebase an edit on a newer judgement. */
internal class ReviewDraft(val base: Int, initial: String, initialStatus: String, rescheduling: Boolean, waiting: Boolean) {
    val status = mutableStateOf(initialStatus.ifEmpty { "pending" })
    val later = mutableStateOf(Later.QUARTER)
    val reason = mutableStateOf("")
    val statement = mutableStateOf(initial)
    val checking = mutableStateOf(false)
    val action = mutableStateOf(if (rescheduling) ReviewAction.DEFER else ReviewAction.EDIT)
    val schedule = mutableStateOf(if (waiting) ReviewSchedule.EVIDENCE else ReviewSchedule.TOMORROW)
    val keepReason = mutableStateOf("")
    val proof = mutableStateOf<String?>(null)
    val passages = mutableMapOf<String, PassagePosition>()
    val scrolls = mutableMapOf<Pair<ReviewAction, Boolean>, androidx.compose.foundation.ScrollState>()
    val range = mutableStateOf("")
    val timing = mutableStateOf<List<String>?>(null)
    val originalVersion = mutableStateOf<Int?>(null)
    val invalid = mutableStateOf(false)
}

@Composable
internal fun ReviewResearchScreen(over: Place.Over.Review, place: Place, close: () -> Unit) {
    val file = research?.let { remember(it, over.project) { it.file(over.project) } }
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    val one = state?.record("thesis", over.id)
    val saving = rememberSaving()
    val local = Research.isOnPhone(over.project)
    val tracking = trackStore()
    LaunchedEffect(file) { if (one == null) file?.load() }
    if (one == null) {
        BackHandler(onBack = close)
        Sheet("复核判断", "返回", close) { Note(state?.problem ?: "这条判断不可用。") }
        return
    }
    val form = over.form ?: ReviewDraft(over.expected ?: one.rev, over.restore?.text("statement") ?: one.text("statement"),
        one.text("status"), over.rescheduling, tracking.waiting(over.project, over.id)).also {
        it.originalVersion.value = over.restore?.rev
        over.form = it
    }
    var range by form.range
    var status by form.status
    var later by form.later
    var reason by form.reason
    var timing by form.timing
    val comparison = timing?.let { CycleComparison.from(it) }
    val explanation = CycleComparison.explanation(comparison, range, reason)
    var draft by form.statement
    var checking by form.checking
    var action by form.action
    var schedule by form.schedule
    var keepReason by form.keepReason
    var proofId by form.proof
    val available = form.base == one.rev && file.mayReview(one)
    val proofs = remember(state, available) { if (available) state.proofs("thesis", one.id) else emptyList() }
    val selected = proofs.firstOrNull { it.link.id == proofId }
    val back = {
        if (!saving.busy) when {
            proofId != null -> proofId = null
            checking -> checking = false
            action != ReviewAction.EDIT && !over.rescheduling -> action = ReviewAction.EDIT
            else -> close()
        }
    }
    BackHandler(onBack = back)
    val title = when { proofId != null -> "原文"; checking -> "确认新版本"; else -> action.title }
    val exit = if (checking || proofId != null || action != ReviewAction.EDIT) "返回" else "取消"
    val links: @Composable () -> Unit = {
        proofs.forEach { proof ->
            val material = proof.material?.takeIf { it.readable }
            SideLine(material?.title ?: "原文已撤回", ResearchWords.relations[proof.relation],
                isNow = proof.link.id == proofId, enabled = material != null) { proofId = proof.link.id }
        }
    }
    BrainDetail(place, title, exit, back, enabled = !saving.busy, sidebar = {
        SideTitle("核对原文")
        if (proofs.isEmpty()) Meta(if (available) "当前判断还没有关联原段。" else "判断或访问权限已变更。")
        links()
    }) {
        if (!available) return@BrainDetail Inset { Note("判断已变化或无法编辑，请重新打开。") }
        if (proofId != null) {
            if (selected?.material?.readable != true) Inset { Note("访问已变更，原文和摘录已隐藏。") }
            else key(selected.link.id, selected.material?.digest) {
                ProjectPassage(file, selected.material!!.id, selected.place, form.passages.getOrPut(selected.link.id) { PassagePosition() })
            }
            return@BrainDetail
        }
        val scroll = form.scrolls.getOrPut(action to checking) { androidx.compose.foundation.ScrollState(0) }
        Column(Modifier.fillMaxWidth().verticalScroll(scroll).padding(horizontal = Blue.margin, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp)) {
            if ((place.shape != Shape.OPEN || !place.aside) && proofs.isNotEmpty()) {
                SideTitle("核对原文")
                links()
            }
            val next = if (status in listOf("refuted", "retired")) null else later.day(state.today)
            if (action != ReviewAction.EDIT) {
                val keep = action == ReviewAction.KEEP
                Meta("第${one.rev}版 · ${ResearchWords.status(one.text("status"))}")
                Text(one.text("statement"), style = brainHeadline(place))
                Meta(if (keep) "只记录到研究日记，保留原判断和复核日期。" else "只更改下次复核日期。")
                if (keep) {
                    LimitedField(keepReason, { keepReason = it }, "暂时保留的理由", "理由", 2000)
                    saving.Bottom("确认保留", keepReason.isNotBlank()) {
                        saving.run({ place.kept = over; close() }) { file.keepJudgement(one, keepReason) }
                    }
                } else {
                    Choices("何时再检查这项判断？", ReviewSchedule.entries, schedule, { it.label }) { schedule = it }
                    val date = schedule.date(state.reviewDay())
                    Meta(date?.let { "下次复核 · $it" } ?: "在本机等待新证据，取消日期提醒。")
                    saving.Bottom("确认暂缓") {
                        saving.run({
                            place.reminder = Place.Over.Review(over.project, one.id, rescheduling = true)
                            close()
                        }) { tracking.schedule(file, over.project, one, date) }
                    }
                }
                return@Column
            }
            if (checking) {
                Meta("当前判断")
                Text(one.text("statement"), style = Spark.body)
                Meta("修订后 · 第${one.rev + 1}版")
                Text(draft.trim(), style = brainHeadline(place))
                Meta("测量范围 · " + range.trim().ifEmpty { "未另行指定" })
                comparison?.let { CycleChart(it) }
                Meta("理由 · " + reason.trim())
                Meta(listOfNotNull(ResearchWords.status(status), next?.toString() ?: "不设复核日期").joinToString(" · "))
                saving.Bottom("保存新版本") { saving.run({ tracking.reviewed(over.project, one)
                    if (place.reminder?.let { it.project == over.project && it.id == one.id } == true) place.reminder = null
                    close() }) { file.review(one, status, next, explanation, if (local) draft else null) } }
                return@Column
            }
            if (local) {
                if (timing == null && form.originalVersion.value == null) {
                    CycleComparison.read(one.text("reason"))?.let {
                        if (draft == one.text("statement")) Text(draft, style = Spark.heading, maxLines = 3, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis)
                        Meta("当前版本 · " + it.scope)
                        CycleChart(it.chart)
                    }
                }
                if (timing == null && range.isBlank() && form.originalVersion.value == null && draft == one.text("statement") && reason.isBlank() && status == one.text("status") && state.isActive(one)) {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        if (state.project?.hasDiary == true) PlainButton("保留原判断") { action = ReviewAction.KEEP }
                        PlainButton("安排复核") { action = ReviewAction.DEFER }
                    }
                }
                form.originalVersion.value?.let { Meta("取自第${it}版，仅恢复判断文字，保存后保留所有旧版。") }
                if (draft != one.text("statement")) {
                    Meta("原判断 · 第${one.rev}版")
                    Text(one.text("statement"), style = Spark.body)
                    Meta("候选判断")
                }
                LimitedField(draft, { draft = it }, "判断", "判断", 2000)
            } else Text(one.text("statement"), fontWeight = FontWeight.Medium)
            Choices("状态，目前为${ResearchWords.status(one.text("status"))}", ResearchWords.statuses.keys, status, { ResearchWords.status(it) }) { status = it }
            if (status !in listOf("refuted", "retired")) Choices("下次复核", Later.entries, later, { it.title }) { later = it }
            if (local) LimitedField(range, { range = it }, "测量范围（可选）", "测量范围", 300)
            if (local) {
                if (timing == null) PlainLink("添加计时对照") { timing = List(CycleComparison.Field.entries.size) { "" } }
                else timing?.let { values ->
                    Meta("填写同一范围内每轮平均小时数。其他包括排队、重试和验收。")
                    CycleComparison.Field.entries.forEachIndexed { index, label ->
                        LimitedField(values[index], { value ->
                            timing = timing?.mapIndexed { i, old -> if (index == i) value else old }
                        }, label.label, "${label.label}（小时）", 10)
                    }
                    comparison?.let { CycleChart(it) }
                    PlainLink("移除计时对照") { timing = null }
                }
            }
            LimitedField(reason, { reason = it }, "理由", "理由", 2000)
            val problem = when {
                timing != null && range.isBlank() -> "请填写两个方案共同的测量范围。"
                timing != null && range.trim().lines().size != 1 -> "请用一行说明测量范围。"
                timing != null && comparison == null -> "请填写四个非负小时数，最多三位小数，每个方案的总时长应大于零。"
                local && draft.isBlank() -> "请填写判断。"
                reason.isBlank() -> "请写下理由。"
                explanation.codePointCount(0, explanation.length) > 2000 -> "测量范围和理由合计最多2000字。"
                else -> null
            }
            if (form.invalid.value && problem != null) Note(problem)
            PlainButton("核对新版本") {
                form.invalid.value = problem != null
                if (problem == null) checking = true
            }
        }
    }
}

@Composable
internal fun CloseTaskScreen(over: Place.Over.CloseTask, close: () -> Unit) {
    val file = research?.let { remember(it, over.project) { it.file(over.project) } }
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    val one = state?.record("task", over.id)
    var result by remember { mutableStateOf("") }
    val saving = rememberSaving()
    BackHandler(onBack = close)
    Sheet("待办", "关闭", close) {
        if (one == null) return@Sheet Note(state?.problem ?: "这条待办不可用。")
        Text(one.text("question"), fontWeight = FontWeight.Medium)
        if (one.text("evidence").isNotEmpty()) Fact("需要的证据", one.text("evidence"))
        Meta("责任人：${state.name(one.text("owner"))}" + one.text("due").let { if (it.isEmpty()) "" else "，${dayText(it)}到期" })
        if (state.project?.isOpen != true) return@Sheet
        LimitedField(result, { result = it }, "处理结果", "处理结果", 2000)
        saving.Bottom("完成") { saving.run(close) { file.closeTask(one, result) } }
    }
}

@Composable
internal fun AddRecordScreen(over: Place.Over.AddRecord, close: () -> Unit) {
    val file = research?.let { remember(it, over.project) { it.file(over.project) } }
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    var words by remember { mutableStateOf("") }
    var later by remember { mutableStateOf(if (over.kind == Place.Over.AddRecord.Kind.TASK) Later.NONE else Later.MONTH) }
    var action by remember { mutableStateOf("") }
    val saving = rememberSaving()
    BackHandler(onBack = close)
    Sheet(over.kind.title, "取消", close) {
        val project = state?.project ?: return@Sheet Note(state?.problem ?: "项目不可用。")
        when (over.kind) {
            Place.Over.AddRecord.Kind.JUDGEMENT -> {
                LimitedField(words, { words = it }, "判断", "可以检验的陈述", 2000)
                Choices("下次复核", Later.entries, later, { it.title }) { later = it }
                saving.Bottom("保存") { saving.run(close) { file.addJudgement(words, later.day(state.today)) } }
            }
            Place.Over.AddRecord.Kind.TASK -> {
                LimitedField(words, { words = it }, "待办", "要核实的问题", 2000)
                Choices("期限", Later.entries, later, { it.title }) { later = it }
                saving.Bottom("保存") { saving.run(close) { file.addTask(words, later.day(state.today)) } }
            }
            Place.Over.AddRecord.Kind.DIARY -> {
                val chosen = action.ifEmpty { project.actions.first() }
                Choices("结论", project.actions, chosen, { ResearchWords.actions[it] ?: it }) { action = it }
                LimitedField(words, { words = it }, "内容", "内容", 8000)
                Meta("日记保存后不能修改。")
                saving.Bottom("保存") { saving.run(close) { file.addDiary(words, chosen) } }
            }
            Place.Over.AddRecord.Kind.FIGURE -> FigureForm(file, state, saving, close)
        }
    }
}

@Composable
private fun FigureForm(file: ResearchFile, state: ResearchFile.State, saving: Saving, close: () -> Unit) {
    var metric by remember { mutableStateOf(state.figures.firstOrNull()?.metric?.id.orEmpty()) }
    var name by remember { mutableStateOf("") }
    var unit by remember { mutableStateOf("") }
    var value by remember { mutableStateOf("") }
    var type by remember { mutableStateOf("quarter") }
    var steps by remember { mutableStateOf(0) }
    var isChecked by remember { mutableStateOf(false) }
    var correction by remember { mutableStateOf("") }
    val chosen = state.record("metric", metric)
    val today = runCatching { LocalDate.parse(state.today) }.getOrNull() ?: LocalDate.now()
    val period = remember(type, steps, today) { ResearchPeriod.last(type, today).stepped(steps) }
    if (state.figures.isNotEmpty()) Choices("指标", state.figures.map { it.metric.id } + "", metric, { id -> if (id.isEmpty()) "新指标" else state.record("metric", id)?.text("name").orEmpty() }) { metric = it }
    if (chosen == null) {
        Field(name, { name = it }, "指标名称", hint = "指标名称")
        Field(unit, { unit = it }, "单位", hint = "单位，例如 % 或 亿元")
    }
    Choices("期间", ResearchWords.periods.keys, type, { ResearchWords.periods.getValue(it) }) { type = it; steps = 0 }
    Row(Modifier.fillMaxWidth(), Arrangement.SpaceBetween, Alignment.CenterVertically) {
        PlainButton("前一期") { steps -= 1 }
        Text(period.title, fontWeight = FontWeight.Medium)
        PlainButton("后一期") { steps += 1 }
    }
    Field(value, { value = it }, "数值", hint = "数值" + (chosen?.text("unit")?.let { "（$it）" } ?: ""), keyboard = KeyboardOptions(keyboardType = KeyboardType.Decimal))
    val old = chosen?.let { file.figure(it, period) }
    if (old != null) {
        Text(SparkText.spaced("这一期已录入", "${state.value(old)}，保存后更正。"), color = Spark.colors.warm)
        LimitedField(correction, { correction = it }, "更正原因", "更正原因", 2000)
    }
    Toggle("已核对原文", "只有核对过的数值参与条件计算。", isChecked) { isChecked = it }
    saving.Bottom("保存") { saving.run(close) { file.addFigure(chosen, name, unit, value, period, isChecked, correction) } }
}

/** Puts words of an article for or against a judgement, and comes back to the article. */
@Composable
internal fun GatherScreen(over: Place.Over.Gather, add: (String) -> Unit, close: () -> Unit) {
    val context = LocalContext.current
    val research = research
    BackHandler(onBack = close)
    Sheet("加入研究", "取消", close) {
        if (research == null) return@Sheet Note("连接支持研究项目的服务后可以使用。")
        val list by research.state.collectAsStateWithLifecycle()
        LaunchedEffect(research) { research.load() }
        Text(over.passage.words, Modifier.background(Spark.colors.mark), maxLines = 8, overflow = TextOverflow.Ellipsis)
        val projects = list.projects?.filter { it.isOpen } ?: return@Sheet if (list.problem == null) Working("正在读取…") else Note(list.problem!!)
        if (projects.isEmpty()) return@Sheet Note("还没有可以加入的项目。", "新建研究项目") { add("") }
        var project by remember { mutableStateOf(projects.first().id) }
        val id = projects.firstOrNull { it.id == project }?.id ?: projects.first().id
        Choices("项目", projects.map { it.id }, id, { one -> projects.first { it.id == one }.name + if (research.hasTwoPlaces && Research.isOnPhone(one)) "（这部手机）" else "" }) { project = it }
        val page by over.page.state.collectAsStateWithLifecycle()
        val source = remember(over, research, id, page.document) { research.source(over.page, id) }
            ?: return@Sheet Note(if (Research.isOnPhone(id)) "只能加入属于你的文章。" else "只能加入属于你、并且已经同步到服务的文章。")
        val file = remember(research, id) { research.file(id) }
        val state by file.state.collectAsStateWithLifecycle()
        LaunchedEffect(file) { file.load() }
        state.problem?.let { return@Sheet Note(it) }
        if (!state.loaded) return@Sheet Working("正在读取…")
        val all = state.judgements.filter(state::isActive)
        if (all.isEmpty()) return@Sheet Note("项目里还没有判断。", "新增判断") { add(id) }
        var thesis by remember(id) { mutableStateOf(all.first().id) }
        var relation by remember { mutableStateOf("supports") }
        val chosen = all.firstOrNull { it.id == thesis } ?: all.first()
        Column {
            Meta("判断")
            all.forEach { one ->
                Row(Modifier.fillMaxWidth().selectable(one.id == chosen.id, role = Role.RadioButton) { thesis = one.id }.heightIn(min = 52.dp).padding(vertical = 8.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Text(one.text("statement"), Modifier.weight(1f), fontWeight = if (one.id == chosen.id) FontWeight.Medium else FontWeight.Normal)
                    if (one.id == chosen.id) Icon(painterResource(R.drawable.check), null, Modifier.size(18.dp), Spark.colors.accent)
                }
                HorizontalDivider(color = Spark.colors.rule)
            }
        }
        Segments(ResearchWords.relations.keys.toList(), relation, { ResearchWords.relations.getValue(it) }) { relation = it }
        Meta(if (state.others) "加入后，项目的其他参与人可以阅读这篇文章的全文。" else if (state.isOnPhone) "这篇文章现在的全文会存进项目。" else "服务会把这篇文章的全文存进项目。")
        val saving = rememberSaving()
        saving.Bottom("加入") { saving.run({ close(); tell(context, "已加入研究") }) { file.addEvidence(source, over.section, over.passage.paragraphs, over.passage.words.takeIf { over.passage.isOne }.orEmpty(), chosen, relation) } }
    }
}

@Composable
internal fun QuickReviewPanel(place: Place, over: Place.Over.QuickReview) {
    val close = { place.over = null }
    BackHandler(onBack = close)
    val agenda = research?.state?.collectAsStateWithLifecycle()?.value?.reviews.orEmpty()
    val current = agenda.any { it.first.id == over.project && it.second == over.due }
    CapturePanel("复核我的判断", close) {
        if (current) {
            Text(over.due.label, style = Spark.body)
            listOf("仍然成立", "有待验证", "不再成立").forEach { choice ->
                HorizontalDivider(color = Spark.colors.rule)
                PlainButton(choice) { place.verdict = over to choice; close() }
            }
            Meta("只在本次复盘中记录你的选择。")
        } else Note("判断已更新，请返回重新打开。")
    }
}

@Composable
internal fun ReviewReminder(place: Place) {
    val request = place.reminder ?: return
    val file = research?.file(request.project) ?: return
    val state by file.state.collectAsStateWithLifecycle()
    val one = state.record("thesis", request.id) ?: return
    if (!file.mayReview(one) || !state.isActive(one) || one.text("nextReview") <= state.today) return
    BrainBlock {
        BrainLine("已暂缓", "改期") { place.over = request }
        Text(one.text("statement"), style = Spark.body)
        Meta("下次复核 · " + one.text("nextReview"))
    }
}
