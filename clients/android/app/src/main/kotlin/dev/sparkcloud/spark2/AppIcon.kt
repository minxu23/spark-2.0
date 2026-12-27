package dev.sparkcloud.spark2

import android.content.ComponentName
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp

/** The icon on the home screen. The same six as on the Mac and the iPhone, 一笔成星 being the app's own. */
enum class AppIcon(val title: String, /** Its name in the manifest. */ val alias: String, val picture: Int) {
    // The app's own keeps the name that the activity had, so that a shortcut made before stays.
    STARS("双星", "IconStars", R.drawable.icon_stars),
    SEA("星映海面", "IconSea", R.drawable.icon_sea),
    BOOK("书中光", "IconBook", R.drawable.icon_book),
    STROKE("一笔成星", "MainActivity", R.drawable.icon_stroke),
    PAPER("纸上一笔", "IconPaper", R.drawable.icon_paper),
    PAGE("翻页见夜空", "IconPage", R.drawable.icon_page);

    fun component(context: Context) = ComponentName(context.packageName, "dev.sparkcloud.spark2.$alias")

    companion object {
        private const val KEY = "icon"

        fun chosen(kept: SharedPreferences) = entries.firstOrNull { it.name == kept.getString(KEY, null) } ?: STROKE

        fun choose(kept: SharedPreferences, icon: AppIcon) = kept.edit().putString(KEY, icon.name).apply()

        /**
         * Shows the chosen one on the home screen. The system ends a task that was started by the icon that goes away, so this
         * waits until the person has left Spark.
         */
        fun apply(context: Context, kept: SharedPreferences) {
            val wanted = chosen(kept)
            val manager = context.packageManager
            // 一笔成星 had an entry of its own before it became the app's own. It stays for those who chose it then.
            val former = ComponentName(context.packageName, "dev.sparkcloud.spark2.IconStroke")
            val own = STROKE.component(context)
            fun isOn(entry: ComponentName) = when (manager.getComponentEnabledSetting(entry)) {
                PackageManager.COMPONENT_ENABLED_STATE_ENABLED -> true
                PackageManager.COMPONENT_ENABLED_STATE_DEFAULT -> entry == own
                else -> false
            }
            fun set(entry: ComponentName, on: Boolean) = manager.setComponentEnabledSetting(entry,
                if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
            val target = if (wanted == STROKE && isOn(former)) former else wanted.component(context)
            // The new one first: there is never a moment without an icon.
            if (!isOn(target)) set(target, true)
            (entries.map { it.component(context) } + former).filter { it != target && isOn(it) }.forEach { set(it, false) }
        }
    }
}

/** The choice of icon, on the page of 阅读与外观. */
@Composable
fun IconChoice() {
    val context = LocalContext.current
    val kept = remember { context.getSharedPreferences("appearance", Context.MODE_PRIVATE) }
    var chosen by remember { mutableStateOf(AppIcon.chosen(kept)) }
    Panel {
        Text("应用图标")
        AppIcon.entries.chunked(3).forEach { row ->
            Row(Modifier.fillMaxWidth(), Arrangement.spacedBy(8.dp)) {
                row.forEach { icon ->
                    val isChosen = icon == chosen
                    Column(Modifier.weight(1f).clip(RoundedCornerShape(12.dp)).selectable(isChosen, role = Role.RadioButton) { chosen = icon; AppIcon.choose(kept, icon) }.padding(vertical = 8.dp),
                           Arrangement.spacedBy(6.dp), Alignment.CenterHorizontally) {
                        Image(painterResource(icon.picture), null, Modifier.size(66.dp).border(2.dp, if (isChosen) Spark.colors.accent else Color.Transparent, RoundedCornerShape(17.dp)).padding(3.dp).clip(RoundedCornerShape(14.dp)))
                        Text(icon.title, color = if (isChosen) Spark.colors.ink else Spark.colors.muted, style = Spark.meta, textAlign = TextAlign.Center)
                    }
                }
            }
        }
        Meta("离开 Spark 后主屏幕上的图标才换。个别桌面会去掉原来放的图标，要从应用列表重新拖出来。")
    }
}
