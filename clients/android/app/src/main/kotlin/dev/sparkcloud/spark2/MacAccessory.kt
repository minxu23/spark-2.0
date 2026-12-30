package dev.sparkcloud.spark2

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.usb.UsbAccessory
import android.hardware.usb.UsbManager
import androidx.core.content.ContextCompat
import dev.sparkcloud.spark2.core.AccessoryLink
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** Android Open Accessory. Permission to open a USB file never replaces Spark pairing. */
class MacAccessory(private val app: SparkApp) {
    enum class State { ABSENT, AVAILABLE, ASKING, CONNECTED }
    private val status = MutableStateFlow(State.ABSENT)
    val state = status.asStateFlow()
    private val manager: UsbManager? = app.getSystemService(UsbManager::class.java)
    private val permission = app.packageName + ".USB_PERMISSION"
    @Volatile private var link: AccessoryLink? = null
    private var opening = false
    private var paused = false
    private var generation = 0
    val port: Int? get() = link?.port

    private fun current() = try {
        manager?.accessoryList?.firstOrNull { it.manufacturer == "Spark" && it.model == "Spark Personal" && it.version == "1" }
    } catch (_: SecurityException) { null }

    private val events = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == UsbManager.ACTION_USB_ACCESSORY_DETACHED) {
                paused = false
                generation++
                link?.close()
                link = null
                status.value = State.ABSENT
            } else inspect()
        }
    }

    init {
        if (manager != null) ContextCompat.registerReceiver(app, events, IntentFilter(permission).apply {
            addAction(UsbManager.ACTION_USB_ACCESSORY_DETACHED)
            addAction(UsbManager.ACTION_USB_ACCESSORY_ATTACHED)
        }, ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    fun inspect() {
        val manager = manager ?: return
        val accessory = current()
        if (accessory == null) {
            paused = false
            generation++
            link?.close()
            link = null
            status.value = State.ABSENT
        } else if (link == null && !opening) {
            if (!paused && manager.hasPermission(accessory)) open(accessory) else status.value = State.AVAILABLE
        }
    }

    fun pause() {
        paused = true
        generation++
        link?.close()
        link = null
        status.value = State.AVAILABLE
    }

    fun connect() {
        paused = false
        val manager = manager ?: return
        val accessory = current() ?: return inspect()
        if (manager.hasPermission(accessory)) return inspect()
        status.value = State.ASKING
        val response = PendingIntent.getBroadcast(app, 0, Intent(permission).setPackage(app.packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        try { manager.requestPermission(accessory, response) } catch (_: SecurityException) { status.value = State.AVAILABLE }
    }

    private fun open(accessory: UsbAccessory) {
        val manager = manager ?: return
        val requested = ++generation
        opening = true
        app.scope.launch {
            val made = withContext(Dispatchers.IO) {
                try {
                    val descriptor = manager.openAccessory(accessory) ?: return@withContext null
                    try {
                        val fd = descriptor.fileDescriptor
                        AccessoryLink(FileInputStream(fd), FileOutputStream(fd), descriptor) { ended ->
                            app.scope.launch {
                                if (link === ended) {
                                    paused = true
                                    link = null
                                    status.value = if (current() == null) State.ABSENT else State.AVAILABLE
                                }
                            }
                        }
                    } catch (error: IOException) {
                        descriptor.close()
                        throw error
                    }
                } catch (_: IOException) { null } catch (_: SecurityException) { null }
            }
            opening = false
            if (requested != generation || current() != accessory) {
                made?.close()
                return@launch inspect()
            }
            if (made == null) {
                status.value = State.AVAILABLE
                return@launch
            }
            link = made
            made.start()
            status.value = State.CONNECTED
            val mac = app.session.mac ?: return@launch
            if (app.isInFront && mac.state.value.isPaired) mac.run()
        }
    }
}
