package dev.sparkcloud.spark2

import dev.sparkcloud.spark2.core.CycleComparison

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*

enum class EvidencePage(val title: String) {
    CHANGE("变化详情"), RESEARCH("研究"), MATERIALS("材料"), REPORT("报告")
}

internal enum class ReportPart(val title: String) { SUMMARY("摘要"), INSIGHTS("洞见"), FULL("全文") }

internal class EvidencePosition(initial: EvidencePage) {
    val section = mutableStateOf(initial)
    val part = mutableStateOf(ReportPart.SUMMARY)
    val source = mutableStateOf<String?>(null)
    val wideMenu = mutableStateOf(true)
    val phoneMenu = mutableStateOf(false)
    val passages = mutableMapOf<String, PassagePosition>()
    val rail = LazyListState()
    val lists = mutableMapOf<String, LazyListState>()
    var report: Pair<String, Int>? = null
}

@Composable
internal fun EvidenceScreen(place: Place, route: Place.Over.Evidence) {
    val study = research
    val file = remember(study, route.project) { study?.file(route.project) }
    val state = file?.state?.collectAsStateWithLifecycle()?.value
    val position = route.position
    var section by position.section
    var part by position.part
    var source by position.source
    val wide = LocalConfiguration.current.screenWidthDp >= 700
    var menu by if (wide) position.wideMenu else position.phoneMenu
    val passages = position.passages
    val positions = position.lists
    val inquiry = place.inquiry(route.project, route.thesis)
    val close = {
        when {
            menu && !wide -> menu = false
            source != null -> source = null
            section == EvidencePage.RESEARCH && inquiry.handlesBack -> inquiry.back()
            section != route.section -> section = route.section
            else -> place.over = null
        }
    }
    BackHandler(onBack = close)
    LaunchedEffect(file) { file?.load() }
    BrainDetail(place, if (source != null) "原文" else section.title, "返回", close, {
        if (source != null || wide) PlainLink(if (menu) "收起关联" else "关联") { menu = !menu }
    }, rail = wide && menu, toggle = { menu = !menu }) {
        val one = state?.record("thesis", route.thesis)
        if (file == null || state == null || one == null) {
            Inset { Note(state?.problem ?: if (state?.loading == true) "正在读取…" else "这条判断不可用。") }
            return@BrainDetail
        }
        val proofs = remember(state, one) { state.proofs("thesis", one.id) }
        val judgement = {
            place.over = null
            place.look(Side.Judgement(file.id, one.id))
        }
        val report = position.report ?: state.reports.firstOrNull()?.let { it.id to it.rev }?.also { position.report = it }
        val selected = proofs.firstOrNull { it.link.id == source }
        val display: (ResearchFile.Proof) -> Unit = { source = it.link.id; menu = wide }
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val rail: @Composable (Modifier) -> Unit = { modifier ->
                LaunchedEffect(source, proofs.size, wide, menu) {
                    val index = proofs.indexOfFirst { it.link.id == source }
                    if (index >= 0 && position.rail.layoutInfo.visibleItemsInfo.none { it.key == source })
                        position.rail.scrollToItem(index + 1)
                }
                LazyColumn(modifier.padding(horizontal = 18.dp), state = position.rail,
                    contentPadding = PaddingValues(bottom = if (wide) railBottom() else 0.dp)) {
                    if (source == null && section == EvidencePage.REPORT) {
                        item {
                            SideTitle("当前主题")
                            Text(state.project?.name.orEmpty(), style = Spark.body)
                            HorizontalDivider(Modifier.padding(vertical = 14.dp), color = Spark.colors.rule)
                            SideTitle("研究档案")
                            SideLine("研究材料", "${proofs.size} 条引用") { section = EvidencePage.MATERIALS }
                            SideLine("判断与版本记录", run = judgement)
                            HorizontalDivider(Modifier.padding(vertical = 14.dp), color = Spark.colors.rule)
                        }
                    }
                    item { SideTitle(if (section == EvidencePage.REPORT) "当前判断的原段" else "关联原段") }
                    items(proofs, key = { it.link.id }) { proof ->
                        val material = proof.material?.takeIf { it.readable }
                        SideLine(material?.title ?: "原文已撤回", ResearchWords.relations[proof.relation],
                            isNow = proof.link.id == source, enabled = material != null) { display(proof) }
                    }
                }
            }
            Row(Modifier.fillMaxSize()) {
                Column(Modifier.weight(1f).padding(bottom = LocalDetailFoot.current)) {
                    when {
                        menu && !wide -> rail(Modifier.fillMaxSize())
                        source != null -> {
                            if (selected?.material?.readable != true) Inset { Note("访问已变更，原文和摘录已隐藏。") }
                            else key(selected.link.id, selected.material?.digest) {
                                ProjectPassage(file, selected.material!!.id, selected.place,
                                    passages.getOrPut(selected.link.id) { PassagePosition() })
                            }
                        }
                        else -> {
                            BrainBlock {
                                if (section == EvidencePage.REPORT) {
                                    Text(state.project?.name.orEmpty(), Modifier.padding(vertical = 10.dp), style = brainHeadline(place))
                                } else BrainLine(state.project?.name.orEmpty())
                                Row(Modifier.horizontalScroll(rememberScrollState()), Arrangement.spacedBy(18.dp)) {
                                    EvidencePage.entries.forEach { entry -> BrainTab(entry.title, entry == section) { section = entry } }
                                }
                                if (section == EvidencePage.REPORT) {
                                    HorizontalDivider(color = Spark.colors.rule)
                                    Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 16.dp), Arrangement.spacedBy(16.dp)) {
                                        ReportPart.entries.forEach { entry -> Choice(entry.title, entry == part) { part = entry } }
                                    }
                                }
                            }
                            val list = positions.getOrPut(if (section == EvidencePage.REPORT) "report/${part.name}" else section.name) { LazyListState() }
                            LazyColumn(Modifier.fillMaxSize(), list, contentPadding = PaddingValues(bottom = 48.dp)) {
                                item {
                                    BrainBlock {
                                        when (section) {
                                            EvidencePage.RESEARCH -> InquiryPanel(file, one, inquiry, proofs, state.referencesAvailable(one.id), display)
                                            EvidencePage.CHANGE -> {
                                                Meta(ResearchWords.status(one.text("status")))
                                                Text(one.text("statement"), style = brainHeadline(place))
                                                val reason = one.text("reason")
                                                val comparison = CycleComparison.read(reason)
                                                if (comparison != null) CycleChart(comparison.chart, barHeight = 29.dp)
                                                val detail = comparison?.detail ?: reason
                                                if (detail.isNotBlank()) Text(detail, style = Spark.body)
                                                if (!state.referencesAvailable(one.id)) Note("引用访问已变更，暂不能复核。")
                                                if (file.mayReview(one)) PlainLink("复核判断") {
                                                    place.over = Place.Over.Review(file.id, one.id)
                                                }
                                            }
                                            EvidencePage.MATERIALS -> {
                                                BrainLine("研究材料", if (state.isOnPhone && state.project?.isOpen == true) "从书架选材" else null) {
                                                    place.over = Place.Over.Materials(file.id, back = route)
                                                }
                                                Text(one.text("statement"), style = Spark.body)
                                                Meta("共 ${proofs.size} 条引用 · 按判断列出，来源独立性未核实")
                                            }
                                            EvidencePage.REPORT -> ProjectReport(file, state, part, report)
                                        }
                                    }
                                }
                                if (section == EvidencePage.REPORT) {
                                    item {
                                        BrainBlock {
                                            HorizontalDivider(Modifier.padding(vertical = 16.dp), color = Spark.colors.rule)
                                            BrainLine("当前判断")
                                            Text(one.text("statement"), style = Spark.body)
                                            Meta("下方原段来自当前判断，报告引用关系待核对。")
                                        }
                                    }
                                }
                                if (section == EvidencePage.RESEARCH) return@LazyColumn
                                if (proofs.isEmpty()) item { Inset { Meta("尚未添加证据。请在原文选段后加入研究。") } }
                                items(proofs, key = { it.link.id }) { proof ->
                                    ProofRow(file, proof) { display(proof) }
                                }
                                item { BrainBlock { PlainLink("查看判断与版本记录", judgement) } }
                            }
                        }
                    }
                }
                if (wide && menu) {
                    VerticalDivider(color = Spark.colors.rule)
                    rail(Modifier.width(detailRailWidth))
                }
            }
        }
    }
}

@Composable
private fun ProjectReport(file: ResearchFile, state: ResearchFile.State, part: ReportPart, chosen: Pair<String, Int>?) {
    val report = state.reports.firstOrNull { it.id == chosen?.first && it.rev == chosen.second }
    if (report == null) return Meta(if (chosen == null) "这个项目还没有生成研究报告。" else "报告版本已更新，请重新进入。")
    val material = state.materials.firstOrNull { it.id == report.text("material") && it.readable }
    if (material == null) return Note("报告正文不可用，或访问权限已变更。")
    key(file, report.id, report.rev, material.id, material.digest) {
        val result by produceState<ResearchFile.Result?>(null) { value = file.text(material.id) }
        val text = result?.text
        Meta("研究报告 · 第 ${report.rev} 版")
        Meta("未提供签发状态，请结合原段核对。")
        Text(report.text("title"), Modifier.padding(vertical = 12.dp), style = Spark.heading)
        if (text == null) {
            Meta(result?.problem ?: "正在读取…")
        } else {
            val body = remember(text, part) {
                when (part) {
                    ReportPart.SUMMARY -> text.summary.ifBlank { "此报告尚无摘要。" }
                    ReportPart.INSIGHTS -> text.insights().ifBlank { "此报告未单列洞见。" }
                    ReportPart.FULL -> text.body
                }
            }
            PlainArticle(body, Spark.body.copy(fontFamily = readingQuoteFamily(), fontWeight = FontWeight.Normal))
        }
    }
}
