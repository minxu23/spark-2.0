package dev.sparkcloud.spark2

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.material3.Icon
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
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
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ShelfItem
import kotlinx.coroutines.launch

/** Where the person is on one connection. Another account gets a new one, so nothing of the earlier one can stay on the screen. */
class Place {
    enum class Tab(val title: String, val icon: Int) {
        TODAY("今天", R.drawable.tab_today), SHELF("书架", R.drawable.tab_shelf), MINE("我的", R.drawable.tab_mine)
    }

    var tab by mutableStateOf(Tab.TODAY)
    var today by mutableStateOf<ShelfItem.Key?>(null)
    var shelf by mutableStateOf<ShelfItem.Key?>(null)
    var search by mutableStateOf("")
    /** The search button of another tab asks for the keyboard. */
    var searching by mutableStateOf(false)
    val todayRows = LazyListState()
    val shelfRows = LazyListState()
}

@Composable
fun RootScreen(session: MobileSession) {
    val connection by session.connection.collectAsStateWithLifecycle()
    val pairing by session.pairing.collectAsStateWithLifecycle()
    var adding by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    // Access may have ended while the app was away.
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { scope.launch { session.recheck() } }

    val covered = pairing != null || adding
    Box(Modifier.fillMaxSize().background(Spark.colors.paper)) {
        // What lies below keeps its place, and a screen reader does not reach it.
        Box(if (covered) Modifier.clearAndSetSemantics {} else Modifier) {
            val current = connection
            if (current == null) {
                WelcomeScreen(session) { adding = true }
            } else {
                val place = remember(current) { Place() }
                val reading = (if (place.tab == Place.Tab.TODAY) place.today else if (place.tab == Place.Tab.SHELF) place.shelf else null) != null
                Column {
                    Box(Modifier.weight(1f)) {
                        when (place.tab) {
                            Place.Tab.TODAY -> LibraryScreen(current, current.today, place, place.today, place.todayRows, covered) { place.today = it }
                            Place.Tab.SHELF -> LibraryScreen(current, current.shelf, place, place.shelf, place.shelfRows, covered) { place.shelf = it }
                            Place.Tab.MINE -> MineScreen(session, current) { adding = true }
                        }
                    }
                    if (!reading) Tabs(place)
                }
            }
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

@Composable
private fun Tabs(place: Place) = NavigationBar(containerColor = Spark.colors.paper, tonalElevation = 0.dp) {
    Place.Tab.entries.forEach { tab ->
        NavigationBarItem(
            place.tab == tab, { place.tab = tab },
            icon = { Icon(painterResource(tab.icon), null, Modifier.size(24.dp)) },
            label = { Text(tab.title, fontWeight = if (place.tab == tab) FontWeight.Bold else FontWeight.Medium) },
            colors = NavigationBarItemDefaults.colors(
                selectedIconColor = Spark.colors.accent, selectedTextColor = Spark.colors.accent, indicatorColor = Spark.colors.soft,
                unselectedIconColor = Spark.colors.muted, unselectedTextColor = Spark.colors.muted))
    }
}

@Composable
private fun WelcomeScreen(session: MobileSession, add: () -> Unit) {
    val notice by session.notice.collectAsStateWithLifecycle()
    val restoring by session.restoring.collectAsStateWithLifecycle()
    val problem by session.restoreProblem.collectAsStateWithLifecycle()
    Page(Modifier.safeDrawingPadding()) {
        Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(9.dp), Alignment.CenterVertically) {
            Icon(painterResource(R.drawable.spark_mark), null, Modifier.size(26.dp), Spark.colors.signal)
            Text("Spark", fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, fontSize = 23.sp)
        }
        Heading("在手机上接着读", Spark.title)
        Text("连接你的 Spark Team 或 Spark Cloud，搜索并阅读里面的文章和节目。这个版本只能阅读，不会改动任何资料。", color = Spark.colors.muted)
        notice?.let { Note(it) }
        if (restoring) {
            Working("正在连接上次的服务…")
        } else problem?.let {
            Note(it, "重新连接", session::restore)
            PlainButton("放弃这个连接", Spark.colors.warm) { session.disconnect() }
        }
        PrimaryButton("扫码连接", run = add)
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            listOf("在 Mac 版打开「成员与设备」，或在网页版打开「我的」里的「配对移动设备」，生成配对码。",
                   "用这里的「扫码连接」或系统相机扫描二维码。",
                   "核对两边显示的数字，在电脑上点「允许」。").forEachIndexed { index, step ->
                Row(Modifier.semantics(mergeDescendants = true) {}, Arrangement.spacedBy(10.dp)) {
                    Text("${index + 1}", color = Spark.colors.muted, fontWeight = FontWeight.SemiBold)
                    Text(step, color = Spark.colors.muted)
                }
            }
        }
    }
}
