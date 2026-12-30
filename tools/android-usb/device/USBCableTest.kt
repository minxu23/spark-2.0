package dev.sparkcloud.spark2

import androidx.test.platform.app.InstrumentationRegistry
import dev.sparkcloud.spark2.core.*
import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.first
import org.junit.Test

/** Only injected into the disposable instrumentation build by usb.gradle. */
class USBCableTest {
    @Test fun roundTrip() = runBlocking {
        val app = InstrumentationRegistry.getInstrumentation().targetContext.applicationContext as SparkApp
        check(app.packageName.matches(Regex("dev[.]sparkcloud[.]spark2[.]beta[.]cableprobe[a-z0-9]*")))
        val aoa = InstrumentationRegistry.getArguments().getString("accessory") == "true"
        if (aoa) withContext(Dispatchers.Main) {
            app.usb.inspect()
            if (app.usb.state.value == MacAccessory.State.AVAILABLE) app.usb.connect()
            withTimeout(180000) { app.usb.state.first { it == MacAccessory.State.CONNECTED } }
        }
        val root = app.filesDir
        val session = app.session
        val library = checkNotNull(session.library)
        val mac = checkNotNull(session.mac)
        val link = File(root, "pair").let { it.readText().also { _ -> it.delete() } }
        val parsed = PairingLink.parse(link)
        check(parsed.service == ServiceMode.PERSONAL && parsed.route.addresses == listOf("https://127.0.0.1:19876"))
        check(!mac.state.value.isPaired && File(library.root,"Documents").list().isNullOrEmpty())
        library.collect(Clip("Fold USB", text = "USB-return-123"))
        withTimeout(120000) {
            withContext(Dispatchers.Main) {
                session.showLibrary()
                session.open(link)
                check(session.pairing.value is MobileSession.Pairing.Confirm)
                session.confirmPairing("Spark USB fixture", true)
            }
            val waiting = session.pairing.first { it !is MobileSession.Pairing.Sending }
            check(waiting is MobileSession.Pairing.Waiting) { "Pair failed: ${(waiting as? MobileSession.Pairing.Failed)?.message}" }
            File(root,"approval").writeText(checkNotNull(waiting.status.digits))
            session.pairing.first { it !is MobileSession.Pairing.Waiting }
            check(mac.state.value.isPaired)
            withContext(Dispatchers.Main) {
                repeat(3) { round ->
                    mac.run()
                    val state = mac.state.value
                    check(state.last != null && !state.isAway && state.problem == null && state.unsent.isEmpty()) {
                        "Sync failed round $round, completed=${state.last != null}, paired=${state.isPaired}: ${state.problem}, away=${state.isAway}, pending=${state.unsent.size}"
                    }
                }
            }
            if (aoa) check(app.usb.port != null)
            if (InstrumentationRegistry.getArguments().getString("reconnect") == "true") {
                val before = mac.state.value.last
                File(root, "disconnect").createNewFile()
                withTimeout(15000) { app.usb.state.first { it == MacAccessory.State.AVAILABLE } }
                check(app.usb.port == null)
                withTimeout(20000) { while (!File(root, "reconnect").exists()) delay(100) }
                withContext(Dispatchers.Main) {
                    app.usb.connect()
                    withTimeout(10000) { app.usb.state.first { it == MacAccessory.State.CONNECTED } }
                    mac.run()
                }
                val after = mac.state.value
                check(after.isPaired && after.last != before && after.problem == null && !after.isAway)
            }
            val docs = File(library.root, "Documents").listFiles()!!.filter { File(it,"entry.json").isFile }
            check(docs.size == 2) { "Expected two documents, got ${docs.size}" }
            check(docs.count { library.content(it.name).body.contains("合成资料") } == 1)
            val payload = docs.flatMap { File(it,"files").listFiles().orEmpty().toList() }.single().readBytes()
            check(payload.size == 1024 * 1024 + 123 && payload.indices.all { payload[it] == it.toByte() })
        }
        Unit
    }
}
