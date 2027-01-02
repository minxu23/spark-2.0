package dev.sparkcloud.spark2

import androidx.compose.foundation.focusGroup
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester

import androidx.compose.ui.platform.LocalConfiguration
import dev.sparkcloud.spark2.core.BatchLimit
import android.net.Uri
import android.os.Bundle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.ime
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.VerticalDivider
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.LocalSaveableStateRegistry
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.Discussion
import dev.sparkcloud.spark2.core.FoldRule
import dev.sparkcloud.spark2.core.Gathering
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.NoteDraft
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ResourceKind
import dev.sparkcloud.spark2.core.Research
import dev.sparkcloud.spark2.core.ShelfFilter
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.ShelfList
import kotlinx.coroutines.launch

/** Where the person is on one connection. Another account gets a new one, so nothing of the earlier one can stay on the screen. */
class Place {
    private val inquiries = mutableMapOf<String, InquiryBook>()
    internal fun inquiry(project: String, thesis: String? = null) =
        inquiries.getOrPut(project) { InquiryBook() }.forThesis(thesis)

    enum class Tab(val title: String, val icon: Int, val chosen: Int) {
        TODAY("今天", R.drawable.tab_today, R.drawable.tab_today_on), SHELF("书架", R.drawable.tab_shelf, R.drawable.tab_shelf_on),
        REVIEW("复盘", R.drawable.tab_review, R.drawable.tab_review_on), MINE("我的", R.drawable.tab_mine, R.drawable.tab_mine_on)
    }

    /** What lies over the lists and the article. */
    sealed interface Over {
        data class PodcastScope(val options: List<String>, val counts: Map<String, String>, val caption: String?) : Over
        class DetailAdd(val parent: Over) : Over
        data object Add : Over
        data object Trash : Over
        class PaperImport(val uri: Uri? = null) : Over
        data class JoinPodcast(val name: String) : Over
        class Feeds : Over { internal var position: FeedDesk? = null }
        data object Jobs : Over
        data object Inbox : Over
        class Tasks(val service: Connection) : Over
        /** [then] is what the person wanted to do when the model was missing, on the page [back]. */
        class Assistant(val then: (() -> Unit)? = null, val back: Over? = null) : Over
        class Write(val wish: ReviewWish) : Over
        /** Questions about one article. */
        data class Ask(val id: String) : Over
        /** The tags of an article. */
        class Tags(val page: ReaderPage) : Over
        data object Licenses : Over
        /** The page that an article was made of. */
        class Web(val page: ReaderPage, val address: String) : Over
        /** The same page, where its site asks the person for a proof. */
        class Proof(val page: ReaderPage, val address: String) : Over
        data class Edit(val id: String, val page: ReaderPage? = null, val service: Connection? = null) : Over
        class Mark(val page: ReaderPage, val id: String, /** What was marked only for this note. */ val made: List<String> = emptyList()) : Over
        class Notes(val page: ReaderPage) : Over
        class Files(val page: ReaderPage) : Over
        /** [back] is the list it was opened from. */
        class File(val page: ReaderPage, val name: String, val back: Files? = null) : Over
        data object Style : Over
        /** What is about to be public. [back] is the page it was opened from. */
        class Publish(val back: Over? = null) : Over
        /** What is public about an article, by the name of the own copy on the service. */
        class PublicMarks(val page: ReaderPage, val there: ShelfItem.Key) : Over
        data object Suggest : Over
        data object Vault : Over
        data object Cleanup : Over
        class CloudForm(val model: dev.sparkcloud.spark2.core.CloudResearch) : Over
        /** 「联网与花费」. */
        data object Spending : Over
        data object FocusSettings : Over
        /** The institutions that are followed. */
        data object Orgs : Over
        /** About research projects, of this phone or of the connected service. */
        sealed interface OfResearch : Over {
            /** Whether it shows something of a service that is gone. */
            val hasEnded: Boolean get() = when (this) {
                is Evidence -> !Research.isOnPhone(project)
                is QuickReview -> !Research.isOnPhone(project)
                is Materials -> back?.hasEnded == true
                is NewProject -> (back as? OfResearch)?.hasEnded == true
                is Review -> !Research.isOnPhone(project)
                is CloseTask -> !Research.isOnPhone(project)
                is AddRecord -> !Research.isOnPhone(project) || (back as? OfResearch)?.hasEnded == true
                is ProjectText -> !Research.isOnPhone(project)
                is Gather -> page.hasEnded
            }
        }
        /** [then] goes on with its name. */
        class Evidence(val project: String, val thesis: String, val section: EvidencePage) : OfResearch {
            internal val position = EvidencePosition(section)
        }
        class QuickReview(val project: String, val due: dev.sparkcloud.spark2.core.ResearchDue) : OfResearch
        class Materials(val project: String? = null, val meeting: String? = null, val links: LazyListState = LazyListState(), val back: Evidence? = null, val podcast: String? = null) : OfResearch {
            internal var selectedProject by mutableStateOf(project)
            internal var resumeSelection = false
            internal val drafts = mutableMapOf<String, MaterialDraft>()
            internal var groupName by mutableStateOf(meeting ?: podcast)
            internal var groupWords by mutableStateOf<String?>(null)
            internal var groupChoice by mutableStateOf(emptySet<String>())
        }
        class NewProject(val back: Over? = null) : OfResearch
        class Review(val project: String, val id: String, val restore: dev.sparkcloud.spark2.core.ResearchRecord? = null, val expected: Int? = null, val rescheduling: Boolean = false) : OfResearch {
            internal var form: ReviewDraft? = null
        }
        class CloseTask(val project: String, val id: String) : OfResearch
        class AddRecord(val project: String, val kind: Kind, val back: Over? = null) : OfResearch { enum class Kind(val title: String) { JUDGEMENT("新增判断"), TASK("新增待办"), FIGURE("录入数值"), DIARY("写研究日记") } }
        class ProjectText(val project: String, val material: String, val position: dev.sparkcloud.spark2.core.ResearchPlace?) : OfResearch
        class Gather(val page: ReaderPage, val section: dev.sparkcloud.spark2.core.ReadingSection, val passage: ReaderPage.Selected) : OfResearch
    }

    var tab by mutableStateOf(Tab.TODAY)
    var informationScope by mutableStateOf<InformationScope>(InformationScope.All)
    internal var shelfQueue by mutableStateOf(emptyList<ShelfItem.Key>())
        private set

    internal fun startShelfFocus(items: List<ShelfItem>) {
        shelfQueue = items.take(FOCUS_LIMIT).map { it.key }
        focusKeys[Tab.SHELF] = shelfQueue.firstOrNull() ?: return
    }

    private val focusKeys = mutableStateMapOf<Tab, ShelfItem.Key>()
    var focusKey: ShelfItem.Key?
        get() = focusKeys[tab]
        set(value) {
            if (value == null) {
                focusKeys.remove(tab)
                if (tab == Tab.SHELF) shelfQueue = emptyList()
            } else focusKeys[tab] = value
        }
    var today by mutableStateOf<ShelfItem.Key?>(null)
    class Tracker(val page: TrackPage, val key: ShelfItem.Key? = null) {
        var settings by mutableStateOf(false)
        var topic by mutableStateOf("")
        val scroll = androidx.compose.foundation.ScrollState(0)
        val settingsScroll = androidx.compose.foundation.ScrollState(0)
    }

    fun openTracking(page: TrackPage) {
        leaveLooks()
        open = null
        if (tracker?.page != page) tracker = Tracker(page)
        else tracker?.settings = false
    }

    private val trackers = mutableStateMapOf<Tab, Tracker>()
    var tracker: Tracker?
        get() = trackers[tab]
        set(value) { if (value == null) trackers.remove(tab) else trackers[tab] = value }
    var shelf by mutableStateOf<ShelfItem.Key?>(null)
    var review by mutableStateOf<ShelfItem.Key?>(null)
    /** Questions to the library, or to the articles with one [tag], perhaps below an article that an answer names. */
    data class Talk(val tab: Tab, val tag: String? = null, /** 「交代一件事」, which asks and gets things done. */ val tidies: Boolean = false)
    private var talking by mutableStateOf<Talk?>(null)
    /** Those that the open tab shows. */
    val talk get() = talking?.takeIf { it.tab == tab && !searchingDetail }
    fun talk(tag: String? = null) { talking = Talk(tab, tag) }
    fun tidy() { talking = Talk(tab, tidies = true) }
    fun endTalk() { talking = null }

    /** The earlier highlight that the person turned to, by its article and itself. */
    var quote by mutableStateOf<Pair<String, String>?>(null)

    /** The pages behind 「复盘」, some of which the shelf opens too. */
    private val looks = mutableStateMapOf<Tab, List<Side>>()
    val look get() = looks[tab]?.lastOrNull()
    fun look(new: Side) { looks[tab] = looks[tab].orEmpty() + new }
    /** Another page beside this one. The way back stays the same. */
    fun turn(new: Side) { looks[tab] = looks[tab].orEmpty().dropLast(1) + new }
    fun leaveLooks() { looks.remove(tab) }
    fun endLook() { looks[tab] = looks[tab].orEmpty().dropLast(1) }
    /** What the open tab shows. */
    var open: ShelfItem.Key?
        get() = when (tab) { Tab.TODAY -> today; Tab.SHELF -> shelf; Tab.REVIEW -> review; Tab.MINE -> null }
        set(new) = when (tab) { Tab.TODAY -> today = new; Tab.SHELF -> shelf = new; Tab.REVIEW -> review = new; Tab.MINE -> Unit }
    /** On each tab the articles that were opened from another one, each with that other one. */
    private val followed = mutableMapOf<Tab, List<Pair<ShelfItem.Key, ShelfItem.Key>>>()
    /** The way to the article that is open. An article from a list has none, and ends the one before. */
    private val way get() = followed[tab]?.takeIf { it.lastOrNull()?.first == open }.orEmpty()
    /** The part of the shelf that is open. Null shows the overview. */
    var part by mutableStateOf<ShelfFilter?>(null)

    /** What is ticked for a download, on 「云端」, a meeting or a programme. */
    val choice = DownloadChoice()
    /** On 「云端」: what it read last, what it is narrowed to, and whether the open page of a meeting or a programme is which. */
    var cloudShelf: dev.sparkcloud.spark2.core.CloudShelf? = null
    var cloudSort by mutableStateOf<dev.sparkcloud.spark2.core.CloudBatch.Sort?>(null)
    var cloudCategory by mutableStateOf("")

    /** How far into the meetings and programmes of the shelf the person has gone: one of them, and one track of a meeting. */
    var gathering by mutableStateOf<String?>(null)
    var track by mutableStateOf<String?>(null)
    /** What the pages 「会议」 and 「播客」 read last, by category, so that they stand at once when the person comes back. */
    val gathered = mutableStateMapOf<String, List<Gathering>>()
    /** Where each of these pages was scrolled to. */
    private val gatheredRows = mutableMapOf<String, LazyListState>()
    fun gatheredRows(page: String) = gatheredRows.getOrPut(page) { LazyListState() }
    /** The page of one meeting or programme, from wherever it is named. */
    fun gather(category: String, name: String) { open(ShelfFilter(category = category)); gathering = name; shown = PAGE }
    /** What is typed and chosen on the page of one meeting or programme. It stays while one of its talks is read. */
    val picks = mutableStateMapOf<String, String>()
    private val podcastKeys = listOf("mode", "filter", "topic", "pinned", "query").map { "media.播客.$it" }
    /** How far the list on the screen goes. */
    var shown: Int
        get() = counts["${part?.category}|$gathering|$track"] ?: PAGE
        set(new) { counts["${part?.category}|$gathering|$track"] = new }
    private val counts = mutableStateMapOf<String, Int>()
    /** The roundups that 「复盘报告」 read last, and whether all of them are shown. */
    var roundups by mutableStateOf<List<Pair<dev.sparkcloud.spark2.core.Talk, String>>>(emptyList())
    var allRoundups by mutableStateOf(false)
    /** 「读书笔记」 shows every article with marks, not only those with words of the person. */
    var showsAllNotes by mutableStateOf(false)

    /** A search, which stays while the person looks at what it found. */
    class Find(scope: ShelfFilter, words: String = "") {
        var sorting by mutableStateOf(dev.sparkcloud.spark2.core.ShelfOrder.NEWEST)
        internal var options by mutableStateOf<ShelfDraft?>(null)
            private set
        var filtering: Boolean
            get() = options != null
            set(value) {
                options = if (value) options ?: ShelfDraft(scope, sorting) else null
            }
        fun saved(): Bundle = Bundle().apply {
            putString("words", words)
            putString("order", sorting.name)
            putBoolean("browsing", browsing)
            options?.let { draft ->
                putBoolean("direct", direct)
                putBundle("options", Find(draft.filter, draft.query).apply { sorting = draft.order }.saved())
                putBoolean("pickingSource", draft.picking)
            }
            putString("category", scope.category)
            putString("source", scope.source)
            putString("list", scope.list.name)
            putString("fold", scope.fold?.id)
            putString("tag", scope.tag)
            putBoolean("mine", scope.isMine)
            putString("format", scope.paperFormat?.name)
            scope.year?.let { putInt("year", it) }
            scope.month?.let { putInt("month", it) }
            scope.opened?.let { putBoolean("opened", it) }
        }

        companion object {
            fun restored(box: Bundle, rules: List<FoldRule>): Find = with(box) {
                val scope = ShelfFilter(getString("category").orEmpty(), getString("source").orEmpty(),
                    ShelfFilter.Collected.entries.find { it.name == getString("list") } ?: ShelfFilter.Collected.ALL,
                    isMine = getBoolean("mine"), tag = getString("tag").orEmpty(),
                    fold = rules.find { it.id == getString("fold") },
                    paperFormat = ShelfFilter.PaperFormat.entries.find { it.name == getString("format") },
                    year = getInt("year").takeIf { it > 0 }, month = getInt("month").takeIf { it in 1..12 },
                    opened = getBoolean("opened").takeIf { containsKey("opened") })
                Find(scope, getString("words").orEmpty()).also { find ->
                    find.browsing = getBoolean("browsing")
                    getBundle("options")?.let { saved ->
                        val draft = restored(saved, rules)
                        find.direct = getBoolean("direct")
                        find.isNew = false
                        find.options = ShelfDraft(draft.scope, draft.sorting).apply {
                            picking = getBoolean("pickingSource")
                            query = draft.words
                        }
                    }
                    dev.sparkcloud.spark2.core.ShelfOrder.entries.find { it.name == getString("order") }?.let { find.sorting = it }
                }
            }
        }

        var focused by mutableStateOf(false)
        var browsing by mutableStateOf(false)
        var direct = false
        val cleared get() = scope.copy(source = "", year = null, month = null, opened = null)
        fun applyScope(new: ShelfFilter, order: dev.sparkcloud.spark2.core.ShelfOrder) {
            if (scope != new || sorting != order) rows.requestScrollToItem(0)
            browsing = true
            scope = new
            sorting = order
            filtering = false
            direct = false
        }
        var scope by mutableStateOf(scope)
        var words by mutableStateOf(words)
        val rows = LazyListState()
        /** It looks for topics, and not for articles. */
        var isForTopics = false
        /** The keyboard comes once, not again when an article is closed. */
        var isNew = words.isEmpty()
    }

    private val finds = mutableStateMapOf<Tab, Find>()
    val find get() = finds[tab]

    fun search(scope: ShelfFilter = ShelfFilter(), filtering: Boolean = false) { finds[tab] = Find(scope).also { it.direct = filtering; it.filtering = filtering; it.isNew = !filtering } }
    fun searchTopics() { finds[tab] = Find(ShelfFilter()).also { it.isForTopics = true } }
    private class SearchOrigin(val tab: Tab, val page: Over, val previous: Find?, val article: ShelfItem.Key?)
    private val detailSearches = mutableStateMapOf<Find, SearchOrigin>()
    internal val searchingDetail get() = find in detailSearches
    internal fun searchFromDetail() {
        val page = over ?: return
        val origin = tab
        if (tab == Tab.MINE) tab = Tab.SHELF
        val previous = find
        val article = open
        open = null
        over = null
        search()
        detailSearches[requireNotNull(find)] = SearchOrigin(origin, page, previous, article)
    }

    fun endSearch() {
        val current = finds.remove(tab) ?: return
        val origin = detailSearches.remove(current) ?: return
        origin.previous?.let { finds[tab] = it }
        open = origin.article
        tab = origin.tab
        over = origin.page
    }

    /** What a page that opens next begins with. */
    enum class Want { LINK, NOTE, FEED, EPISODE }
    var want: Want? = null
    var undo by mutableStateOf<Undo?>(null)
    var leaving by mutableStateOf<Leaving?>(null)
    /** The row that was moved aside. */
    var swiped by mutableStateOf<Any?>(null)
    /** Several rows are being chosen, and their bar stands where the tabs were. */
    var picking by mutableStateOf(false)
    var over by mutableStateOf<Over?>(null)
    val seenJudgements = mutableStateMapOf<String, String>()
    var verdict by mutableStateOf<Pair<Over.QuickReview, String>?>(null)
    var reminder by mutableStateOf<Over.Review?>(null)
    var kept by mutableStateOf<Over.Review?>(null)

    internal var latestReceipt by mutableStateOf(emptyList<dev.sparkcloud.spark2.core.Subscriptions.Collected>())
    private data class MaterialReturn(val tab: Tab, val article: ShelfItem.Key, val previous: ShelfItem.Key?, val depth: Int, val request: Over.Materials)
    private var materialReturn: MaterialReturn? = null
    internal var feedReturn: FeedReturn? = null
    internal var resumeFeeds: FeedReturn? = null
    /** Whether there is room for a list and an article beside each other. */
    var isRoomy by mutableStateOf(false)
    var shape by mutableStateOf(Shape.PHONE)
    /** Where a half folded screen has its crease, as a part of its width or height. */
    var crease by mutableStateOf(0.5f)
    /** The column at the right of the inner screen of a phone that folds. */
    val shelfRail = mutableStateMapOf<Tab, Boolean>()
    internal val readingRails = object : LinkedHashMap<Pair<Tab, ShelfItem.Key>, ReadingRail>(64, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<Pair<Tab, ShelfItem.Key>, ReadingRail>?) = size > 64
    }
    // Retain positions only while the corresponding detail remains reachable.
    private val detailRails = java.util.WeakHashMap<Over, MutableMap<Pair<Tab, String>, androidx.compose.foundation.ScrollState>>()
    internal fun detailRailScroll(title: String): androidx.compose.foundation.ScrollState {
        val page = over ?: return androidx.compose.foundation.ScrollState(0)
        return detailRails.getOrPut(page) { mutableMapOf() }
            .getOrPut(tab to title) { androidx.compose.foundation.ScrollState(0) }
    }

    internal val railScroll = object : LinkedHashMap<RailScope, androidx.compose.foundation.ScrollState>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<RailScope, androidx.compose.foundation.ScrollState>?) = size > 32
    }
    internal val mediaRailRows = object : LinkedHashMap<RailScope, LazyListState>(32, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<RailScope, LazyListState>?) = size > 32
    }
    internal val railShelf = mutableStateMapOf<RailScope, Boolean>()
    val reviewRows = LazyListState()
    enum class MineDetail(val title: String) { SYNC("资料库同步"), MAC("我的 Mac"), SETTINGS("全部设置"), SERVICE("已连接服务"), JOBS("整理任务") }
    var mineDetail by mutableStateOf<MineDetail?>(null)
    var minePositions = MineDetail.entries.associateWith { androidx.compose.foundation.ScrollState(0) }
        private set
    var jobRows = LazyListState()
        private set
    var mineScroll = androidx.compose.foundation.ScrollState(0)
        private set
    var aside by mutableStateOf(true)
    internal var filterDrawerVisible by mutableStateOf(false)
    /** The notes stand beside the article, in the room of the list. */
    var beside by mutableStateOf(false)
    val wish = PlanWish()
    val todayRows = LazyListState()
    var libraryExpanded by mutableStateOf(false)
    val shelfRows = LazyListState()
    internal var topicOrder by mutableStateOf(TopicOrder.OVERVIEW)
    internal var topicLimit by mutableIntStateOf(40)
    internal var topicRows = LazyListState()
        private set
    /** Of the page for tidying, which is left for a look at an article. */
    val tidyRows = LazyListState()
    private val rows = mutableMapOf<ShelfFilter, LazyListState>()
    private val talkRows = mutableMapOf<Discussion, TalkRows>()
    /** The same from before Spark was ended, until its conversation is open again. */
    private val left = mutableMapOf<String, Bundle>()

    /** Files that the person chose, until the page for adding takes them. */
    var picked by mutableStateOf<List<Uri>?>(null)
    var pickPaper: () -> Unit = {}
    var pick: () -> Unit = {}

    /** What brings the person back to the same page after the system ended Spark. */
    fun saved(): Bundle = Bundle().also { box ->
        box.putInt("tab", tab.ordinal)
        box.putBundle("detail", over?.anchor())
        parked.forEach { (key, route) -> box.putBundle("detail-${key.name}", route.anchor()) }
        mineDetail?.let { box.putString("mineDetail", it.name) }
        box.putInt("minePosition", mineScroll.value)
        minePositions.forEach { (section, scroll) -> box.putInt("mine.${section.name}", scroll.value) }
        box.putIntArray("jobRows", intArrayOf(jobRows.firstVisibleItemIndex, jobRows.firstVisibleItemScrollOffset))
        box.putBoolean("all notes", showsAllNotes)
        box.putBoolean("aside", aside)
        if (part?.category == "播客") podcastKeys.forEach { key ->
            picks[key]?.takeIf { it.length <= 2048 }?.let { box.putString(key, it) }
        }
        // What came from a service is not there after a new start.
        fun put(name: String, key: ShelfItem.Key?) = key?.takeIf { !it.isAway }?.let { box.putStringArray(name, arrayOf(it.kind.name, it.id)) }
        if (shelfQueue.isNotEmpty() && finds[Tab.SHELF] == null) {
            put("shelfFocus", focusKeys[Tab.SHELF])
            shelfQueue.forEachIndexed { index, item -> put("shelfFocus$index", item) }
        }
        for ((key, query) in finds) detailSearches[query]?.let { origin ->
            val prefix = "origin-${key.name}"
            box.putBundle(prefix, origin.page.anchor())
            box.putString("$prefix-tab", origin.tab.name)
            box.putBundle("$prefix-find", origin.previous?.saved())
            put("$prefix-reader", origin.article)
        }
        put("today", today)
        put("shelf", shelf)
        put("review", review)
        // By the article that a conversation is about, or nothing for the one with the whole library.
        for ((id, one) in left) box.putBundle("talk $id", one)
        for ((discussion, rows) in talkRows) box.putBundle("talk ${name(discussion)}", rows.saved(discussion))
        talking?.let { box.putStringArray("talks", arrayOf(it.tab.name, it.tag.orEmpty(), if (it.tidies) "tidy" else "")) }
        quote?.let { box.putStringArray("quote", arrayOf(it.first, it.second)) }
        for ((tab, all) in looks) box.putStringArray("looks ${tab.name}", all.map { it.saved }.toTypedArray())
        for ((tab, way) in followed) if (way.none { it.first.isAway || it.second.isAway }) box.putStringArray("followed ${tab.name}", way.flatMap { it.toList() }.flatMap { listOf(it.kind.name, it.id) }.toTypedArray())
        part?.let { box.putStringArray("part", arrayOf(it.category, it.source, it.list.name, it.fold?.id.orEmpty(), it.paperFormat?.name.orEmpty(), it.year?.toString().orEmpty())) }
        gathering?.let { box.putStringArray("gathering", arrayOf(it, track.orEmpty())) }
        box.putString("cloud category", cloudCategory)
        box.putString("topic order", topicOrder.name)
        box.putIntArray("topic list", intArrayOf(topicLimit, topicRows.firstVisibleItemIndex, topicRows.firstVisibleItemScrollOffset))
        for ((tab, find) in finds) if (!find.isForTopics) box.putBundle("search ${tab.name}", find.saved())
        for ((owner, track) in trackers) {
            val saved = android.os.Bundle().also { box.putBundle("tracking-" + owner.name, it) }
            saved.putString("trackPage", track.page.name)
            saved.putBoolean("trackSettings", track.settings)
            saved.putString("trackTopic", track.topic)
            track.key?.takeUnless { it.isAway }?.let { saved.putStringArray("trackItem", arrayOf(it.kind.name, it.id)) }
        }
        when (val now = over) {
            is Over.PodcastScope -> box.putString("over", "podcastScope")
            is Over.DetailAdd -> box.putBundle("detail", now.parent.anchor())
            Over.Add -> box.putString("over", "add")
            Over.Trash -> box.putString("over", "trash")
            is Over.PaperImport -> box.putString("over", "paperImport")
            is Over.File -> if (now.back == null && now.page.host.isLocal && !now.page.key.isAway &&
                now.page.key.kind == ResourceKind.DOC && now.name.endsWith(".pdf", true)) {
                box.putString("paperDoc", now.page.key.id)
                box.putString("paperFile", now.name)
            }
            is Over.JoinPodcast -> box.putString("joiningPodcast", now.name)
            is Over.Feeds -> box.putString("over", "feeds")
            Over.Jobs -> box.putString("over", "jobs")
            Over.Inbox -> box.putString("over", "inbox")
            is Over.Assistant -> box.putString("over", "assistant")
            Over.Style -> box.putString("over", "style")
            Over.Licenses -> box.putString("over", "licenses")
            is Over.Ask -> { box.putString("over", "ask"); box.putString("id", now.id) }
            is Over.Edit -> if (now.page == null && now.service == null) { box.putString("over", "edit"); box.putString("id", now.id) }
            is Over.CloudForm, is Over.Tasks, is Over.Mark, is Over.Notes, is Over.Files, is Over.Web, is Over.Proof, is Over.Write, is Over.Tags, is Over.Publish, is Over.PublicMarks, Over.Suggest, Over.Vault, Over.Cleanup, Over.Spending, Over.FocusSettings, Over.Orgs, is Over.OfResearch, null -> Unit
        }
    }

    fun restore(box: Bundle, /** The folded groups. */ rules: List<FoldRule> = emptyList()) {
        mineScroll = androidx.compose.foundation.ScrollState(box.getInt("minePosition").coerceAtLeast(0))
        minePositions = MineDetail.entries.associateWith { androidx.compose.foundation.ScrollState(box.getInt("mine.${it.name}").coerceAtLeast(0)) }
        box.getIntArray("jobRows")?.takeIf { it.size == 2 }?.let { jobRows = LazyListState(it[0].coerceAtLeast(0), it[1].coerceAtLeast(0)) }
        mineDetail = MineDetail.entries.find { it.name == box.getString("mineDetail") }
        tab = Tab.entries.getOrElse(box.getInt("tab")) { Tab.TODAY }
        showsAllNotes = box.getBoolean("all notes")
        aside = box.getBoolean("aside", true)
        fun key(name: String) = box.getStringArray(name)?.let { (kind, id) -> ShelfItem.Key(ResourceKind.valueOf(kind), id) }
        today = key("today")
        shelf = key("shelf")
        val queue = (0 until FOCUS_LIMIT).mapNotNull { key("shelfFocus$it") }
        key("shelfFocus")?.takeIf { it in queue }?.let {
            shelfQueue = queue
            focusKeys[Tab.SHELF] = it
        }
        review = key("review")
        talking = box.getStringArray("talks")?.let { Talk(Tab.valueOf(it[0]), it[1].ifEmpty { null }, it.getOrNull(2) == "tidy") }
        quote = box.getStringArray("quote")?.let { (article, mark) -> article to mark }
        for (tab in Tab.entries) box.getStringArray("looks ${tab.name}")?.let { looks[tab] = it.mapNotNull(Side::of) }
        for (name in box.keySet()) if (name.startsWith("talk ")) box.getBundle(name)?.let { left[name.removePrefix("talk ")] = it }
        for (tab in Tab.entries) box.getStringArray("followed ${tab.name}")?.let { all ->
            followed[tab] = all.toList().chunked(4).filter { it.size == 4 }.map { (kind, id, from, source) -> ShelfItem.Key(ResourceKind.valueOf(kind), id) to ShelfItem.Key(ResourceKind.valueOf(from), source) }
        }
        part = box.getStringArray("part")?.let { ShelfFilter(it[0], it[1], ShelfFilter.Collected.valueOf(it[2]), fold = it.getOrNull(3)?.ifEmpty { null }?.let { id -> rules.firstOrNull { rule -> rule.id == id } }, paperFormat = ShelfFilter.PaperFormat.entries.find { f -> f.name == it.getOrNull(4) }, year = it.getOrNull(5)?.toIntOrNull()) }
        if (part?.category == "播客") podcastKeys.forEach { key -> box.getString(key)?.let { picks[key] = it } }
        box.getStringArray("gathering")?.let { (name, of) -> gathering = name; track = of.ifEmpty { null } }
        cloudCategory = box.getString("cloud category").orEmpty()
        topicOrder = TopicOrder.entries.firstOrNull { it.name == box.getString("topic order") } ?: TopicOrder.OVERVIEW
        box.getIntArray("topic list")?.takeIf { it.size == 3 }?.let { (limit, index, offset) ->
            topicLimit = limit
            topicRows = LazyListState(index, offset)
        }
        for (tab in Tab.entries) {
            box.getBundle("search ${tab.name}")?.let { finds[tab] = Find.restored(it, rules) }
                ?: box.getStringArray("find ${tab.name}")?.let { (category, source, list, words) ->
                    finds[tab] = Find(ShelfFilter(category, source, ShelfFilter.Collected.valueOf(list)), words)
                }
        }
        for ((entry, query) in finds) {
            val prefix = "origin-${entry.name}"
            val page = box.getBundle(prefix)?.detail() ?: continue
            val owner = Tab.entries.find { it.name == box.getString("$prefix-tab") } ?: continue
            val prior = box.getBundle("$prefix-find")?.let { Find.restored(it, rules) }
            detailSearches[query] = SearchOrigin(owner, page, prior, key("$prefix-reader"))
        }
        trackers.clear()
        for (owner in Tab.entries) {
            val saved = box.getBundle("tracking-" + owner.name) ?: if (owner == Tab.TODAY) box else continue
            val page = TrackPage.entries.find { it.name == saved.getString("trackPage") } ?: continue
            val key = saved.getStringArray("trackItem")?.let { pair ->
                ResourceKind.entries.find { it.name == pair.firstOrNull() }?.let { kind -> pair.getOrNull(1)?.let { ShelfItem.Key(kind, it) } }
            }
            trackers[owner] = Tracker(page, key).apply { settings = saved.getBoolean("trackSettings"); topic = saved.getString("trackTopic").orEmpty() }
        }
        parked.clear()
        Tab.entries.forEach { key ->
            box.getBundle("detail-${key.name}")?.detail()?.let { parked[key] = it }
        }
        over = box.getBundle("detail")?.detail() ?: box.getString("joiningPodcast")?.let { Over.JoinPodcast(it) } ?: when (box.getString("over")) { "add" -> Over.Add; "paperImport" -> Over.PaperImport(); "trash" -> Over.Trash; "feeds" -> Over.Feeds(); "jobs" -> Over.Jobs
            "podcastScope" -> if (part?.category == "播客") Over.PodcastScope(listOf("单集收录"), emptyMap(), null) else null
            "inbox" -> Over.Inbox; "style" -> Over.Style; "licenses" -> Over.Licenses; "assistant" -> Over.Assistant(); "edit" -> box.getString("id")?.let(Over::Edit); "ask" -> box.getString("id")?.let(Over::Ask); else -> null }
    }

    /** The first row of each list when it was last shown. */
    val tops = mutableMapOf<LazyListState, Any>()

    /** Days that the person closed, by list. */
    val closed = mutableStateMapOf<ShelfList, Set<String>>()

    /** Where the person was in a conversation, also after a look at an article that it names. */
    class TalkRows(val list: LazyListState = LazyListState()) {
        /** The answers that the person was brought to. Negative before the first time. */
        var seen = -1
        /** What stood below the answers then: whether a question was open, what went wrong, and whether something was reported. */
        var told: Triple<Boolean, String?, Boolean>? = null
        /** How many answers there were when the system ended Spark, and the row and its offset that stood at the top. */
        var left: Triple<Int, Int, Int>? = null

        fun saved(discussion: Discussion) = Bundle().also {
            it.putString("draft", discussion.draft)
            it.putIntArray("rows", left?.toList()?.toIntArray() ?: intArrayOf(maxOf(seen, 0), list.firstVisibleItemIndex, list.firstVisibleItemScrollOffset))
        }
    }

    fun rows(discussion: Discussion) = talkRows.getOrPut(discussion) {
        TalkRows().also { rows ->
            val box = left.remove(name(discussion)) ?: return@also
            if (discussion.draft.isEmpty()) discussion.draft = box.getString("draft").orEmpty()
            rows.left = box.getIntArray("rows")?.takeIf { it.size == 3 && it[0] > 0 }?.let { (count, row, offset) -> Triple(count, row, offset) }
        }
    }

    /** No article has a name with a mark like this one. */
    private fun name(discussion: Discussion) = discussion.article ?: discussion.tag?.let { "#$it" }.orEmpty()

    fun rows(part: ShelfFilter) = rows.getOrPut(part) { LazyListState() }

    /** Opens an article from a page that lies over the lists. */
    fun show(key: ShelfItem.Key) {
        over = null
        if (tab == Tab.MINE) tab = Tab.SHELF
        open = key
    }

    /** Opens an article that a report was made of, or that another one recommends. [leave] comes back to that. */
    internal fun readCollected(id: String, records: List<dev.sparkcloud.spark2.core.Subscriptions.Collected>, list: FeedListPosition, position: ReceiptPosition) {
        val origin = tab
        if (tab == Tab.MINE) tab = Tab.SHELF
        val previous = open
        val key = ShelfItem.Key(ResourceKind.DOC, id)
        show(key)
        feedReturn = FeedReturn(origin, tab, previous, key, way.size, records, list, position)
    }

    fun follow(key: ShelfItem.Key) {
        open?.let { followed[tab] = (way + (key to it)).takeLast(50) }
        open = key
    }

    /** The other version of the article that is open. The way back stays the same. */
    fun turn(key: ShelfItem.Key) {
        way.lastOrNull()?.let { followed[tab] = way.dropLast(1) + (key to it.second) }
        open = key
    }

    /** The service is gone, and nothing that belongs to it may stay or be taken back. */
    fun forgetService() {
        detailSearches.entries.removeAll { (_, origin) -> (origin.page as? Over.OfResearch)?.hasEnded == true }
        if (((over as? Over.DetailAdd)?.parent as? Over.OfResearch)?.hasEnded == true) over = null
        parked.entries.removeAll { (_, page) -> page is Over.OfResearch && page.hasEnded }
        readingRails.clear()
        when (val over = over) {
            is Over.Web -> over.page
            is Over.Proof -> over.page
            is Over.Mark -> over.page
            is Over.Notes -> over.page
            is Over.Tags -> over.page
            is Over.Files -> over.page
            is Over.File -> over.page
            else -> null
        }?.let { if (it.hasEnded) this.over = null }
        if (over is Over.CloudForm || over is Over.Tasks || over is Over.Publish || over is Over.PublicMarks || over == Over.Suggest || (over as? Over.OfResearch)?.hasEnded == true) over = null
        for (tab in Tab.entries) looks[tab]?.let { all -> looks[tab] = all.filter { !it.isRemote && !(it is Side.Noted && it.article.isAway) } }
        gathered.clear()
        roundups = emptyList()
        followed.values.removeAll { way -> way.any { it.first.isAway || it.second.isAway } }
        if (part?.list == ShelfFilter.Collected.SHARED || part?.list == ShelfFilter.Collected.CLOUD) { part = null; gathering = null; track = null }
        cloudShelf = null
        cloudCategory = ""
        choice.picked = null
        choice.word = null
        finds.entries.removeAll { it.value.scope.list == ShelfFilter.Collected.SHARED || it.value.scope.list == ShelfFilter.Collected.CLOUD }
        undo = null
        if (leaving?.items?.any { it.away != null } == true) leaving = null
        swiped = null
    }

    internal fun readMaterial(article: ShelfItem.Key, request: Over.Materials, project: String) {
        val previous = open
        show(article)
        materialReturn = MaterialReturn(tab, article, previous, way.size, Over.Materials(project, links = request.links, back = request.back))
    }

    fun leave() {
        val material = materialReturn
        if (material != null && material.tab == tab && open == material.article && way.size == material.depth) {
            materialReturn = null
            open = material.previous
            over = material.request
            return
        }
        val receipt = feedReturn
        if (receipt != null && tab == receipt.readerTab && open == receipt.key && way.size == receipt.depth) {
            feedReturn = null
            open = receipt.previous
            tab = receipt.origin
            resumeFeeds = receipt
            over = Over.Feeds()
            return
        }
        val from = way.lastOrNull()?.second
        followed[tab] = way.dropLast(1)
        open = from
    }

    /** Switching tabs in the shelf keeps each directory's mode, but closes transient subpages. */
    internal fun switchShelfCategory(category: String) {
        val browsing = picks.filterKeys { key ->
            key == "info.mode" || key == "info.query" || key.startsWith("media.会议.") || key.startsWith("media.播客.")
        }
        open(category.takeIf { it.isNotEmpty() }?.let { ShelfFilter(category = it) })
        picks.putAll(browsing)
    }

    fun open(filter: ShelfFilter?) {
        focusKeys.remove(Tab.SHELF)
        shelfQueue = emptyList()
        part = filter
        cloudCategory = ""
        choice.picked = null
        gathering = null
        track = null
        picks.clear()
        counts.clear()
        shelf = null
        finds.remove(Tab.SHELF)
        looks.remove(Tab.SHELF)
        tab = Tab.SHELF
    }

    /** The tab that is open already leads back to its first page. */
    // In memory only. Never serialize subscription candidates or research drafts.
    private val parked = mutableMapOf<Tab, Over>()
    // A specific destination takes priority over the stack parked on that tab.
    internal fun followPreference(target: Tab) {
        val page = over ?: return
        if (!page.isPreference()) return
        parked[tab] = page
        over = null
        tab = target
        open = null
        if (talk != null) endTalk()
        finds.remove(target)
        leaveLooks()
    }

    internal fun switchDetail(new: Tab) {
        if (new == tab) return
        val page = over ?: return
        if (page !is Over.Evidence && page !is Over.Materials && page !is Over.Review && page !is Over.Feeds && !page.isPreference()) return
        parked[tab] = page
        over = null
        choose(new)
    }

    fun choose(new: Tab) {
        if (new != tab) {
            tab = new
            parked.remove(new)?.let { over = it }
            return
        }
        finds.remove(tab)
        looks.remove(tab)
        tracker = null
        if (tab == Tab.MINE) mineDetail = null
        if (tab == Tab.SHELF) { part = null; gathering = null; track = null; picks.clear() }
    }
}

@Composable
fun RootScreen(session: MobileSession, note: NoteDraft) {
    val current by session.current.collectAsStateWithLifecycle()
    val pairing by session.pairing.collectAsStateWithLifecycle()
    var adding by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    // Access may have ended while the app was away.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { session.recheck() } }

    val connection = current
    // Only the library of this phone is there at once after a new start.
    val registry = LocalSaveableStateRegistry.current
    val left = remember { arrayOf(registry?.consumeRestored("place") as? Bundle) }
    val place = remember(connection) {
        Place().also { new ->
            if (connection?.isLocal == true) left[0]?.let { saved ->
                new.restore(saved, connection.folded?.rules?.value.orEmpty())
                val name = saved.getString("paperFile")
                val id = saved.getString("paperDoc")
                if (name != null && id != null) connection.page(ShelfItem.Key(ResourceKind.DOC, id))?.let {
                    new.over = Place.Over.File(it, name)
                }
            }
            if (connection != null) left[0] = null
            // What was tapped while a service was on the screen.
            if (connection?.isLocal == true) session.wanted?.let { new.tab = Place.Tab.REVIEW; new.open = it; session.wanted = null }
        }
    }
    var picked by remember { mutableStateOf<List<Uri>?>(null) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.GetMultipleContents()) { if (it.isNotEmpty()) picked = it }
    val paper = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        if (uri != null && connection?.isLocal == true && place.over is Place.Over.PaperImport)
            place.over = Place.Over.PaperImport(uri)
    }
    place.pickPaper = { paper.launch("application/pdf") }
    place.pick = { picker.launch("*/*") }
    LaunchedEffect(place, picked) { if (connection?.isLocal == true && picked != null) { place.picked = picked; place.over = Place.Over.Add; picked = null } }
    DisposableEffect(registry, place) {
        val entry = registry?.registerProvider("place") { if (connection?.isLocal == true) place.saved() else left[0] }
        onDispose { entry?.unregister() }
    }
    // An article may go to the trash while it is still open on the other tab.
    if (connection != null) {
        val changes by connection.changes.collectAsStateWithLifecycle()
        // Read again with every change, and before anything of the page is drawn.
        val guests = remember(connection, changes) { connection.guests }
        val had = remember(place) { arrayOf(guests) }
        if (had[0] !== guests) {
            val isOver = had[0] != null
            had[0] = guests
            if (isOver) Snapshot.withoutReadObservation { place.forgetService() }
        }
        LaunchedEffect(connection, changes) {
            place.today?.let { if (connection.isGone(it) && place.today == it) place.today = null }
            place.shelf?.let { if (connection.isGone(it) && place.shelf == it) place.shelf = null }
            place.review?.let { if (connection.isGone(it) && place.review == it) place.review = null }
        }
    }
    val covered = pairing != null || adding || place.over != null
    val focus = LocalFocusManager.current
    // The keyboard and the selected words belong to the page below.
    val mainFocus = remember(place) { FocusRequester() }
    LaunchedEffect(covered, mainFocus) {
        if (covered) {
            mainFocus.saveFocusedChild()
            focus.clearFocus(force = true)
        } else mainFocus.restoreFocusedChild()
    }
    val writing = WindowInsets.ime.getBottom(LocalDensity.current) > 0
    BoxWithConstraints(Modifier.fillMaxSize().background(Spark.colors.paper)) {
        val crease = crease()
        val shape = shape(maxWidth, maxHeight, crease)
        val isWide = shape == Shape.WIDE
        val smallest = LocalConfiguration.current.smallestScreenWidthDp
        session.batchDevice = if (isWide && smallest >= 600) BatchLimit.Device.pad else BatchLimit.Device.phone
        val isRoomy = isWide && maxWidth >= 840.dp
        // Before anything below asks, or the article would be laid out twice.
        if (Snapshot.withoutReadObservation { place.isRoomy != isRoomy || place.shape != shape }) {
            place.isRoomy = isRoomy
            place.shape = shape
            if (!isRoomy && !shape.isInner) place.beside = false
        }
        crease?.let { if (Snapshot.withoutReadObservation { place.crease } != it.at) place.crease = it.at }
        // What lies below keeps its place, and a screen reader does not reach it.
        Box(Modifier.focusRequester(mainFocus).focusGroup().then(if (covered) Modifier.clearAndSetSemantics {} else Modifier).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
            if (connection == null) WelcomeScreen(session) { adding = true } else {
                val reading = place.open != null || place.talk != null
                Row(Modifier.imePadding()) {
                    if (isWide) Rail(place)
                    val inset = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
                    val hasBar = !place.searchingDetail && !isWide && !reading && !writing && !place.picking && place.find?.filtering != true
                    val foot = dockBottom(shape, Spark.colors.isCloudPalette, inset)
                    BoxWithConstraints(Modifier.weight(1f)) {
                        val railWidth = if (place.browseRailVisible(connection)) detailRailWidth else place.overviewRailWidth(connection, maxWidth)
                        val dockRoom = foot + 62.dp + 28.dp
                        val gradientPage = Spark.colors.isCloudPalette && place.dockOverGradient(connection)
                        CompositionLocalProvider(
                            LocalRoom provides if (hasBar) dockRoom else inset + 21.dp,
                            LocalDockFade provides if (hasBar && gradientPage) dockRoom else 0.dp,
                        ) {
                            when (place.tab) {
                                Place.Tab.TODAY -> TodayScreen(connection, place, covered)
                                Place.Tab.SHELF -> ShelfScreen(connection, place, covered)
                                Place.Tab.REVIEW -> ReviewScreen(connection, place, covered)
                                Place.Tab.MINE -> Beside(connection, place, isShelf = false) {
                                    val tracker = place.tracker
                                    if (tracker != null) TrackScreen(session, place, tracker, connection, covered)
                                    else MineScreen(session, connection, place) { adding = true }
                                }
                            }
                        }
                        if (hasBar && !place.filterDrawerVisible && !place.todaySearchPanel) {
                            val paper = if (place.tab == Place.Tab.MINE) Spark.colors.minePaper else Spark.colors.paper
                            Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(end = railWidth), Alignment.BottomCenter) {
                                if (!gradientPage) Box(Modifier.fillMaxWidth().height(dockRoom)
                                    .background(Brush.verticalGradient(0f to paper.copy(alpha = 0f), 0.4f to paper)))
                                TabBar(place, Modifier.padding(start = 21.dp, end = 21.dp, bottom = foot))
                            }
                        }
                        place.undo?.let { UndoCapsule(it, Modifier.align(Alignment.BottomCenter).padding(horizontal = 21.dp).padding(bottom = if (hasBar) foot + 62.dp + 12.dp else inset + 12.dp)) { if (place.undo === it) place.undo = null } }
                    }
                }
            }
        }
        if (connection != null) LeavingQuestion(connection, place)
        if (connection != null) when (val over = place.over) {
            is Place.Over.CloudForm -> CloudResearchForm(over.model) { place.over = null }
            Place.Over.Inbox -> InboxScreen(session, place)
            is Place.Over.Evidence -> EvidenceScreen(place, over)
            is Place.Over.QuickReview -> QuickReviewPanel(place, over)
            is Place.Over.Materials -> BrainMaterials(connection, place, over)
            is Place.Over.PodcastScope -> PodcastScopePanel(connection, place, over)
            is Place.Over.DetailAdd, Place.Over.Add -> AddScreen(connection, place, note)
            Place.Over.Trash -> TrashScreen(connection, place)
            is Place.Over.PaperImport -> ImportPaper(connection, place, over)
            is Place.Over.JoinPodcast -> session.subscriptions?.let {
                AddFeedScreen(it, it.state.collectAsStateWithLifecycle().value, over.name) { place.over = null }
            }
            is Place.Over.Feeds -> session.subscriptions?.let { SubscriptionsScreen(session, it, place) }
            is Place.Over.Tasks -> ServiceTasksScreen(over.service, place)
            Place.Over.Jobs -> session.episodes?.let { JobsScreen(it, place) { place.over = null } }
            is Place.Over.Assistant -> session.episodes?.let { episodes ->
                AssistantScreen(place, episodes.assistant, { over.then?.let { then -> place.over = over.back; then() } }) { place.over = over.back }
            }
            is Place.Over.Write -> session.episodes?.let { WriteScreen(over.wish, it, place) { place.over = null } }
            is Place.Over.Ask -> session.episodes?.let { DiscussionScreen(remember(over) { it.discussion(over.id) }, it, place, covered = false) { place.over = null } }
            is Place.Over.Web -> WebScreen(over.page, over.address) { place.over = null }
            is Place.Over.Proof -> connection.clipper?.let { ProofScreen(it, over.page.item.id, over.address) { place.over = null } }
            is Place.Over.Edit -> EditorScreen(connection, over.id, { saved ->
                place.over = null
                if (saved != over.id) {
                    // The copy has the words of the person, so it is the one to show.
                    if (over.page != null || over.service != null) session.showLibrary()
                    place.show(ShelfItem.Key(ResourceKind.DOC, saved))
                    tell(context, "已另存为新的一篇")
                }
            }, page = over.page, service = over.service) { place.over = null }
            is Place.Over.Mark -> MarkScreen(over.page, over.id, over.made, { place.over = Place.Over.Publish(over) }) { place.over = null }
            is Place.Over.Notes -> NotesScreen(over.page, place) { place.over = null }
            is Place.Over.Files -> FilesScreen(over.page, { place.over = Place.Over.File(over.page, it, over) }) { place.over = null }
            is Place.Over.File -> FileScreen(over.page, over.name, if (over.back == null && place.tab == Place.Tab.SHELF) ({ place.show(over.page.key) }) else null) { place.over = over.back }
            Place.Over.Style -> StyleScreen(place) { place.over = null }
            Place.Over.Licenses -> LicensesScreen { place.over = null }
            is Place.Over.Publish -> PublishScreen({ place.over = null; place.tab = Place.Tab.SHELF; place.open = null; place.look(Side.Public.OWN) }) { place.over = over.back }
            is Place.Over.PublicMarks -> PublicMarksScreen(over.page, over.there) { place.over = null }
            is Place.Over.NewProject -> NewProjectScreen({ id -> if (over.back == null) { place.over = null; place.look(Side.Project(id)) } else place.over = over.back }) { place.over = over.back }
            is Place.Over.Review -> ReviewResearchScreen(over, place) { place.over = null }
            is Place.Over.CloseTask -> CloseTaskScreen(over) { place.over = null }
            is Place.Over.AddRecord -> AddRecordScreen(over) { place.over = over.back }
            is Place.Over.ProjectText -> ProjectTextScreen(over) { place.over = null }
            is Place.Over.Gather -> GatherScreen(over, { project -> place.over = if (project.isEmpty()) Place.Over.NewProject(over) else Place.Over.AddRecord(project, Place.Over.AddRecord.Kind.JUDGEMENT, over) }) { place.over = null }
            Place.Over.Suggest -> SuggestScreen { place.over = null }
            Place.Over.Vault -> VaultScreen(connection) { place.over = null }
            Place.Over.Cleanup -> CleanupScreen(connection) { place.over = null }
            Place.Over.Spending -> SpendingScreen(place) { place.over = null }
            Place.Over.FocusSettings -> FocusSettingsScreen({ place.over = Place.Over.Spending }) { place.over = null }
            Place.Over.Orgs -> OrgsScreen { place.over = null }
            is Place.Over.Tags -> TagsScreen(connection, over.page, place) { place.over = null }
            null -> Unit
        }
        PlanQuestion(place.wish)
        place.wish.batch?.let { request ->
            BatchHandoff(session, request) { place.wish.batch = null }
        }
        val step = pairing
        if (step != null) {
            // The system camera can open a link while the page for adding is up.
            LaunchedEffect(Unit) { adding = false }
            PairingScreen(session, step)
        } else if (adding) {
            AddServiceScreen(session) { adding = false }
        }
    }
}

/** The tabs at the side of a wide window, where it also stays while somebody reads. */
@Composable
private fun Rail(place: Place) = NavigationRail(containerColor = Spark.colors.paper) {
    val isDue = hasDueReview()
    Spacer(Modifier.weight(1f))
    Place.Tab.entries.forEach { tab ->
        NavigationRailItem(
            place.tab == tab, { place.choose(tab) }, modifier = Modifier.padding(vertical = 6.dp),
            icon = {
                Box {
                    Icon(painterResource(if (place.tab == tab) tab.chosen else tab.icon), null, Modifier.size(24.dp))
                    if (isDue && tab == Place.Tab.REVIEW) DueDot(Modifier.align(Alignment.TopEnd))
                }
            },
            label = { Text(tab.title, fontWeight = if (place.tab == tab) FontWeight.Medium else FontWeight.Normal) },
            colors = NavigationRailItemDefaults.colors(
                selectedIconColor = Spark.colors.accent, selectedTextColor = Spark.colors.accent, indicatorColor = Spark.colors.side,
                unselectedIconColor = Spark.colors.ink, unselectedTextColor = Spark.colors.ink))
    }
    Spacer(Modifier.weight(1f))
}

/** A list and the article opened from it: beside each other where there is room, or one instead of the other. */
@Composable
fun Panes(connection: Connection, place: Place, open: ReaderPage?, covered: Boolean, back: () -> Unit, /** What stands in the place of an article. */ other: (@Composable () -> Unit)? = null, list: @Composable () -> Unit) {
    if (!place.isRoomy) return if (open == null) (other ?: list)() else ReaderScreen(connection, open, place, covered, back)
    Row(Modifier.fillMaxSize()) {
        val beside = place.beside && open?.canNote == true
        if (!beside) {
            Box(Modifier.width(360.dp)) { list() }
            VerticalDivider(color = Spark.colors.rule)
        }
        Box(Modifier.weight(1f)) {
            if (open != null) ReaderScreen(connection, open, place, covered, back)
            else if (other != null) other()
            else Box(Modifier.fillMaxSize(), Alignment.Center) { Meta("在左边选一篇来读") }
        }
        if (beside) {
            VerticalDivider(color = Spark.colors.rule)
            Box(Modifier.width(360.dp)) { NotesScreen(open!!, place, isBeside = true) { place.beside = false } }
        }
    }
}

@Composable
private fun WelcomeScreen(session: MobileSession, add: () -> Unit) {
    val notice by session.notice.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val problem by session.restoreProblem.collectAsStateWithLifecycle()
    Page(Modifier.safeDrawingPadding()) {
        Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(9.dp), Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.spark_mark), null, Modifier.size(26.dp), Spark.colors.control)
            Text("Spark", fontFamily = FontFamily.Serif, fontWeight = FontWeight.Medium, fontSize = 23.sp)
        }
        Heading("收下来，慢慢读", Spark.title)
        Text("在手机上收录网页和随手记，搜索、阅读、划线都不用连电脑。资料只存在这台手机上。", color = Spark.colors.muted)
        PrimaryButton("直接使用", run = session::showLibrary)
        Text("已经在用 Spark Team 或 Spark Cloud，也可以连接后阅读里面的文章和节目。", color = Spark.colors.muted)
        notice?.let { Note(it) }
        if (restoring) {
            Working("正在连接上次的服务…")
        } else problem?.let {
            Note(it, "重新连接", session::restore)
            PlainButton("放弃这个连接", Spark.colors.warm) { session.disconnect() }
        }
        PlainButton("扫码连接服务", run = add)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf("在 Mac 版打开「成员与设备」，或在网页版打开「我的」里的「配对移动设备」，生成配对码。",
                   "用这里的「扫码连接」或系统相机扫描二维码。",
                   "核对两边显示的数字，在电脑上点「允许」。").forEachIndexed { index, step ->
                Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(10.dp)) {
                    Text("${index + 1}", color = Spark.colors.muted, fontWeight = FontWeight.Medium)
                    Text(step, color = Spark.colors.muted)
                }
            }
        }
    }
}

private fun Place.dockOverGradient(connection: Connection): Boolean {
    if (shape == Shape.TABLE || find != null || look != null) return false
    return when (tab) {
        Place.Tab.TODAY, Place.Tab.REVIEW -> true
        Place.Tab.SHELF -> part == null && connection.hasFacets
        Place.Tab.MINE -> false
    }
}
