package dev.sparkcloud.spark2

import android.app.Application
import android.content.Intent
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.Network
import android.os.Bundle
import android.os.Handler
import android.os.SystemClock
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import dev.sparkcloud.spark2.core.DeviceStore
import dev.sparkcloud.spark2.core.HttpsTransport
import dev.sparkcloud.spark2.core.LocalLibrary
import dev.sparkcloud.spark2.core.MobileSession
import dev.sparkcloud.spark2.core.ModelKeys
import dev.sparkcloud.spark2.core.NoteDraft
import dev.sparkcloud.spark2.core.Standalone
import dev.sparkcloud.spark2.core.Transport
import dev.sparkcloud.spark2.core.Vault
import dev.sparkcloud.spark2.core.writeBrief
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

open class SparkApp : Application() {
    private val root by lazy { File(filesDir, "Library") }
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    /** Whether the person sees Spark. */
    var isInFront = false
        private set
    /** Whether there is a network at all. Only told while the person sees Spark. */
    val isOnline = MutableStateFlow(true)
    private var began = 0L
    protected open val devices: DeviceStore by lazy { KeystoreStore(this) }
    protected open val macDevices: DeviceStore by lazy { KeystoreStore(this, "mac") }
    protected open val transport: Transport by lazy { HttpsTransport() }
    protected open val feedReader: dev.sparkcloud.spark2.core.WebLoader? = null
    protected open val keys: ModelKeys by lazy { KeystoreKeys(this) }

    /** Belongs to the process, so that turning the phone or closing the window does not end a pairing or the reading of a page. */
    val usb by lazy { MacAccessory(this) }
    val session by lazy {
        MobileSession(devices, transport, scope, notes = File(filesDir, "Reading"),
                      standalone = PageCapture(this).let { capture -> Standalone(LocalLibrary(root, relatedBoundaries = ::chineseBoundaries), capture, Pictures, keys, listener(this, { capture.isOffline }) { isInFront }, SiteBrowser(this) { capture.isOffline }, feedReader) { capture.isOffline } }, macStore = macDevices,
                      personalTransport = dev.sparkcloud.spark2.core.PersonalTransport(transport) { usb.port })
            .also { mobile ->
                WorkService.follow(this, mobile)
                tidy(mobile)
                scope.launch {
                    mobile.connection.collect { mobile.work { mobile.runServiceBatches() } }
                }
                scope.launch {
                    mobile.librarySync.collectLatest { sync ->
                        sync?.state?.map { it.isWorking }?.distinctUntilChanged()?.drop(1)?.collect { working ->
                            if (!working) mobile.work { mobile.runServiceBatches() }
                        }
                    }
                }
            }
    }

    /** Files that another app was given, and those that stayed behind when the system ended Spark. */
    private fun tidy(session: MobileSession) {
        scope.launch {
            // Somebody may still have one open. Nobody reads for a day without a break.
            withContext(Dispatchers.IO) { leftovers(cacheDir).filter { System.currentTimeMillis() - it.lastModified() > 86_400_000 }.forEach { it.delete() } }
            // What came from a service goes with its connection.
            var isConnected = false
            session.connection.collect { now ->
                if (now == null && isConnected) withContext(Dispatchers.IO) { leftovers(cacheDir).forEach { it.delete() } }
                isConnected = now != null
            }
        }
    }

    fun shown(on: Boolean) {
        isInFront = on
        began = SystemClock.elapsedRealtime()
        // The network came back while the person was reading.
        val networks = getSystemService(ConnectivityManager::class.java)
        if (on) isOnline.value = networks.activeNetwork != null
        if (on) networks.registerDefaultNetworkCallback(network, Handler(mainLooper)) else networks.unregisterNetworkCallback(network)
    }

    private val network = object : ConnectivityManager.NetworkCallback() {
        /** The network of the last time, also of before Spark left the screen. */
        private var last: Network? = null

        override fun onLost(network: Network) { isOnline.value = false }

        // The system also tells of the network that was there all along, just after Spark has begun its work.
        override fun onAvailable(network: Network) {
            val returning = !isOnline.value
            if (last != null && last != network) session.work { session.episodes?.networkChanged() }
            last = network
            isOnline.value = true
            val changed = SystemClock.elapsedRealtime() - began > 5_000
            if (returning || changed) session.work { session.runServiceBatches() }
            if (changed) {
                session.work { session.episodes?.resume(); session.writeBrief() }
                session.reconnect()
            }
        }
    }
    val look by lazy { ListLook(getSharedPreferences("look", MODE_PRIVATE)) }
    val appearance by lazy { Appearance(getSharedPreferences("appearance", MODE_PRIVATE), FontShelf(File(filesDir, "Fonts"), assets)) }
    val formulas by lazy { Formulas(this) }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level >= TRIM_MEMORY_BACKGROUND) formulas.forget()
    }

    val note by lazy { NoteDraft(root) }
    /** It has nothing to do with the library, and a backup or another phone never gets it. */
    val vault by lazy { Vault(File(noBackupFilesDir, "Vault"), scope) }
    val vaultKey by lazy { VaultKey(this) }
}

/** What Spark puts into the cache under a name of its own, apart from the audio of an episode. */
internal fun leftovers(cache: File): List<File> =
    File(cache, "lent").listFiles().orEmpty().toList() + cache.listFiles().orEmpty().filter { it.isFile && (it.name.startsWith("PDFBox") || it.name.startsWith("page") && it.name.endsWith(".pdf")) }

class SparkActivity : ComponentActivity() {
    /** Another page was opened from Spark, and an answer is expected from it. */
    private var asked = false
    private val app get() = application as SparkApp
    private val session get() = app.session

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        dress()
        session.restore()
        roomy()
        session.mac?.let { mac ->
            lifecycleScope.launch {
                combine(app.usb.state, mac.state) { usb, state ->
                    usb == MacAccessory.State.CONNECTED && state.isWorking
                }.distinctUntilChanged().collect { transferring ->
                    val flag = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                    if (transferring) window.addFlags(flag) else window.clearFlags(flag)
                }
            }
        }
        // An activity that comes back still carries the link of its first start.
        if (savedInstanceState == null) read(intent) else forgetLink()
        setContent { Dressed(::dress) { RootScreen(session, app.note) } }
    }

    /** The bars of the system take the colours of the day or of the night. */
    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        dress()
        roomy()
    }

    /** A phone that has opened wide once has room for the large files of the Mac. */
    private fun roomy() { if (resources.configuration.smallestScreenWidthDp >= 600) session.mac?.takesLarge = true }

    override fun onStart() {
        super.onStart()
        TrackingAlarm.schedule(this)
        asked = false
        app.shown(true)
        app.usb.inspect()
        app.vault.back()
        session.resume()
        session.work { session.runServiceBatches() }
        // Today's brief, when it is time for one. Without a network it waits for one.
        if (app.isOnline.value) session.work { session.writeBrief() }
        WorkService.start(app)
    }

    override fun onStop() {
        super.onStop()
        app.shown(false)
        app.vault.leave()
        session.flush()
        // What the reader did last goes to the service while the system still lets Spark run.
        session.work { session.leave() }
        // Not while a chooser or the camera of another app is to answer: the change could end what waits for it.
        if (!asked && !isChangingConfigurations) AppIcon.apply(this, getSharedPreferences("appearance", MODE_PRIVATE))
    }

    @Deprecated("Deprecated in Java")
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        // A plain start comes through here too, with no number.
        if (requestCode >= 0) asked = true
        @Suppress("DEPRECATION")
        super.startActivityForResult(intent, requestCode, options)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        app.usb.inspect()
        read(intent)
    }

    /** The link holds a one-time code. It is read once and never stored. */
    private fun read(intent: Intent) {
        val link = intent.data?.toString()
        if (link != null && intent.action == Intent.ACTION_VIEW && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            session.open(link)
        }
        forgetLink()
    }

    private fun forgetLink() { if (intent.data != null) intent = Intent(this, SparkActivity::class.java) }
}

private fun chineseBoundaries(text: String): Set<Int> {
    val words = android.icu.text.BreakIterator.getWordInstance(java.util.Locale.SIMPLIFIED_CHINESE)
    words.setText(text)
    return generateSequence(words.first()) { words.next().takeIf { it >= 0 } }.toSet()
}
