package dev.sparkcloud.spark2

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import dev.sparkcloud.spark2.core.DeviceStore
import dev.sparkcloud.spark2.core.ModelKeys
import dev.sparkcloud.spark2.core.SavedDevice
import dev.sparkcloud.spark2.core.replace
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** A file that only a key inside this phone can open. No backup, no transfer to another phone, nothing shared with Spark 1.0. */
private class SealedFile(context: Context, name: String) {
    private val file = File(context.noBackupFilesDir, name)
    private val alias = "spark2.$name"
    private val keys by lazy { KeyStore.getInstance(PROVIDER).apply { load(null) } }

    private fun key(): SecretKey? = keys.getKey(alias, null) as? SecretKey

    private fun newKey(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
        init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build())
        generateKey()
    }

    /** What [read] cannot use is taken away. */
    fun <T : Any> load(read: (ByteArray) -> T?): T? {
        if (!file.exists()) return null
        try {
            val data = file.readBytes()
            val key = key()
            if (key != null && data.size > IV) {
                val cipher = Cipher.getInstance(CIPHER)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, IV))
                read(cipher.doFinal(data, IV, data.size - IV))?.let { return it }
            }
        } catch (_: AEADBadTagException) {
            // Damaged, or written with a key that is gone.
        } catch (_: IOException) {
            return null
        } catch (_: GeneralSecurityException) {
            // The key store may only be busy. The file stays for the next start.
            return null
        } catch (_: ProviderException) {
            return null
        }
        clear()
        return null
    }

    /** The file is replaced in one step, so after a fault the earlier content that works is still there. */
    fun save(data: ByteArray): Boolean = try {
        val cipher = Cipher.getInstance(CIPHER)
        cipher.init(Cipher.ENCRYPT_MODE, key() ?: newKey())
        file.replace(cipher.iv + cipher.doFinal(data))
        true
    } catch (_: IOException) {
        false
    } catch (_: GeneralSecurityException) {
        false
    } catch (_: ProviderException) {
        false
    }

    fun clear(): Boolean {
        file.delete()
        return !file.exists()
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val CIPHER = "AES/GCM/NoPadding"
        /** Bytes. The key store always chooses this many. */
        const val IV = 12
    }
}

/** The connection to a service. */
/** [name] tells the credential of a service from that of the person's own Mac. */
class KeystoreStore(context: Context, name: String = "device") : DeviceStore {
    private val file = SealedFile(context, name)

    override fun load(): SavedDevice? = file.load(SavedDevice::decoded)
    override fun save(device: SavedDevice): Boolean = file.save(device.encoded())
    override fun clear(): Boolean = file.clear()
}

/** The keys of the model services, one file each. */
class KeystoreKeys(private val context: Context) : ModelKeys {
    private fun file(name: String) = SealedFile(context, "model-$name")

    override fun key(name: String): String? = file(name).load { String(it).ifEmpty { null } }
    override fun set(name: String, key: String): Boolean = if (key.isEmpty()) file(name).clear() else file(name).save(key.toByteArray())
}
