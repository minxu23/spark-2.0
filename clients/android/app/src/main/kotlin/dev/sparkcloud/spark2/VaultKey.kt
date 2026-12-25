package dev.sparkcloud.spark2

import android.app.Activity
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import androidx.annotation.RequiresApi
import dev.sparkcloud.spark2.core.replace
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine

/**
 * Opens the vault with a finger or a face.
 *
 * The data key lies encrypted beside the vault. The key for that is inside the phone, which uses it only right after a
 * strong check and throws it away as soon as another finger or face is added. The password always works.
 */
class VaultKey(context: Context) {
    private val file = File(File(context.noBackupFilesDir, "Vault"), "key")
    private val keys by lazy { KeyStore.getInstance(PROVIDER).apply { load(null) } }
    private val canAsk = Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
        context.getSystemService(BiometricManager::class.java)?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS

    /** This phone has a finger or a face that is good enough. */
    val isPossible get() = canAsk
    val isKept get() = canAsk && file.exists()

    fun forget() {
        file.delete()
        try { keys.deleteEntry(ALIAS) } catch (_: GeneralSecurityException) {} catch (_: ProviderException) {}
    }

    /** Null when the person turned back or it did not work. */
    suspend fun keep(activity: Activity, key: ByteArray): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !canAsk) return false
        return try {
            forget()
            val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, newKey()) }
            val open = ask(activity, cipher, "下次用指纹或面容解锁") ?: return false
            file.parentFile!!.mkdirs()
            file.replace(open.iv + open.doFinal(key))
            true
        } catch (_: IOException) { false } catch (_: GeneralSecurityException) { false } catch (_: ProviderException) { false } finally { key.fill(0) }
    }

    /** The key of the vault, or null. What cannot be used any more is forgotten. */
    suspend fun read(activity: Activity): ByteArray? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || !canAsk) return null
        return try {
            if (!file.exists()) return null
            val data = file.readBytes()
            val key = keys.getKey(ALIAS, null) as? SecretKey ?: return null.also { forget() }
            val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, data, 0, IV)) }
            ask(activity, cipher, "解锁保险箱")?.doFinal(data, IV, data.size - IV)
        } catch (_: KeyPermanentlyInvalidatedException) { forget(); null } catch (_: IOException) { null } catch (_: GeneralSecurityException) { null } catch (_: ProviderException) { null }
    }

    private fun newKey(): SecretKey = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER).run {
        val wish = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256)
            .setUserAuthenticationRequired(true).setInvalidatedByBiometricEnrollment(true)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) wish.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
        init(wish.build())
        generateKey()
    }

    @RequiresApi(Build.VERSION_CODES.R)
    private suspend fun ask(activity: Activity, cipher: Cipher, title: String): Cipher? = suspendCancellableCoroutine { answer ->
        val stop = CancellationSignal()
        answer.invokeOnCancellation { stop.cancel() }
        fun end(cipher: Cipher?) { if (answer.isActive) answer.resume(cipher) }
        BiometricPrompt.Builder(activity).setTitle(title).setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_STRONG)
            .setNegativeButton("用密码", activity.mainExecutor) { _, _ -> end(null) }.build()
            .authenticate(BiometricPrompt.CryptoObject(cipher), stop, activity.mainExecutor, object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = end(result.cryptoObject?.cipher)
                override fun onAuthenticationError(code: Int, words: CharSequence) = end(null)
            })
    }

    private companion object {
        const val PROVIDER = "AndroidKeyStore"
        const val ALIAS = "spark2.vault"
        const val CIPHER = "AES/GCM/NoPadding"
        const val IV = 12
    }
}
