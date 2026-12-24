package dev.sparkcloud.spark2

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import dev.sparkcloud.spark2.core.DeviceStore
import dev.sparkcloud.spark2.core.SavedDevice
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
class KeystoreStore(context: Context, name: String = "device") : DeviceStore {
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

    override fun load(): SavedDevice? {
        if (!file.exists()) return null
        try {
            val data = file.readBytes()
            val key = key()
            if (key != null && data.size > IV) {
                val cipher = Cipher.getInstance(CIPHER)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, IV))
                SavedDevice.decoded(cipher.doFinal(data, IV, data.size - IV))?.let { return it }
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

    override fun save(device: SavedDevice): Boolean {
        // It is written again at every start, so a fault must not cost the pairing that works.
        val old = load()
        val next = File(file.path + ".new")
        val saved = try {
            val cipher = Cipher.getInstance(CIPHER)
            cipher.init(Cipher.ENCRYPT_MODE, key() ?: newKey())
            next.writeBytes(cipher.iv + cipher.doFinal(device.encoded()))
            next.renameTo(file)
        } catch (_: IOException) {
            false
        } catch (_: GeneralSecurityException) {
            false
        } catch (_: ProviderException) {
            false
        }
        if (!saved && old?.token != device.token) clear()
        return saved
    }

    override fun clear(): Boolean {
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
