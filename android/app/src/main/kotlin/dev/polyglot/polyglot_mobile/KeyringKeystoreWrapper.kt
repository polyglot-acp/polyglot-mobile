package dev.polyglot.polyglot_mobile

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec

/**
 * Thread-safe AndroidKeyStore AES-256-GCM KEK wrapper backing
 * `polyglot-keyring`'s `keyring_create_with_callbacks` FFI boundary.
 *
 * Wire format for wrapped KEK bytes: `iv12 || ciphertextWithGcmTag`.
 *
 * Security invariants:
 * - Uses a dedicated AndroidKeyStore alias (`polyglot_keyring_kek_wrap_v1`)
 *   isolated from `SecretStoreHelper`.
 * - Prefers StrongBox hardware backing on API 28+, falling back to standard
 *   TEE when `StrongBoxUnavailableException` occurs and honestly reporting
 *   `"android_strongbox"` vs `"android_tee"` via [securityLevel].
 * - Never logs plaintext KEK bytes or wrapped ciphertext.
 */
class KeyringKeystoreWrapper(context: Context) {
    companion object {
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "polyglot_keyring_kek_wrap_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val IV_BYTES = 12
        private const val TAG_BYTES = 16
        private const val TAG_BITS = 128

        const val SECURITY_LEVEL_STRONGBOX = "android_strongbox"
        const val SECURITY_LEVEL_TEE = "android_tee"
    }

    private val appContext = context.applicationContext
    private val lock = Any()

    @Volatile
    private var resolvedSecurityLevel: String? = null

    /**
     * Returns the honest hardware root-key security tier backing [KEY_ALIAS]:
     * `"android_strongbox"` when confirmed StrongBox-backed, else `"android_tee"`.
     */
    fun securityLevel(): String = synchronized(lock) {
        resolvedSecurityLevel?.let { return it }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return SECURITY_LEVEL_TEE
        }
        return try {
            val key = getOrCreateSecretKeyLocked()
            val detected = detectKeySecurityLevelLocked(key)
            resolvedSecurityLevel = detected
            detected
        } catch (_: Throwable) {
            SECURITY_LEVEL_TEE
        }
    }

    /**
     * Wraps a plaintext KEK (typically 32 bytes) into `iv12 || ciphertextWithGcmTag`.
     * Returns `null` on failure so Java exceptions never escape back into C/Rust.
     */
    @Keep
    fun wrapKek(plaintext: ByteArray): ByteArray? {
        if (plaintext.isEmpty() || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return null
        }
        return synchronized(lock) {
            try {
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKeyLocked())
                val iv = cipher.iv
                if (iv == null || iv.size != IV_BYTES) {
                    return@synchronized null
                }
                val encrypted = cipher.doFinal(plaintext)
                val out = ByteArray(IV_BYTES + encrypted.size)
                System.arraycopy(iv, 0, out, 0, IV_BYTES)
                System.arraycopy(encrypted, 0, out, IV_BYTES, encrypted.size)
                out
            } catch (_: Throwable) {
                null
            }
        }
    }

    /**
     * Unwraps a previously wrapped KEK blob (`iv12 || ciphertextWithGcmTag`).
     * Returns `null` on failure so Java exceptions never escape back into C/Rust.
     */
    @Keep
    fun unwrapKek(wrapped: ByteArray): ByteArray? {
        if (wrapped.size <= IV_BYTES + TAG_BYTES || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return null
        }
        return synchronized(lock) {
            try {
                val key = getExistingSecretKeyLocked() ?: return@synchronized null
                val iv = wrapped.copyOfRange(0, IV_BYTES)
                val cipherBytes = wrapped.copyOfRange(IV_BYTES, wrapped.size)
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, iv))
                cipher.doFinal(cipherBytes)
            } catch (_: Throwable) {
                null
            }
        }
    }

    /**
     * Deletes the wrapping key material from AndroidKeyStore.
     */
    @Keep
    fun deleteKek(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return false
        }
        return synchronized(lock) {
            try {
                val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
                if (keyStore.containsAlias(KEY_ALIAS)) {
                    keyStore.deleteEntry(KEY_ALIAS)
                }
                resolvedSecurityLevel = null
                true
            } catch (_: Throwable) {
                false
            }
        }
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun getExistingSecretKeyLocked(): SecretKey? {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        return keyStore.getKey(KEY_ALIAS, null) as? SecretKey
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun getOrCreateSecretKeyLocked(): SecretKey {
        getExistingSecretKeyLocked()?.let { existing ->
            if (resolvedSecurityLevel == null) {
                resolvedSecurityLevel = detectKeySecurityLevelLocked(existing)
            }
            return existing
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && hasStrongBoxFeature()) {
            try {
                val strongBoxKey = generateKeyLocked(useStrongBox = true)
                resolvedSecurityLevel = SECURITY_LEVEL_STRONGBOX
                return strongBoxKey
            } catch (_: StrongBoxUnavailableException) {
                // Fall back to standard hardware-backed TEE below.
            } catch (_: Throwable) {
                // Some OEMs wrap StrongBoxUnavailableException in ProviderException.
            }
        }
        val teeKey = generateKeyLocked(useStrongBox = false)
        resolvedSecurityLevel = SECURITY_LEVEL_TEE
        return teeKey
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun generateKeyLocked(useStrongBox: Boolean): SecretKey {
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            KEYSTORE_PROVIDER,
        )
        val builder = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
        if (useStrongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            builder.setIsStrongBoxBacked(true)
        }
        keyGenerator.init(builder.build())
        return keyGenerator.generateKey()
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun detectKeySecurityLevelLocked(key: SecretKey): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return try {
                val factory = SecretKeyFactory.getInstance(key.algorithm, KEYSTORE_PROVIDER)
                val info = factory.getKeySpec(key, KeyInfo::class.java) as? KeyInfo
                if (info?.securityLevel == KeyProperties.SECURITY_LEVEL_STRONGBOX) {
                    SECURITY_LEVEL_STRONGBOX
                } else {
                    SECURITY_LEVEL_TEE
                }
            } catch (_: Throwable) {
                SECURITY_LEVEL_TEE
            }
        }
        return resolvedSecurityLevel ?: SECURITY_LEVEL_TEE
    }

    private fun hasStrongBoxFeature(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            appContext.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)
}
