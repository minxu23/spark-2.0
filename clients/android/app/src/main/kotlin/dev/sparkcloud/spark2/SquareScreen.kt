package dev.sparkcloud.spark2

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.sparkcloud.spark2.core.ArticleBlock
import dev.sparkcloud.spark2.core.Clip
import dev.sparkcloud.spark2.core.Connection
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.PublicDirectory
import dev.sparkcloud.spark2.core.PublicDraft
import dev.sparkcloud.spark2.core.PublicList
import dev.sparkcloud.spark2.core.PublicPictures
import dev.sparkcloud.spark2.core.Publication
import dev.sparkcloud.spark2.core.ReaderPage
import dev.sparkcloud.spark2.core.ShelfItem
import dev.sparkcloud.spark2.core.Square
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** The public side of the connected Cloud. A Team has none. */
internal val publicSquare @Composable get(): Square? = session.connection.collectAsStateWithLifecycle().value?.square

/** One of the four pages with what a Cloud offers to all its members. */
@Composable
fun ColumnScope.PublicPage(connection: Connection, place: Place, look: Side.Public, back: () -> Unit) {
    val square = publicSquare
    val beside = Side.Public.entries.map { one -> Sibling(one.title, one == look) { if (one != look) place.turn(one) } }
    SubTop(look.title, back, beside)
    if (square == null) return Inset { Note("连接 Spark Cloud 后可以使用。") }
    when (look) {
        Side.Public.LATEST -> Latest(connection, square, place)
        Side.Public.SOURCES -> Sources(square, place)
        Side.Public.POSTS -> Posts(square, square.posts, "还没有人公开内容。")
        Side.Public.OWN -> Posts(square, square.own, "你还没有公开过内容。在文章的「更多」里可以推荐到广场。", isOwn = true)
    }
}

/** A list with pages, read again by pulling. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ColumnScope.Lines(reload: suspend () -> Unit, content: LazyListScope.() -> Unit) {
    val scope = rememberCoroutineScope()
    var pulled by remember { mutableStateOf(false) }
    PullToRefreshBox(pulled, { pulled = true; scope.launch { try { reload() } finally { pulled = false } } }, Modifier.weight(1f).fillMaxWidth()) {
        LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = LocalRoom.current), horizontalAlignment = Alignment.CenterHorizontally, content = content)
    }
}

/** What stands below the rows of such a list: what went wrong, that nothing is there, or the way to more. */
private fun <T> LazyListScope.end(list: PublicList<T>, state: PublicList.State<T>, empty: String, scope: kotlinx.coroutines.CoroutineScope) {
    state.problem?.let { item("problem") { Inset { Note(it, "重试") { scope.launch { if (state.items.isEmpty()) list.reload() else list.more() } } } } }
    if (state.problem == null) when {
        state.loading && state.items.isEmpty() -> item("loading") { Inset { Working("正在读取…") } }
        state.loaded && state.items.isEmpty() && !state.hasMore -> item("empty") { Inset { Note(empty) } }
        state.hasMore -> item("more") { Inset { PlainButton(if (state.loading) "正在读取…" else "更多") { scope.launch { list.more() } } } }
    }
}

@Composable
private fun ColumnScope.Latest(connection: Connection, square: Square, place: Place) {
    val scope = rememberCoroutineScope()
    val list = square.latest()
    val state by list.state.collectAsStateWithLifecycle()
    LaunchedEffect(list) { if (!state.loaded) list.reload() }
    Lines(list::reload) {
        items(state.items, { it.id }) { LatestRow(connection, it, place) }
        end(list, state, "关注的来源还没有新内容。先在「来源」里关注。", scope)
    }
}

/** An entry of a source. Spark reads its page itself when the person takes it in. */
@Composable
private fun LatestRow(connection: Connection, item: PublicDirectory.Item, place: Place) = Wide {
    val context = LocalContext.current
    val session = session
    val changes by connection.changes.collectAsStateWithLifecycle()
    var known by remember(item.id) { mutableStateOf<ShelfItem.Key?>(null) }
    var busy by remember(item.id) { mutableStateOf(false) }
    LaunchedEffect(item.id, changes) { known = connection.known(item.url)?.key }
    Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Column(Modifier.weight(1f).clickable(onClickLabel = if (known == null) "打开原网页" else "阅读", role = Role.Button) { known?.let { place.open = it } ?: context.browse(item.url) }, Arrangement.spacedBy(4.dp)) {
            Text(item.title, style = Spark.row, fontWeight = FontWeight.Medium, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Meta("${item.sourceName}，${shortDay(item.at)}")
        }
        val there = known
        if (there != null) Pill("阅读", "阅读：${item.title}") { place.open = there }
        else Pill(if (busy) "收录中" else "收录", "收录：${item.title}") {
            if (busy) return@Pill
            busy = true
            session.work {
                try { known = ShelfItem.Key(dev.sparkcloud.spark2.core.ResourceKind.DOC, connection.collect(Clip(item.title, item.url))) }
                catch (problem: LocalLibrary.Problem) { tell(context, problem.words) }
                busy = false
            }
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
}

@Composable
private fun ColumnScope.Sources(square: Square, place: Place) {
    val context = LocalContext.current
    val session = session
    val scope = rememberCoroutineScope()
    val state by square.directory.state.collectAsStateWithLifecycle()
    var kind by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(square) { square.directory.load() }
    val all = state.value?.sources.orEmpty().filter { it.active || it.followed }
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 21.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically) {
        Text(state.value?.let { "已关注 ${all.count { one -> one.followed }} 个，共 ${all.size} 个" }.orEmpty(), Modifier.weight(1f), color = Spark.colors.muted, style = Spark.status)
        for (one in listOf("") + PublicDirectory.KINDS) Choice(if (one.isEmpty()) "全部" else PublicDirectory.kindTitle(one), kind == one) { kind = one }
    }
    Lines(square.directory::load) {
        state.problem?.let { item("problem") { Inset { Note(it, "重试") { scope.launch { square.directory.load() } } } } }
        if (state.loading && state.value == null) item("loading") { Inset { Working("正在读取…") } }
        items(all.filter { kind.isEmpty() || it.kind == kind }, { it.id }) { source ->
            Wide {
                Row(Modifier.fillMaxWidth().padding(vertical = 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                        Text(source.name, style = Spark.row, fontWeight = FontWeight.Medium)
                        if (source.about.isNotEmpty()) Text(source.about, style = Spark.note, maxLines = 3, overflow = TextOverflow.Ellipsis)
                        Meta(listOfNotNull(source.kindTitle, if (!source.active) "已从目录移除，不再更新" else if (source.error.isNotEmpty()) "最近检查失败" else if (source.checked > 0) "${agoText(source.checked)}检查" else "尚未检查",
                                           if (source.limited) "正文可能抓不到" else null).joinToString("，"))
                    }
                    Pill(if (busy == source.id) "请稍等" else if (source.followed) "取消关注" else "关注", (if (source.followed) "取消关注：" else "关注：") + source.name) {
                        if (busy != null) return@Pill
                        busy = source.id
                        session.work { square.follow(source, !source.followed)?.let { tell(context, it) }; busy = null }
                    }
                }
                HorizontalDivider(color = Spark.colors.rule)
            }
        }
        if (state.value != null) {
            if (all.isEmpty()) item("empty") { Inset { Note("公共目录还没有来源。") } }
            item("suggest") { Inset { PlainButton("建议加入来源") { place.over = Place.Over.Suggest } } }
            items(state.value!!.suggestions, { "suggestion ${it.id}" }) { Wide { Meta("${it.name}，${it.stateTitle}", Modifier.padding(vertical = 6.dp)) } }
        }
    }
}

@Composable
fun SuggestScreen(close: () -> Unit) {
    val square = publicSquare
    val session = session
    val context = LocalContext.current
    var name by rememberSaveable { mutableStateOf("") }
    var kind by rememberSaveable { mutableStateOf(PublicDirectory.KINDS[0]) }
    var address by rememberSaveable { mutableStateOf("") }
    var note by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<String?>(null) }
    BackHandler(onBack = close)
    Sheet("建议加入来源", "取消", close) {
        Meta("建议会交给这台 Cloud 的管理员。加入目录后，所有成员都能关注。")
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { PublicDirectory.KINDS.forEach { one -> Choice(PublicDirectory.kindTitle(one), kind == one) { kind = one } } }
        Field(name, { name = it }, "名称", hint = "名称")
        Field(address, { address = it }, "订阅地址", hint = "https://…", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri))
        Field(note, { note = it }, "说明", hint = "说明（可不填）")
        problem?.let { Text(it, color = Spark.colors.warm) }
        PrimaryButton(if (busy) "正在提交…" else "提交", !busy && square != null) {
            busy = true
            session.work {
                val answer = square!!.suggest(name, kind, address, note)
                busy = false
                if (answer.isDone) { tell(context, answer.words); close() } else problem = answer.words
            }
        }
    }
}

@Composable
private fun ColumnScope.Posts(square: Square, list: PublicList<Publication>, empty: String, isOwn: Boolean = false) {
    val scope = rememberCoroutineScope()
    val state by list.state.collectAsStateWithLifecycle()
    LaunchedEffect(list) { list.reload() }
    Lines(list::reload) {
        items(state.items, { it.id }) { Post(square, it, isOwn) }
        end(list, state, empty, scope)
    }
}

/** Beyond this a post is folded. */
private const val FOLD = 400

@Composable
private fun Post(square: Square, post: Publication, isOwn: Boolean) = Wide {
    val context = LocalContext.current
    val session = session
    var isOpen by rememberSaveable(post.id) { mutableStateOf(false) }
    var leaving by remember(post.id) { mutableStateOf(false) }
    var busy by remember(post.id) { mutableStateOf(false) }
    val isLong = post.text.length > FOLD || post.pictures > 0
    Column(Modifier.fillMaxWidth().padding(vertical = 14.dp), Arrangement.spacedBy(8.dp)) {
        Text(post.title, style = Spark.row, fontWeight = FontWeight.SemiBold)
        Meta(listOfNotNull(post.nickname, shortDay(post.created), post.kindTitle, if (post.withdrawn != 0L) "已撤回" else if (post.isHidden) "管理员已下架" else null).joinToString("，"))
        if (isLong && !isOpen) Text(remember(post.text) { PublicPictures.beginning(post.text, post.pictures, FOLD) }, maxLines = 6, overflow = TextOverflow.Ellipsis)
        else PublicText(post.text, post.pictures) { square.pictures(post) }
        Row(horizontalArrangement = Arrangement.spacedBy(20.dp)) {
            if (isLong) PlainLink(if (isOpen) "收起" else "全文") { isOpen = !isOpen }
            post.url?.let(ArticleBlock::webAddress)?.let { PlainLink("原文") { context.browse(it) } }
            if (isOwn && !post.isLegacy && post.withdrawn == 0L) PlainLink(if (busy) "正在撤回…" else "撤回") { if (!busy) leaving = true }
        }
    }
    HorizontalDivider(color = Spark.colors.rule)
    if (leaving) Question({ leaving = false }, { PlainButton("撤回", Spark.colors.warm) { leaving = false; busy = true; session.work { square.withdraw(post)?.let { tell(context, it) }; busy = false } } },
                          dismissButton = { PlainButton("取消") { leaving = false } }, title = { Text("撤回这条内容？") }, text = { Text("「${post.title.take(60)}」不再出现在广场。别人已经保存或转走的无法收回。") })
}

/** A public text with its pictures at their places. */
@Composable
private fun PublicText(text: String, count: Int, load: suspend () -> List<ByteArray>?) {
    val parts = remember(text, count) { PublicPictures.parts(text, count) }
    var tries by remember(text) { mutableStateOf(0) }
    var pictures by remember(text) { mutableStateOf<List<ByteArray>?>(null) }
    var isMissing by remember(text) { mutableStateOf(false) }
    LaunchedEffect(text, tries) { if (count > 0 && pictures == null) { isMissing = false; pictures = load(); isMissing = pictures == null } }
    if (isMissing) Note("图片没有取到。", "重试") { tries += 1 }
    for (part in parts) when (part) {
        is PublicPictures.Part.Words -> PlainArticle(part.text)
        is PublicPictures.Part.Picture -> pictures?.getOrNull(part.number)?.let { PublicPicture(it, "图片 ${part.number + 1}") } ?: if (!isMissing) Meta("图片 ${part.number + 1}，正在读取…") else Unit
    }
}

@Composable
private fun PublicPicture(data: ByteArray, name: String, modifier: Modifier = Modifier.fillMaxWidth()) {
    val shown by produceState<android.graphics.Bitmap?>(null, data) { value = withContext(Dispatchers.Default) { if (Pictures.size(data) == null) null else Pictures.shown(data) } }
    shown?.let { Image(it.asImageBitmap(), name, modifier.clip(RoundedCornerShape(6.dp)), contentScale = ContentScale.Fit) }
}

/** Something that is about to become public. The person writes it, sees all of it, and only then sends it. */
@Composable
fun PublishScreen(published: () -> Unit, close: () -> Unit) {
    val square = publicSquare ?: return LaunchedEffect(Unit) { close() }
    val draft = square.draft
    val state by draft.state.collectAsStateWithLifecycle()
    val session = session
    var dropping by remember { mutableStateOf(false) }
    val leave = {
        when {
            state.sending -> Unit
            state.previews && !state.isSent -> draft.edit()
            state.kind == null || state.loading || state.title.isEmpty() -> { draft.close(); close() }
            else -> dropping = true
        }
    }
    BackHandler(onBack = leave)
    LaunchedEffect(state.isPublished) { if (state.isPublished) { draft.close(); published() } }
    // Each of the two begins at its top, so that nobody publishes what they did not see.
    SheetFrame(if (state.kind == PublicDraft.Kind.CLIP) "推荐到广场" else "公开划线", if (state.previews && !state.isSent) "修改" else "取消", leave) { key(state.previews) { Page {
        state.problem?.let { Text(it, color = Spark.colors.warm) }
        when {
            state.loading -> Working("正在准备公开的内容…")
            state.previews -> Preview(square, state) { session.work { draft.publish() } }
            state.title.isNotEmpty() || state.text.isNotEmpty() -> Writing(draft, state)
        }
    } } }
    if (dropping) Question({ dropping = false }, { PlainButton("放弃", Spark.colors.warm) { dropping = false; draft.close(); close() } }, dismissButton = { PlainButton("继续") { dropping = false } },
                           title = { Text(if (state.isSent) "不再确认发布结果？" else "放弃这次公开？") },
                           text = { Text(if (state.isSent) "内容可能已经公开。请在「我发布的」里核对，不需要的可以撤回。" else "改过的文字不会保留。文章和笔记不变。") })
}

@Composable
private fun Writing(draft: PublicDraft, state: PublicDraft.State) {
    Meta("公开的是一份副本，这台 Cloud 的所有成员都能看到。私人笔记不会公开，以后改文章也不会改动它。")
    if (state.removed > 0) Meta("已去掉 ${state.removed} 处私人批注或划线。")
    if (state.hasPaths) Text("正文里有像是电脑文件位置的文字，请检查。", color = Spark.colors.warm, style = Spark.meta)
    if (state.heic > 0) Meta("${state.heic} 张 HEIC 图片不能公开，已去掉。")
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Meta("标题"); Field(state.title, draft::setTitle, "标题") }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Meta("公开昵称"); Field(state.nickname, draft::setNickname, "公开昵称", hint = "别人看到的名字") }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Meta("原文链接（可不填）"); Field(state.url, draft::setUrl, "原文链接", hint = "https://…", keyboard = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Uri)) }
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) { Meta("正文"); Field(state.text, draft::setText, "正文", lines = 14) }
    if (state.pictures.isNotEmpty()) {
        Column {
            Text("图片", fontWeight = FontWeight.SemiBold)
            Meta("位置信息会去掉，图上的人脸和文字不会处理。")
            state.pictures.forEachIndexed { index, picture ->
                Row(Modifier.fillMaxWidth().padding(top = 10.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                    picture.data?.let { PublicPicture(it, "图片 ${index + 1}", Modifier.size(64.dp)) }
                    Column(Modifier.weight(1f)) { Toggle("图片 ${index + 1}", picture.problem ?: if (picture.data == null) "正在读取…" else "", picture.isOn, picture.data != null) { draft.setPicture(index, it) } }
                }
            }
            if (state.pictures.any { it.problem != null }) PlainButton("重新读取图片", run = draft::retryPictures)
        }
    }
    PrimaryButton("预览", run = draft::preview)
}

@Composable
private fun Preview(square: Square, state: PublicDraft.State, publish: () -> Unit) {
    var isSure by remember { mutableStateOf(state.isSent) }
    Panel {
        Text(state.title, style = Spark.row, fontWeight = FontWeight.SemiBold)
        Meta("公开昵称：${state.nickname}")
        if (state.url.isNotBlank()) Meta(state.url.trim())
        val chosen = state.chosen.mapNotNull { it.data }
        PublicText(state.published, chosen.size) { chosen }
    }
    Meta("以上是将要公开的全部内容。这台 Cloud 的所有成员都能看到" + (if (state.isAnchored) "，也会显示在这篇文章的这一段旁边" else "") + "。之后可以撤回，但别人已经保存的无法收回。")
    Toggle("我有权公开这些内容", "", isSure, !state.sending) { isSure = it }
    PrimaryButton(if (state.sending) "正在发布…" else if (state.isSent) "再次确认" else "发布", isSure && !state.sending, publish)
}

/** What the members of a Cloud made public about one article. */
@Composable
fun PublicMarksScreen(page: ReaderPage, there: ShelfItem.Key, close: () -> Unit) {
    val square = publicSquare ?: return LaunchedEffect(Unit) { close() }
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var answer by remember { mutableStateOf<Square.Answer?>(null) }
    var busy by remember { mutableStateOf(false) }
    LaunchedEffect(there) { answer = square.about(there) }
    BackHandler(onBack = close)
    Sheet("公开划线", "关闭", close) {
        val now = answer
        val about = now?.about
        when {
            now == null -> Working("正在读取…")
            about == null -> Note(now.problem.orEmpty(), "重试") { answer = null; scope.launch { answer = square.about(there) } }
            else -> {
                if (!about.marks.listed) Meta("这篇文章不在公共来源里，不统计划线。别人公开的批注仍会显示在这里。")
                else Toggle("参与这篇的划线统计", "你划线或批注的段落会计入「几人划过」，以后的修改也会计入。别人只看到人数，看不到是谁，也看不到批注。成员很少时，别人可能猜到是你。", about.marks.counting, !busy) { on ->
                    busy = true
                    scope.launch {
                        val new = square.count(there, on)
                        if (new.about != null) answer = new else new.problem?.let { tell(context, it) }
                        busy = false
                    }
                }
                about.passages.forEach { passage ->
                    Panel {
                        Text(passage.words, maxLines = 6, overflow = TextOverflow.Ellipsis)
                        if (passage.count > 0) Meta("${passage.count} 人划过")
                        passage.notes.forEach { PublicNote(it) }
                        PlainButton("看原文") { if (page.goTo(passage.words)) close() else tell(context, "手机上的这一篇没有这一段。") }
                    }
                }
                val loose = about.marks.notes.filter { it.paragraph == null }
                if (loose.isNotEmpty()) { Text("原文已改动的批注", fontWeight = FontWeight.SemiBold); loose.forEach { Panel { PublicNote(it) } } }
                if (about.passages.isEmpty() && loose.isEmpty()) Meta("还没有公开的划线或批注。")
            }
        }
    }
}

@Composable
private fun PublicNote(note: dev.sparkcloud.spark2.core.PublicMarks.Note) = Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
    PlainArticle(note.remark)
    Meta("${note.nickname}${if (note.mine) "（我）" else ""}，${shortDay(note.created)}")
}
