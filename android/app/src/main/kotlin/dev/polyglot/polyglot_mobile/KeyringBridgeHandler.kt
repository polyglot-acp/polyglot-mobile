package dev.polyglot.polyglot_mobile

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.nio.charset.StandardCharsets
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.locks.ReentrantReadWriteLock
import kotlin.concurrent.read
import kotlin.concurrent.write

/**
 * Low-level JNI declarations backed by `libkeyring_jni.so`.
 */
internal object KeyringNativeBridge {
    private val jniLoaded: Boolean = try {
        System.loadLibrary("keyring_jni")
        true
    } catch (_: UnsatisfiedLinkError) {
        false
    }

    fun isJniLoaded(): Boolean = jniLoaded

    external fun nativeIsLibraryAvailable(): Boolean

    external fun nativeCreateWithCallbacks(
        configJsonUtf8: ByteArray,
        wrapper: KeyringKeystoreWrapper,
        errorOut: Array<ByteArray?>,
    ): Long

    external fun nativeCallControlJson(
        handle: Long,
        requestJsonUtf8: ByteArray,
    ): ByteArray

    external fun nativeCallDataJson(
        handle: Long,
        requestJsonUtf8: ByteArray,
    ): ByteArray

    external fun nativeDestroy(handle: Long)
}

/**
 * Platform-channel handler (`dev.polyglot.polyglot_mobile/keyring`) bridging
 * Dart `MethodChannelKeyringClient` to the embedded Rust `libkeyring_ffi.so`
 * handle via [KeyringNativeBridge] and [KeyringKeystoreWrapper].
 *
 * Threading & lifecycle invariants:
 * - All blocking `keyring_create_with_callbacks`, `keyring_call_control_json`,
 *   `keyring_call_data_json`, and `keyring_destroy` calls execute on a
 *   dedicated background IO [ExecutorService], never on the Android UI thread.
 * - A [ReentrantReadWriteLock] allows concurrent Control/Data RPC calls while
 *   guaranteeing `nativeDestroy` runs strictly after all in-flight calls return.
 * - `openAuthorizeUrl` enforces strict `https://` URLs with a non-empty host to
 *   prevent scheme injection.
 */
class KeyringBridgeHandler(context: Context) {
    companion object {
        const val CHANNEL_NAME = "dev.polyglot.polyglot_mobile/keyring"
        private const val VAULT_DIR_NAME = "keyring_vault"
        private const val BACKEND_ID = "android-keystore"
        private const val WORKER_THREADS = 2
    }

    private val appContext = context.applicationContext
    private val keystoreWrapper = KeyringKeystoreWrapper(appContext)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newFixedThreadPool(WORKER_THREADS)
    private val handleLock = ReentrantReadWriteLock()

    @Volatile
    private var nativeHandle: Long = 0L

    @Volatile
    private var disposed: Boolean = false

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "callControlJson" -> {
                val requestJson = call.argument<String>("requestJson")
                    ?: return result.error("INVALID_ARG", "Missing requestJson", null)
                dispatchJsonAsync(requestJson, isControl = true, result = result)
            }
            "callDataJson" -> {
                val requestJson = call.argument<String>("requestJson")
                    ?: return result.error("INVALID_ARG", "Missing requestJson", null)
                dispatchJsonAsync(requestJson, isControl = false, result = result)
            }
            "openAuthorizeUrl" -> {
                val rawUrl = call.argument<String>("url")?.trim() ?: ""
                val uri = try {
                    Uri.parse(rawUrl)
                } catch (_: Exception) {
                    null
                }
                val isHttps = uri != null &&
                    uri.scheme?.equals("https", ignoreCase = true) == true &&
                    !uri.host.isNullOrBlank()
                if (!isHttps) {
                    result.error(
                        "INVALID_URL",
                        "Only https:// URLs with a valid host are allowed for OAuth authorization.",
                        null,
                    )
                    return
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW, uri).apply {
                        addCategory(Intent.CATEGORY_BROWSABLE)
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    appContext.startActivity(intent)
                    result.success(true)
                } catch (err: Exception) {
                    result.error(
                        "LAUNCH_FAILED",
                        err.message ?: "Failed to launch browser for OAuth authorization.",
                        null,
                    )
                }
            }
            "dispose" -> {
                if (disposed || executor.isShutdown) {
                    result.success(true)
                    return
                }
                try {
                    executor.execute {
                        destroyHandleLocked()
                        mainHandler.post { result.success(true) }
                    }
                } catch (_: RejectedExecutionException) {
                    result.success(true)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun dispatchJsonAsync(
        requestJson: String,
        isControl: Boolean,
        result: MethodChannel.Result,
    ) {
        if (disposed || executor.isShutdown) {
            result.success(
                buildVaultUnavailableJson("Keyring bridge has been disposed."),
            )
            return
        }
        try {
            executor.execute {
                val responseJson = executePlaneJson(requestJson, isControl)
                mainHandler.post {
                    result.success(responseJson)
                }
            }
        } catch (_: RejectedExecutionException) {
            result.success(
                buildVaultUnavailableJson("Keyring bridge has been disposed."),
            )
        }
    }

    private fun executePlaneJson(requestJson: String, isControl: Boolean): String {
        if (disposed) {
            return buildVaultUnavailableJson("Keyring bridge has been disposed.")
        }
        if (!KeyringNativeBridge.isJniLoaded() || !KeyringNativeBridge.nativeIsLibraryAvailable()) {
            return buildVaultUnavailableJson(
                "libkeyring_ffi.so is not bundled in this Android build.",
            )
        }

        val initError = ensureHandleInitialized()
        if (initError != null) {
            return initError
        }

        return handleLock.read {
            val handle = nativeHandle
            if (disposed || handle == 0L) {
                return@read buildVaultUnavailableJson("Keyring native handle is closed.")
            }
            try {
                val reqBytes = requestJson.toByteArray(StandardCharsets.UTF_8)
                val respBytes = if (isControl) {
                    KeyringNativeBridge.nativeCallControlJson(handle, reqBytes)
                } else {
                    KeyringNativeBridge.nativeCallDataJson(handle, reqBytes)
                }
                String(respBytes, StandardCharsets.UTF_8)
            } catch (err: Throwable) {
                buildVaultUnavailableJson(
                    err.message ?: "Native keyring FFI dispatch failed.",
                )
            }
        }
    }

    private fun ensureHandleInitialized(): String? {
        if (nativeHandle != 0L) return null
        return handleLock.write {
            if (disposed) {
                return@write buildVaultUnavailableJson("Keyring bridge has been disposed.")
            }
            if (nativeHandle != 0L) return@write null

            val vaultDir = File(appContext.filesDir, VAULT_DIR_NAME)
            if (!vaultDir.exists()) {
                vaultDir.mkdirs()
            }
            val securityLevel = keystoreWrapper.securityLevel()
            val configJson = JSONObject()
                .put("vaultDir", vaultDir.absolutePath)
                .put("securityLevel", securityLevel)
                .put("backendId", BACKEND_ID)
                .put("allowInsecureLoopback", false)
                .toString()

            val errorOut = arrayOfNulls<ByteArray>(1)
            val created = try {
                KeyringNativeBridge.nativeCreateWithCallbacks(
                    configJson.toByteArray(StandardCharsets.UTF_8),
                    keystoreWrapper,
                    errorOut,
                )
            } catch (err: Throwable) {
                return@write buildVaultUnavailableJson(
                    err.message ?: "Failed initializing native keyring handle.",
                )
            }
            if (created == 0L) {
                val errBytes = errorOut[0]
                return@write if (errBytes != null && errBytes.isNotEmpty()) {
                    String(errBytes, StandardCharsets.UTF_8)
                } else {
                    buildVaultUnavailableJson("Failed creating native keyring handle.")
                }
            }
            nativeHandle = created
            null
        }
    }

    private fun destroyHandleLocked() {
        handleLock.write {
            val handle = nativeHandle
            nativeHandle = 0L
            if (handle != 0L && KeyringNativeBridge.isJniLoaded()) {
                try {
                    KeyringNativeBridge.nativeDestroy(handle)
                } catch (_: Throwable) {
                    // Best-effort native teardown.
                }
            }
        }
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        try {
            executor.execute {
                destroyHandleLocked()
            }
            executor.shutdown()
        } catch (_: Throwable) {
            destroyHandleLocked()
        }
    }

    private fun buildVaultUnavailableJson(message: String): String =
        JSONObject()
            .put("version", 1)
            .put("ok", false)
            .put(
                "error",
                JSONObject()
                    .put("code", "vault_unavailable")
                    .put("message", message),
            )
            .toString()
}
