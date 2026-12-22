package dev.polyglot.polyglot_mobile

import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.annotation.RequiresApi
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Native Android API 23+ [KeyStore] ("AndroidKeyStore") AES-256-GCM secret
 * helper with zero external Gradle dependencies.
 *
 * Format: "enc:v1:" + Base64.NO_WRAP(iv12Bytes || cipherBytesWithGcmTag)
 */
class SecretStoreHelper {
    companion object {
        const val CHANNEL_NAME = "dev.polyglot.polyglot_mobile/secrets"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val KEY_ALIAS = "polyglot_pda_secret_key_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val PREFIX = "enc:v1:"
        private const val IV_BYTES = 12
        private const val TAG_BITS = 128
    }

    private val lock = Any()

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isAvailable" -> result.success(isAvailable())
            "encrypt" -> {
                val plaintext = call.argument<String>("plaintext")
                    ?: return result.error("INVALID_ARG", "Missing plaintext", null)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    return result.error("UNSUPPORTED_SDK", "Requires API 23+", null)
                }
                try {
                    result.success(encrypt(plaintext))
                } catch (err: Exception) {
                    result.error("ENCRYPT_FAILED", err.message ?: "Encrypt failed", null)
                }
            }
            "decrypt" -> {
                val payload = call.argument<String>("payload")
                    ?: return result.error("INVALID_ARG", "Missing payload", null)
                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                    return result.error("UNSUPPORTED_SDK", "Requires API 23+", null)
                }
                try {
                    result.success(decrypt(payload))
                } catch (err: Exception) {
                    result.error("DECRYPT_FAILED", err.message ?: "Decrypt failed", null)
                }
            }
            else -> result.notImplemented()
        }
    }

    fun isAvailable(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
        return try {
            KeyStore.getInstance(KEYSTORE_PROVIDER).load(null)
            true
        } catch (_: Exception) {
            false
        }
    }

    @RequiresApi(Build.VERSION_CODES.M)
    fun encrypt(plaintext: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateSecretKey())
        val iv = cipher.iv
        require(iv != null && iv.size == IV_BYTES) { "Unexpected GCM IV length" }
        val encrypted = cipher.doFinal(plaintext.toByteArray(StandardCharsets.UTF_8))
        val combined = ByteArray(iv.size + encrypted.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(encrypted, 0, combined, iv.size, encrypted.size)
        return PREFIX + Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    @RequiresApi(Build.VERSION_CODES.M)
    fun decrypt(payload: String): String {
        require(payload.startsWith(PREFIX)) { "Unsupported ciphertext format" }
        val combined = Base64.decode(payload.substring(PREFIX.length), Base64.NO_WRAP)
        require(combined.size > IV_BYTES) { "Truncated AES-GCM payload" }
        val iv = combined.copyOfRange(0, IV_BYTES)
        val cipherBytes = combined.copyOfRange(IV_BYTES, combined.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateSecretKey(), GCMParameterSpec(TAG_BITS, iv))
        return String(cipher.doFinal(cipherBytes), StandardCharsets.UTF_8)
    }

    @RequiresApi(Build.VERSION_CODES.M)
    private fun getOrCreateSecretKey(): SecretKey = synchronized(lock) {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            KEYSTORE_PROVIDER,
        )
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .setRandomizedEncryptionRequired(true)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }
}
