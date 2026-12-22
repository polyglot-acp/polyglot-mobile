package dev.polyglot.polyglot_mobile

import android.accessibilityservice.AccessibilityService
import android.graphics.Bitmap
import android.os.Build
import android.util.Base64
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

/**
 * Off-main-thread encoder for Android 11+ `AccessibilityService.ScreenshotResult`.
 *
 * Guarantees deterministic cleanup of `HardwareBuffer` and every intermediate
 * `Bitmap` in `finally` blocks to prevent native dmabuf/ashmem leaks.
 */
internal object PhoneUseScreenshotEncoder {
    @RequiresApi(Build.VERSION_CODES.R)
    fun encode(
        screenshot: AccessibilityService.ScreenshotResult,
        maxWidth: Int,
        quality: Int,
        fgPkg: String,
        fgCls: String,
        startedAtMs: Long,
        rateLimitDelayMs: Long,
    ): Map<String, Any?> {
        val hb = screenshot.hardwareBuffer
        val cs = screenshot.colorSpace
        var hwBitmap: Bitmap? = null
        var swBitmap: Bitmap? = null
        var scaledBitmap: Bitmap? = null
        try {
            hwBitmap = Bitmap.wrapHardwareBuffer(hb, cs)
            if (hwBitmap == null) {
                return mapOf(
                    "ok" to false,
                    "error" to "Failed to wrap screenshot hardware buffer",
                )
            }
            swBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, false)
            if (swBitmap == null) {
                return mapOf(
                    "ok" to false,
                    "error" to "Failed to copy screenshot hardware bitmap to software buffer",
                )
            }
            val origW = swBitmap.width
            val origH = swBitmap.height
            val targetMaxW = maxWidth.coerceIn(240, 1440)
            val finalBitmap = if (origW > targetMaxW) {
                val ratio = targetMaxW.toFloat() / origW.toFloat()
                val targetH = (origH * ratio).roundToInt().coerceAtLeast(1)
                scaledBitmap = Bitmap.createScaledBitmap(swBitmap, targetMaxW, targetH, true)
                scaledBitmap
            } else {
                swBitmap
            }

            val out = ByteArrayOutputStream()
            val q = quality.coerceIn(35, 95)
            finalBitmap.compress(Bitmap.CompressFormat.JPEG, q, out)
            val bytes = out.toByteArray()
            val encoded = Base64.encodeToString(bytes, Base64.NO_WRAP)

            return mapOf(
                "ok" to true,
                "mimeType" to "image/jpeg",
                "base64" to encoded,
                "bytes" to bytes.size,
                "width" to finalBitmap.width,
                "height" to finalBitmap.height,
                "originalWidth" to origW,
                "originalHeight" to origH,
                "coordinateHint" to
                    "Prefer normX/normY (0.0..1.0) in pu_click/pu_batch, or scale image pixels (${finalBitmap.width}x${finalBitmap.height}) to physical (${origW}x${origH}).",
                "foregroundPackage" to fgPkg,
                "foregroundClass" to fgCls,
                "elapsedMs" to (System.currentTimeMillis() - startedAtMs),
                "rateLimitDelayMs" to rateLimitDelayMs,
            )
        } catch (err: Exception) {
            return mapOf(
                "ok" to false,
                "error" to (err.message ?: "Screenshot encoding failed"),
            )
        } finally {
            try {
                hb.close()
            } catch (_: Exception) {
            }
            try {
                scaledBitmap?.recycle()
            } catch (_: Exception) {
            }
            try {
                swBitmap?.recycle()
            } catch (_: Exception) {
            }
            try {
                hwBitmap?.recycle()
            } catch (_: Exception) {
            }
        }
    }
}
