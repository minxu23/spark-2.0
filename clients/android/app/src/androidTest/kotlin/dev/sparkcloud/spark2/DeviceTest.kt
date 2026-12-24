package dev.sparkcloud.spark2.core

import androidx.test.platform.app.InstrumentationRegistry
import dev.sparkcloud.spark2.KeystoreStore
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

fun sampleText() = InstrumentationRegistry.getInstrumentation().context.assets.open("mobile-samples.json").reader().readText()

/** The credential store, which needs the key store of a phone. It uses its own file and key, not those of the app. */
class DeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val file = File(context.noBackupFilesDir, "test")
    private val device = SavedDevice(ServiceMode.TEAM, ServiceRoute(listOf("https://a.local:18763"), "ab".repeat(32)), "t".repeat(43))

    @Test fun credentialSurvivesARestartAndIsNotReadable() {
        assertTrue(KeystoreStore(context, "test").save(device))
        assertEquals(device, KeystoreStore(context, "test").load())
        assertFalse(device.token in String(file.readBytes(), Charsets.ISO_8859_1))
        assertTrue(KeystoreStore(context, "test").clear())
        assertNull(KeystoreStore(context, "test").load())
    }

    @Test fun aDamagedFileIsRemoved() {
        val store = KeystoreStore(context, "test")
        for (damage in listOf<(ByteArray) -> ByteArray>({ it.apply { this[size - 1] = (this[size - 1] + 1).toByte() } }, { it.copyOf(5) })) {
            assertTrue(store.save(device))
            file.writeBytes(damage(file.readBytes()))
            assertNull(store.load())
            assertFalse(file.exists())
        }
    }
}
