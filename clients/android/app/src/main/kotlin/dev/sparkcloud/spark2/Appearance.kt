package dev.sparkcloud.spark2

import android.app.UiModeManager
import android.content.Context
import android.content.SharedPreferences
import android.content.res.AssetManager
import android.content.res.Configuration
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.core.graphics.drawable.toDrawable
import dev.sparkcloud.spark2.core.Bilingual
import dev.sparkcloud.spark2.core.Palette
import dev.sparkcloud.spark2.core.ReadingStyle
import java.io.File
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.util.UUID
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The day or the night, for the whole app. */
enum class DayNight(val title: String) {
    SYSTEM("跟随系统"), LIGHT("云淡风轻"), DARK("夜黑风高");

    fun isNight(system: Boolean) = if (this == SYSTEM) system else this == DARK
}

/** How this phone shows Spark. It belongs to the device and not to an account. */
class Appearance(private val kept: SharedPreferences, val fonts: FontShelf) {
    private var reading by mutableStateOf(ReadingStyle.of(kept.getString("reading", null)))
    private var chosen by mutableStateOf(DayNight.entries.firstOrNull { it.name == kept.getString("look", null) } ?: DayNight.SYSTEM)
    private var words by mutableStateOf(Bilingual.Language.entries.firstOrNull { it.name == kept.getString("language", null) } ?: Bilingual.Language.BOTH)

    var style: ReadingStyle
        get() = reading
        set(new) { reading = new; kept.edit().putString("reading", new.kept()).apply() }
    init {
        // Until 霞鹜文楷 became the face of the text, the system's was written down with any other change to the look, chosen or not.
        // It is taken for unchosen once; whatever is chosen from then on stays.
        if (!kept.getBoolean("textFace", false)) {
            if (kept.contains("reading") && reading.body == ReadingStyle.SYSTEM) style = reading.copy(body = ReadingStyle.TEXT)
            kept.edit().putBoolean("textFace", true).apply()
        }
    }

    // Older colour choices are kept in preferences for a possible return of those themes.
    val palette: Palette get() = Palette.CLOUD
    var look: DayNight
        get() = chosen
        set(new) { chosen = new; kept.edit().putString("look", new.name).apply() }
    /** A text that was set in it goes back to the font of the system. */
    fun remove(face: FontShelf.Face) {
        fonts.remove(face)
        style = style.copy(body = style.body.takeIf { it != face.id } ?: ReadingStyle.SYSTEM, heading = style.heading.takeIf { it != face.id } ?: ReadingStyle.SYSTEM)
    }

    /** The same for every article that has translations. */
    var language: Bilingual.Language
        get() = words
        set(new) { words = new; kept.edit().putString("language", new.name).apply() }
}

/** The fonts an article can use: those of the system and files that the person added. */
class FontShelf(private val folder: File, private val assets: AssetManager) {
    @Immutable
    data class Face(val id: String, val title: String, val file: File? = null)

    var added by mutableStateOf(emptyList<Face>())
        private set
    var problem by mutableStateOf<String?>(null)
        private set
    private val faces = java.util.concurrent.ConcurrentHashMap<String, Typeface>()

    init { added = folder.listFiles().orEmpty().sortedBy { it.name }.mapNotNull(::face) }

    val all get() = OWN + added

    fun has(id: String) = all.any { it.id == id }

    /** A font that is missing leaves the choice alone and shows the system type meanwhile. */
    fun typeface(id: String): Typeface = when (id) {
        ReadingStyle.SYSTEM -> Typeface.DEFAULT
        SERIF -> Typeface.SERIF
        else -> faces[id] ?: bundled(id) ?: Typeface.DEFAULT
    }

    private fun bundled(id: String): Typeface? = BUNDLED[id]?.let { name ->
        try { Typeface.createFromAsset(assets, name).also { faces[id] = it } }
        catch (_: RuntimeException) { null } // A missing asset must not replace a saved choice.
    }

    private fun face(file: File): Face? {
        val title = title(file) ?: return null
        faces[file.name] = open(file) ?: return null
        return Face(file.name, title, file)
    }

    private fun open(file: File): Typeface? = try {
        // Before Android 8.1 a damaged file gives the font of the system instead of nothing.
        Typeface.Builder(file).build()?.takeIf { it != Typeface.DEFAULT }
    } catch (_: RuntimeException) { null }

    /** Copies a font file into the app and returns its name. */
    suspend fun add(context: Context, address: Uri): String? {
        problem = null
        val file = File(folder, UUID.randomUUID().toString())
        val face = withContext(Dispatchers.IO) {
            try {
                folder.mkdirs()
                var size = 0L
                context.contentResolver.openInputStream(address)?.use { from ->
                    file.outputStream().use { to ->
                        val part = ByteArray(65_536)
                        while (true) {
                            val count = from.read(part)
                            if (count < 0) break
                            size += count
                            if (size > LIMIT) break
                            to.write(part, 0, count)
                        }
                    }
                }
                if (size in 1..LIMIT) face(file) else null
            } catch (_: IOException) { null } catch (_: SecurityException) { null }
        }
        if (face == null) {
            file.delete()
            problem = "没有加入这个字体。请选择 32 MB 以内、没有损坏的 TTF 或 OTF 文件。"
            return null
        }
        if (all.any { it.title.trim().equals(face.title.trim(), ignoreCase = true) }) {
            faces.remove(file.name)
            file.delete()
            problem = "已有同名字体「${face.title}」，已保留原来的字体和选择。"
            return null
        }
        added = added + face
        return face.id
    }

    fun remove(face: Face) {
        faces.remove(face.id)
        face.file?.delete()
        added = added - face
    }

    companion object {
        const val SERIF = "serif"
        private const val LIMIT = 32L * 1024 * 1024
        private const val SANS = "SourceHanSansCN-Medium"
        /** Open fonts that come with the app, the same files as on the Mac and the iPhone. */
        private val BUNDLED = mapOf(ReadingStyle.TEXT to "${ReadingStyle.TEXT}.ttf", SANS to "$SANS.otf")
        private val OWN = listOf(Face(ReadingStyle.SYSTEM, "系统字体"), Face(ReadingStyle.TEXT, "霞鹜文楷"), Face(SANS, "思源黑体"), Face(SERIF, "衬线体（系统）"))

        /** The full name that the font file gives itself, the Chinese one first. Null for what is no font. */
        internal fun title(file: File): String? = try {
            RandomAccessFile(file, "r").use { from ->
                if (from.readInt() !in listOf(0x00010000, 0x4F54544F, 0x74727565)) return null
                val tables = from.readUnsignedShort()
                from.skipBytes(6)
                var names: ByteBuffer? = null
                for (table in 0 until tables) {
                    val tag = from.readInt()
                    from.readInt()
                    val start = from.readInt().toLong() and 0xffffffffL
                    val size = from.readInt()
                    if (tag == 0x6E616D65) {
                        if (size !in 6..1_000_000) return null
                        val bytes = ByteArray(size)
                        from.seek(start)
                        from.readFully(bytes)
                        names = ByteBuffer.wrap(bytes)
                        break
                    }
                }
                val table = names ?: return null
                val texts = table.getShort(4).toInt() and 0xffff
                (0 until (table.getShort(2).toInt() and 0xffff)).mapNotNull { index ->
                    val at = 6 + index * 12
                    fun number(place: Int) = table.getShort(at + place).toInt() and 0xffff
                    // Names for Windows, which every font of today has.
                    if (number(0) != 3 || number(6) != 4) return@mapNotNull null
                    number(4) to String(table.array(), texts + number(10), number(8), Charsets.UTF_16BE)
                }.filter { it.second.isNotBlank() }.minByOrNull { (language, _) -> when (language) { 0x0804 -> 0; 0x0409 -> 1; else -> 2 } }?.second?.take(60)
            }
        } catch (_: IOException) { null } catch (_: IndexOutOfBoundsException) { null }
    }
}

/** Han letters can be spread over a line only since Android 15. */
val canSpreadHan get() = Build.VERSION.SDK_INT >= 35

/** The bars of the system and the window before the first frame take the colours of the day or of the night. */
fun ComponentActivity.dress() {
    val appearance = (application as SparkApp).appearance
    val night = appearance.look.isNight(resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES)
    enableEdgeToEdge(SystemBarStyle.auto(android.graphics.Color.TRANSPARENT, android.graphics.Color.TRANSPARENT) { night },
                     SystemBarStyle.auto(android.graphics.Color.argb(0xE6, 0xFF, 0xFF, 0xFF), android.graphics.Color.argb(0x80, 0x1B, 0x1B, 0x1B)) { night })
    if (this is SparkActivity) window.setBackgroundDrawable(colors(appearance.palette, night).paper.toArgb().toDrawable())
}

/** The theme for an activity, which changes its bars before the content can set them for a page. */
@Composable
fun Dressed(dress: () -> Unit, content: @Composable () -> Unit) {
    DisposableEffect(isNight()) { dress(); onDispose {} }
    val context = LocalContext.current
    val look = (context.applicationContext as SparkApp).appearance.look
    // The system draws the first window before Spark runs, and keeps this for it. Older systems know only their own choice.
    LaunchedEffect(look) {
        if (Build.VERSION.SDK_INT >= 31) context.getSystemService(UiModeManager::class.java).setApplicationNightMode(when (look) {
            // The name says time of day, but for one app it stands for the choice of the system.
            DayNight.SYSTEM -> UiModeManager.MODE_NIGHT_AUTO
            DayNight.LIGHT -> UiModeManager.MODE_NIGHT_NO
            DayNight.DARK -> UiModeManager.MODE_NIGHT_YES
        })
    }
    SparkTheme(content = content)
}
