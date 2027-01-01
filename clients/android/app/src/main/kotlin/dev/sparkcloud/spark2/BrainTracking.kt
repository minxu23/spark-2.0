package dev.sparkcloud.spark2

import android.content.SharedPreferences
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.*
import java.time.*
import java.time.format.DateTimeFormatter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

enum class TrackPage(val title: String) {
    FOLLOW("我的关注"), SETTINGS("跟踪设置"), CHECKS("检查记录"), DISCOVER("新线索"), DUE("待核项")
}

@Composable internal fun trackStore(): Tracking {
    val app = LocalContext.current.applicationContext
    val prefs = remember(app) { app.getSharedPreferences(TrackingAlarm.STORE, 0) }
    var change by remember { mutableIntStateOf(0) }
    DisposableEffect(prefs) {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> change++ }
        prefs.registerOnSharedPreferenceChangeListener(listener)
        onDispose { prefs.unregisterOnSharedPreferenceChangeListener(listener) }
    }
    return remember(prefs, change) { Tracking(prefs) }
}

internal class Tracking(private val prefs: SharedPreferences) {
    fun flag(key: String, default: Boolean = false) = prefs.getBoolean(key, default)
    fun toggle(key: String, value: Boolean) = prefs.edit().putBoolean(key, value).apply()
    fun value(key: String, default: String) = prefs.getString(key, default) ?: default
    fun set(key: String, value: String) = prefs.edit().putString(key, value).apply()
    val topics get() = prefs.getStringSet("topics", emptySet()).orEmpty()
    fun add(topic: String) = prefs.edit().putStringSet("topics", topics + topic).apply()
    fun paused(id: String) = flag("paused/$id")
    fun time(key: String, default: String): LocalTime = runCatching { LocalTime.parse(value(key, default)) }
        .getOrElse { LocalTime.parse(default) }
    val plan get() = TrackingPlan(value("frequency", "每日"), time("time", "07:30"),
        DayOfWeek.entries.find { it.name == value("weekday", "") } ?: DayOfWeek.MONDAY)
    val start get() = time("from", "22:00")
    val end get() = time("to", "07:00")
    fun quiet(at: LocalTime) = quietAt(at, start, end)
    fun nextReminder(now: ZonedDateTime) = plan.nextReminder(now, start, end)
    fun scheduled() = prefs.contains("nextReminder")
    fun quietHours(from: LocalTime, to: LocalTime) {
        require(from != to)
        prefs.edit().putString("from", from.toString()).putString("to", to.toString()).apply()
    }
    fun schedule(day: DayOfWeek, time: LocalTime) {
        prefs.edit().putString("time", time.toString()).putString("weekday", day.name).apply()
    }
    fun lessKey(item: ShelfItem) = "less/" + (item.source?.ifBlank { null } ?: item.id)
    fun allows(item: ShelfItem) = flag("personal", true) && (!flag("stars") || item.starred == true) &&
        !flag(lessKey(item))
    fun discovery(items: List<ShelfItem>): ShelfItem? {
        val terms = topics.filterNot { flag("off/$it") }
        return items.firstOrNull { item -> item.away == null && allows(item) &&
            (terms.any { item.title.contains(it, true) || item.summary.orEmpty().contains(it, true) }) }
    }

    fun waiting(project: String, id: String) = prefs.contains("wait/$project/$id")
    fun baseline(project: String, id: String) = prefs.getInt("wait/$project/$id", -1)
    fun reviewed(project: String, one: ResearchRecord) {
        if (!Research.isOnPhone(project)) return
        prefs.edit().remove("wait/$project/${one.id}").putString("review/$project/${one.id}", "${LocalDate.now()}/${one.rev + 1}").apply()
    }
    fun result(project: String, id: String) = value("review/$project/$id", "")
        .takeIf { it.startsWith("${LocalDate.now()}/") }?.substringAfter('/')?.toIntOrNull()
    private val keys = prefs.all
    fun watching(project: String) = keys.any { (key, value) -> key.startsWith("wait/$project/") ||
        (key.startsWith("review/$project/") && value.toString().startsWith("${LocalDate.now()}/")) }

    suspend fun schedule(file: ResearchFile, project: String, one: ResearchRecord, date: LocalDate?): String? {
        val key = "wait/$project/${one.id}"
        val before = baseline(project, one.id)
        fun restore() {
            if (before < 0) prefs.edit().remove(key).apply()
            else prefs.edit().putInt(key, before).apply()
        }
        if (date == null) {
            val seq = file.state.value.proofs("thesis", one.id).maxOfOrNull { it.link.seq } ?: 0
            if (!withContext(Dispatchers.IO) { prefs.edit().putInt(key, seq).commit() }) {
                restore()
                return "等待条件未能保存，复核日期未更改。"
            }
        }
        val error = file.reschedule(one, date)
        if (date == null && error != null) restore()
        if (date != null && error == null) prefs.edit().remove(key).apply()
        return error
    }
}

private fun Long.localTime() = Instant.ofEpochSecond(this).atZone(ZoneId.systemDefault())
@Composable internal fun TrackingToday(place: Place, session: MobileSession, store: Tracking, items: List<ShelfItem>, hasHeadline: Boolean) {
    val state = research?.state?.collectAsStateWithLifecycle()?.value
    val subs = session.subscriptions
    val sources = subs?.state?.collectAsStateWithLifecycle()?.value
    val active = sources?.feeds.orEmpty().filterNot { it.paused }
    val tasks = state?.tasks.orEmpty().sortedWith(compareByDescending<Pair<ResearchAgenda, ResearchDue>> { it.second in it.first.due }
        .thenByDescending { (project, one) -> store.flag("task/${project.id}/${one.id}") })
    val task = tasks.isNotEmpty()
    val overdue = tasks.firstOrNull()?.let { it.second in it.first.due } == true
    val now = ZonedDateTime.now()
    val window = store.plan.window(now)
    val watched = state?.projects.orEmpty().filter { Research.isOnPhone(it.id) && store.watching(it.id) }
    val lead = store.discovery(items)
    fun show(page: TrackPage) { place.tracker = Place.Tracker(page) }
    watched.forEach {
        key(it.id) { TrackingReminder(place, store, it) }
    }
    BrainBlock {
        BrainLine(if (hasHeadline) "关注与检查" else if (task || active.isNotEmpty()) "今日简报" else "关注管理", "我的关注") { show(TrackPage.FOLLOW) }
        if (task) {
            Meta(if (overdue) "到期未决" else "即将到期")
            Text(tasks.first().second.label.ifBlank { tasks.first().first.name }, style = brainHeadline(place))
            PlainLink("查看待核项") { show(TrackPage.DUE) }
        }
        if (sources != null && (active.isNotEmpty() || sources.problem != null || sources.damaged > 0)) {
            val count = active.count { it.checkedSince(window, now.toEpochSecond()) }
            val missing = !sources.loaded || count < active.size || sources.problem != null || sources.damaged > 0
            // What a source brings goes to the shelf at once. Only what could not be stored still waits.
            val pending = active.sumOf { subs.candidates(it).size }
            val fresh = window?.let { since -> active.count { (it.arrived ?: 0) >= since } } ?: 0
            val title = when {
                sources.progress != null -> "正在检查来源"
                missing -> "检查未完成"
                window == null -> "手动检查"
                pending > 0 -> "有 $pending 篇待选资料"
                fresh > 0 -> "$fresh 个来源有新内容"
                task || state?.reviews?.isNotEmpty() == true || lead != null || watched.isNotEmpty() || state?.loading == true || state?.problem != null -> "已检查"
                else -> "已检查的来源暂无新内容"
            }
            Text(title, style = brainHeadline(place))
            Meta("已核对 $count / ${active.size} 个来源")
            if (sources.damaged > 0) Note("有 ${sources.damaged} 个来源无法读取。")
            sources.problem?.let { Note(it) }
            if (missing) active.firstOrNull { it.failure != null }?.let { Meta("${it.title} · ${it.failure}") }
            PlainLink(if (missing && window != null) "补查来源" else "查看检查记录") { show(TrackPage.CHECKS) }
        }
        if (lead != null) {
            BrainLine(lead.title, "新线索") { place.tracker = Place.Tracker(TrackPage.DISCOVER, lead.key) }
        }
    }
}

@Composable private fun TrackingReminder(place: Place, store: Tracking, project: ResearchProject) {
    val file = research?.file(project.id) ?: return
    val state by file.state.collectAsStateWithLifecycle()
    val paused = store.paused(project.id)
    LaunchedEffect(file, paused, project.seq) { if (!paused && (!state.loaded || state.project?.seq != project.seq)) file.load() }
    if (paused && !state.loaded) {
        BrainBlock { BrainLine(project.name, "恢复跟踪") { store.toggle("paused/${project.id}", false) }; Meta("跟踪已暂停") }
        return
    }
    if (state.problem != null || !project.isOpen) return
    state.judgements.forEach { one ->
        val revision = store.result(project.id, one.id)
        val waiting = store.waiting(project.id, one.id) && one.text("nextReview").isEmpty() && state.isActive(one)
        if (revision == null && !waiting) return@forEach
        BrainBlock {
            if (waiting) {
                val new = !paused && state.hasNewEvidence(one.id, store.baseline(project.id, one.id))
                BrainLine("已暂缓", "改期") { place.over = Place.Over.Review(project.id, one.id, rescheduling = true) }
                Text(project.name, style = brainHeadline(place))
                Meta(when { paused -> "等待新证据 · 跟踪已暂停"; new -> "有新证据"; else -> "等待新证据" })
                if (paused) PlainLink("恢复跟踪") { store.toggle("paused/${project.id}", false) }
            } else {
                Meta(if (revision == one.rev) "已复核 · 第 $revision 版" else "复核后有更新 · 当前第 ${one.rev} 版")
                Text(one.text("statement"), style = brainHeadline(place))
                Meta(one.text("reason"))
            }
            PlainLink(when {
                waiting -> "现在复核"
                revision == one.rev -> "查看复核结果"
                else -> "查看当前判断"
            }) { place.look(Side.Judgement(project.id, one.id)) }
        }
    }
}

@Composable internal fun TrackScreen(session: MobileSession, place: Place, over: Place.Tracker, connection: Connection, covered: Boolean) {
    val store = trackStore()
    val state = research?.state?.collectAsStateWithLifecycle()?.value
    val settings = over.settings
    val page = if (settings) TrackPage.SETTINGS else over.page
    val close = { if (settings) over.settings = false else place.tracker = null }
    BackHandler(enabled = !covered && place.open == null, onBack = close)
    key(page) {
        Page(scroll = if (settings) over.settingsScroll else over.scroll) {
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                BackButton(close)
                Text(page.title, style = Spark.sub)
            }
            when (page) {
                TrackPage.FOLLOW -> Following(store, state, over) { over.settings = true }
                TrackPage.SETTINGS -> TrackSettings(store)
                TrackPage.CHECKS -> CheckRecords(session) { over.settings = true }
                TrackPage.DISCOVER -> {
                    val item = connection.today.state.collectAsStateWithLifecycle().value.items.firstOrNull { it.key == over.key && it.away == null }
                    if (item == null) Note("资料已不可用。") else {
                        Meta("探索 · " + item.source.orEmpty())
                        Text(item.title, style = brainHeadline(place))
                        if (connection.isLocal && item.kind == ResourceKind.DOC) {
                            val reader = remember(connection, item) { connection.page(item) }
                            val content by reader.state.collectAsStateWithLifecycle()
                            LaunchedEffect(reader, item.rev) { reader.open() }
                            if (content.problem != null) Note("正文暂不可用。")
                            else content.document?.takeIf { it.rev == item.rev }?.let {
                                Meta("背景材料")
                                Text(it.summary.ifBlank { it.body }.take(300), style = Spark.body)
                            }
                        } else item.summary?.let { Text(it, style = Spark.body) }
                        PlainLink("查看原文") { place.today = item.key }
                        PlainLink("核对其他材料") { place.search() }
                        PlainLink("少看此类") { store.toggle(store.lessKey(item), true); close() }
                    }
                }
                TrackPage.DUE -> {
                    val tasks = state?.tasks.orEmpty()
                    if (tasks.isEmpty()) Note("暂无待核项。")
                    tasks.forEach { (project, task) ->
                        Meta("未决问题 · ${task.date}")
                        Text(task.label.ifBlank { project.name }, style = brainHeadline(place))
                        Meta(if (task in project.due) "到期未决，仍待核实。" else "尚未到期")
                        val tracked = store.flag("task/${project.id}/${task.id}")
                        PlainLink(if (tracked) "取消问题跟踪" else "跟踪这个问题") { store.toggle("task/${project.id}/${task.id}", !tracked) }
                        PlainLink("继续查证") { place.look(Side.Project(project.id, Side.Project.Part.CALENDAR)) }
                    }
                }
            }
        }
    }
}

@Composable private fun CheckRecords(session: MobileSession, settings: () -> Unit) {
    val subs = session.subscriptions ?: return Note("订阅不可用。")
    val state by subs.state.collectAsStateWithLifecycle()
    val active = state.feeds.filterNot { it.paused }
    val now = ZonedDateTime.now()
    val window = trackStore().plan.window(now)
    val missed = active.filterNot { it.checkedSince(window, now.toEpochSecond()) }.map { it.id }.toSet()
    Meta("${active.size - missed.size} 个来源已检查")
    state.problem?.let { Note(it) }
    if (state.damaged > 0) Note("有 ${state.damaged} 个来源无法读取。")
    active.forEach { feed ->
        Text(feed.title, style = Spark.body)
        Meta(feed.attempted?.localTime()?.format(DateTimeFormatter.ofPattern("MM-dd HH:mm")) ?: "尚未检查")
        feed.failure?.let { Note(it) }
    }
    if (state.progress != null) Meta("正在检查来源")
    else if (missed.isNotEmpty()) PlainLink("重试未查来源") { session.work { subs.check(missed) } }
    else if (active.isNotEmpty()) PlainLink("立即检查") { session.work { subs.check(active.map { it.id }.toSet()) } }
    PlainLink("调整检查时间", settings)
}

@Composable private fun Following(store: Tracking, state: Research.State?, tracker: Place.Tracker, settings: () -> Unit) {
    val topic = tracker.topic
    Meta("研究主题")
    val projects = state?.projects.orEmpty().filter { Research.isOnPhone(it.id) && it.isOpen }
    if (projects.isEmpty()) Meta("暂无本机研究主题")
    projects.forEach { project ->
        val paused = store.paused(project.id)
        BrainLine(project.name, if (paused) "恢复跟踪" else "暂停跟踪") { store.toggle("paused/${project.id}", !paused) }
    }
    Meta("关注对象")
    store.topics.sorted().forEach { name -> TrackSwitch(name, !store.flag("off/$name")) { store.toggle("off/$name", !it) } }
    LimitedField(topic, { tracker.topic = it }, "新增关注对象", "输入关键词", 60)
    if (topic.isNotBlank() && topic.trim() !in store.topics) PlainLink("添加") { store.add(topic.trim()); tracker.topic = "" }
    BrainLine("跟踪设置", "调整") { settings() }
    Meta(store.value("frequency", "每日") + " " + store.value("time", "07:30"))
}

@Composable private fun TrackSwitch(name: String, checked: Boolean, change: (Boolean) -> Unit) =
    Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
        Text(name, Modifier.weight(1f), style = Spark.body)
        Switch(checked, change)
    }

@Composable private fun TimeChoice(label: String, time: LocalTime, change: (LocalTime) -> Unit) {
    val context = LocalContext.current
    BrainLine(label, time.toString()) {
        android.app.TimePickerDialog(context, { _, h, m -> change(LocalTime.of(h, m)) },
            time.hour, time.minute, true).show()
    }
}

private enum class Timing { SCHEDULE, QUIET }

@Composable private fun TrackSettings(store: Tracking) {
    val context = LocalContext.current
    var problem by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf<Timing?>(null) }
    val plan = store.plan
    val freq = plan.frequency
    fun arm() {
        problem = if (TrackingAlarm.schedule(context, reset = true)) null else "未能安排提醒，请检查系统设置。"
    }
    fun enable(wanted: Boolean) {
        val permitted = wanted && TrackingAlarm.allowed(context)
        store.toggle(TrackingAlarm.ENABLED, permitted)
        arm()
        if (wanted && !permitted) problem = "请在系统设置中允许 Spark 发送通知。"
    }
    val permission = androidx.activity.compose.rememberLauncherForActivityResult(
        androidx.activity.result.contract.ActivityResultContracts.RequestPermission()) { enable(true) }
    BackHandler(editing != null) { editing = null }
    Choices("检查频率", listOf("手动", "每日", "每周"), freq, { it }) {
        editing = null
        store.set("frequency", it)
        arm()
    }
    val days = listOf("周一", "周二", "周三", "周四", "周五", "周六", "周日")
    if (freq != "手动") {
        val prefix = if (freq == "每周") days[plan.weekday.ordinal] + " " else ""
        BrainLine("检查时刻", prefix + plan.time) { editing = Timing.SCHEDULE }
        if (editing == Timing.SCHEDULE) {
            var day by remember { mutableStateOf(plan.weekday) }
            var time by remember { mutableStateOf(plan.time) }
            if (freq == "每周") Choices("检查日", DayOfWeek.entries, day, { days[it.ordinal] }) { day = it }
            TimeChoice("时间", time) { time = it }
            Row {
                PlainButton("取消") { editing = null }
                PlainButton("保存") { store.schedule(day, time); editing = null; arm() }
            }
        }
        Meta("按本机当地时间，打开今天时检查。")
    }
    Choices("本机资料范围", listOf("全部资料", "仅星标资料"), if (store.flag("stars")) "仅星标资料" else "全部资料", { it }) {
        store.toggle("stars", it == "仅星标资料")
    }
    TrackSwitch("普通推荐个性化", store.flag("personal", true)) { store.toggle("personal", it) }
    Meta("此设置不影响重要反证。")
    val enabled = store.flag(TrackingAlarm.ENABLED)
    TrackSwitch("系统提醒", enabled) { on ->
        editing = null
        if (on && android.os.Build.VERSION.SDK_INT >= 33 && !TrackingAlarm.allowed(context))
            permission.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        else enable(on)
    }
    problem?.let { Note(it) }
    if (enabled) {
        Meta(when {
            freq == "手动" -> "手动检查期间不发送提醒。"
            store.quiet(plan.time) -> "检查时刻在免打扰时段内，提醒顺延。"
            freq == "每周" -> "每${days[plan.weekday.ordinal]} ${plan.time} 提醒。"
            else -> "每日 ${plan.time} 提醒。"
        })
        if (!TrackingAlarm.allowed(context)) Meta("系统通知已关闭，请在系统设置中允许。")
        if (freq != "手动" && !store.scheduled()) Note("提醒尚未安排。", "重试") { enable(true) }
        val next = if (store.start > store.end) "次日 " else ""
        BrainLine("免打扰", "${store.start} 至 $next${store.end}") { editing = Timing.QUIET }
        if (editing == Timing.QUIET) {
            var from by remember { mutableStateOf(store.start) }
            var to by remember { mutableStateOf(store.end) }
            TimeChoice("开始", from) { from = it }
            TimeChoice("结束", to) { to = it }
            if (from == to) Note("开始与结束时刻不能相同。")
            Row {
                PlainButton("取消") { editing = null }
                if (from != to) PlainButton("保存") { store.quietHours(from, to); editing = null; arm() }
            }
        }
    }
}
