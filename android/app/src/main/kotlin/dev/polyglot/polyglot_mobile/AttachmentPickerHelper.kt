package dev.polyglot.polyglot_mobile

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.net.Uri
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Base64
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.nio.charset.CodingErrorAction
import java.nio.charset.StandardCharsets
import java.util.Locale
import java.util.concurrent.Executors
import kotlin.math.max

/**
 * Zero-dependency Android attachment picker bridge for Polyglot PDA.
 *
 * Uses system `ACTION_OPEN_DOCUMENT` (gallery & files, multi-select, no
 * storage permissions required) and `MediaStore.ACTION_IMAGE_CAPTURE` via
 * `FileProvider` (delegated to system camera app, no CAMERA permission
 * required), stages copies inside the app sandbox/workspace so on-device
 * local agents (`acpd-ffi` / Ubuntu PRoot) can read them directly, and
 * downscales/EXIF-orients large images off the UI thread so remote Hub
 * WebSocket uploads stay fast and well below the 16 MiB frame limit.
 */
class AttachmentPickerHelper(private val activity: Activity) {

    companion object {
        private const val REQ_PICK_IMAGES = 4101
        private const val REQ_CAPTURE_PHOTO = 4102
        private const val REQ_PICK_FILES = 4103

        private const val MAX_RAW_FILE_BYTES = 12L * 1024L * 1024L // 12 MiB
        private const val MAX_IMAGE_EDGE_PX = 2048
        private const val IMAGE_PASSTHROUGH_MAX_BYTES = 1500 * 1024 // 1.5 MiB
        private const val JPEG_QUALITY = 85
        private const val MAX_REMOTE_TEXT_BYTES = 256 * 1024 // 256 KiB

        private val IMAGE_EXTENSIONS = setOf(
            "jpg", "jpeg", "png", "webp", "gif", "heic", "heif", "bmp",
        )
    }

    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var pendingResult: MethodChannel.Result? = null
    private var pendingStagingDir: String? = null
    private var pendingCameraFile: File? = null

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val stagingDir = call.argument<String>("stagingDir")?.trim()
        when (call.method) {
            "pickImages" -> startOpenDocument(
                mimeType = "image/*",
                requestCode = REQ_PICK_IMAGES,
                stagingDir = stagingDir,
                result = result,
            )
            "pickFiles" -> startOpenDocument(
                mimeType = "*/*",
                requestCode = REQ_PICK_FILES,
                stagingDir = stagingDir,
                result = result,
            )
            "capturePhoto" -> startCameraCapture(
                stagingDir = stagingDir,
                result = result,
            )
            else -> result.notImplemented()
        }
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQ_PICK_IMAGES &&
            requestCode != REQ_CAPTURE_PHOTO &&
            requestCode != REQ_PICK_FILES
        ) {
            return false
        }

        val callback = pendingResult
        val stagingDir = pendingStagingDir
        val cameraFile = pendingCameraFile
        pendingResult = null
        pendingStagingDir = null
        pendingCameraFile = null

        if (callback == null) {
            cameraFile?.delete()
            return true
        }

        if (resultCode != Activity.RESULT_OK) {
            cameraFile?.delete()
            callback.success(
                mapOf(
                    "items" to emptyList<Map<String, Any?>>(),
                    "skipped" to emptyList<String>(),
                    "cancelled" to true,
                ),
            )
            return true
        }

        if (requestCode == REQ_CAPTURE_PHOTO) {
            if (cameraFile == null || !cameraFile.isFile || cameraFile.length() <= 0L) {
                cameraFile?.delete()
                callback.success(
                    mapOf(
                        "items" to emptyList<Map<String, Any?>>(),
                        "skipped" to listOf("Camera capture did not produce an image."),
                        "cancelled" to false,
                    ),
                )
                return true
            }
            ioExecutor.execute {
                try {
                    val destDir = resolveStagingDir(stagingDir)
                    val item = processCameraFile(cameraFile, destDir)
                    cameraFile.delete()
                    activity.runOnUiThread {
                        callback.success(
                            mapOf(
                                "items" to listOf(item),
                                "skipped" to emptyList<String>(),
                                "cancelled" to false,
                            ),
                        )
                    }
                } catch (err: Exception) {
                    cameraFile.delete()
                    activity.runOnUiThread {
                        callback.error(
                            "CAMERA_PROCESS_FAILED",
                            err.message ?: "Failed processing captured photo",
                            null,
                        )
                    }
                }
            }
            return true
        }

        val uris = extractUris(data)
        if (uris.isEmpty()) {
            callback.success(
                mapOf(
                    "items" to emptyList<Map<String, Any?>>(),
                    "skipped" to emptyList<String>(),
                    "cancelled" to true,
                ),
            )
            return true
        }

        val forceImage = requestCode == REQ_PICK_IMAGES
        ioExecutor.execute {
            val items = mutableListOf<Map<String, Any?>>()
            val skipped = mutableListOf<String>()
            val destDir = resolveStagingDir(stagingDir)
            for (uri in uris) {
                try {
                    val outcome = processDocumentUri(uri, destDir, forceImage = forceImage)
                    if (outcome.item != null) {
                        items.add(outcome.item)
                    } else if (outcome.skipReason != null) {
                        skipped.add(outcome.skipReason)
                    }
                } catch (err: Exception) {
                    skipped.add(err.message ?: "Failed to read selected file")
                }
            }
            activity.runOnUiThread {
                callback.success(
                    mapOf(
                        "items" to items,
                        "skipped" to skipped,
                        "cancelled" to false,
                    ),
                )
            }
        }
        return true
    }

    private fun startOpenDocument(
        mimeType: String,
        requestCode: Int,
        stagingDir: String?,
        result: MethodChannel.Result,
    ) {
        cancelStalePending()
        pendingResult = result
        pendingStagingDir = stagingDir
        pendingCameraFile = null

        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, requestCode)
        } catch (err: Exception) {
            pendingResult = null
            pendingStagingDir = null
            result.error("PICKER_LAUNCH_FAILED", err.message ?: "Cannot open file picker", null)
        }
    }

    private fun startCameraCapture(
        stagingDir: String?,
        result: MethodChannel.Result,
    ) {
        cancelStalePending()
        val captureDir = File(activity.cacheDir, "attachments").apply { mkdirs() }
        val tempFile = File(captureDir, "capture_${System.currentTimeMillis()}.jpg")
        val contentUri = try {
            FileProvider.getUriForFile(
                activity,
                "${activity.packageName}.fileprovider",
                tempFile,
            )
        } catch (err: Exception) {
            result.error(
                "FILE_PROVIDER_ERROR",
                err.message ?: "Cannot prepare camera capture path",
                null,
            )
            return
        }

        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
            putExtra(MediaStore.EXTRA_OUTPUT, contentUri)
            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        pendingResult = result
        pendingStagingDir = stagingDir
        pendingCameraFile = tempFile
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQ_CAPTURE_PHOTO)
        } catch (err: Exception) {
            tempFile.delete()
            pendingResult = null
            pendingStagingDir = null
            pendingCameraFile = null
            result.error("CAMERA_UNAVAILABLE", err.message ?: "No camera app available", null)
        }
    }

    private fun cancelStalePending() {
        val stale = pendingResult
        pendingResult = null
        pendingStagingDir = null
        pendingCameraFile?.delete()
        pendingCameraFile = null
        if (stale != null) {
            try {
                stale.success(
                    mapOf(
                        "items" to emptyList<Map<String, Any?>>(),
                        "skipped" to emptyList<String>(),
                        "cancelled" to true,
                    ),
                )
            } catch (_: Exception) {
            }
        }
    }

    private fun extractUris(data: Intent?): List<Uri> {
        if (data == null) return emptyList()
        val result = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null && clip.itemCount > 0) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i)?.uri?.let { result.add(it) }
            }
        } else {
            data.data?.let { result.add(it) }
        }
        return result
    }

    private fun resolveStagingDir(requested: String?): File {
        if (!requested.isNullOrBlank()) {
            val candidate = File(requested)
            try {
                if (candidate.exists() || candidate.mkdirs()) {
                    if (candidate.isDirectory && candidate.canWrite()) {
                        return candidate
                    }
                }
            } catch (_: Exception) {
            }
        }
        return File(activity.cacheDir, "attachments").apply { mkdirs() }
    }

    private data class ProcessOutcome(
        val item: Map<String, Any?>? = null,
        val skipReason: String? = null,
    )

    private fun processCameraFile(rawFile: File, destDir: File): Map<String, Any?> {
        val displayName = "photo_${System.currentTimeMillis()}.jpg"
        return finalizeImageFile(
            rawFile = rawFile,
            originalDisplayName = displayName,
            originalMimeType = "image/jpeg",
            destDir = destDir,
        )
    }

    private fun processDocumentUri(
        uri: Uri,
        destDir: File,
        forceImage: Boolean,
    ): ProcessOutcome {
        val meta = queryMetadata(uri)
        val displayName = meta.displayName
        val mimeType = meta.mimeType
        if (meta.declaredSize > MAX_RAW_FILE_BYTES) {
            return ProcessOutcome(
                skipReason = "$displayName exceeds 12 MB limit (${formatSize(meta.declaredSize)})",
            )
        }

        val tempFile = File(
            File(activity.cacheDir, "attachments").apply { mkdirs() },
            "tmp_${System.nanoTime()}_${sanitizeFileName(displayName)}",
        )
        try {
            val copiedBytes = copyUriWithCap(uri, tempFile, MAX_RAW_FILE_BYTES)
                ?: return ProcessOutcome(
                    skipReason = "$displayName exceeds 12 MB limit",
                )
            if (copiedBytes <= 0L) {
                return ProcessOutcome(skipReason = "$displayName is empty")
            }

            val ext = displayName.substringAfterLast('.', "").lowercase(Locale.US)
            val isImage = forceImage ||
                mimeType.startsWith("image/") ||
                IMAGE_EXTENSIONS.contains(ext)

            if (isImage) {
                val item = finalizeImageFile(
                    rawFile = tempFile,
                    originalDisplayName = displayName,
                    originalMimeType = if (mimeType.startsWith("image/")) mimeType else guessImageMime(ext),
                    destDir = destDir,
                )
                return ProcessOutcome(item = item)
            }

            val stagedName = "${System.currentTimeMillis()}_${sanitizeFileName(displayName)}"
            val stagedFile = File(destDir, stagedName)
            copyFile(tempFile, stagedFile)

            val textContent = tryReadUtf8Text(stagedFile)
            val resolvedMime = if (mimeType.isNotBlank() && mimeType != "application/octet-stream") {
                mimeType
            } else if (textContent != null) {
                "text/plain"
            } else {
                "application/octet-stream"
            }

            return ProcessOutcome(
                item = mapOf(
                    "kind" to "file",
                    "displayName" to displayName,
                    "mimeType" to resolvedMime,
                    "byteSize" to stagedFile.length().toInt(),
                    "localPath" to stagedFile.absolutePath,
                    "bytesBase64" to null,
                    "textContent" to textContent,
                ),
            )
        } finally {
            tempFile.delete()
        }
    }

    private fun finalizeImageFile(
        rawFile: File,
        originalDisplayName: String,
        originalMimeType: String,
        destDir: File,
    ): Map<String, Any?> {
        val rawLength = rawFile.length()
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(rawFile.absolutePath, bounds)
        val origW = bounds.outWidth
        val origH = bounds.outHeight
        val rotationDegrees = readExifRotation(rawFile)

        val canPassthrough = origW > 0 &&
            origH > 0 &&
            max(origW, origH) <= MAX_IMAGE_EDGE_PX &&
            rawLength <= IMAGE_PASSTHROUGH_MAX_BYTES &&
            rotationDegrees == 0 &&
            (originalMimeType == "image/jpeg" ||
                originalMimeType == "image/png" ||
                originalMimeType == "image/webp" ||
                originalMimeType == "image/gif")

        val finalBytes: ByteArray
        val finalMime: String
        val finalDisplayName: String

        if (canPassthrough) {
            finalBytes = rawFile.readBytes()
            finalMime = originalMimeType
            finalDisplayName = originalDisplayName
        } else {
            val decoded = decodeSampledBitmap(rawFile, origW, origH, MAX_IMAGE_EDGE_PX)
            if (decoded == null) {
                // Fallback: preserve original bytes if Android cannot decode (e.g. exotic format)
                finalBytes = rawFile.readBytes()
                finalMime = originalMimeType
                finalDisplayName = originalDisplayName
            } else {
                val oriented = applyTransform(decoded, rotationDegrees, MAX_IMAGE_EDGE_PX)
                if (oriented !== decoded) {
                    decoded.recycle()
                }
                val out = ByteArrayOutputStream()
                val keepPng = originalMimeType == "image/png" &&
                    oriented.hasAlpha() &&
                    rawLength <= IMAGE_PASSTHROUGH_MAX_BYTES
                if (keepPng) {
                    oriented.compress(Bitmap.CompressFormat.PNG, 100, out)
                    finalMime = "image/png"
                    finalDisplayName = originalDisplayName
                } else {
                    oriented.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, out)
                    finalMime = "image/jpeg"
                    finalDisplayName = replaceExtension(originalDisplayName, "jpg")
                }
                oriented.recycle()
                finalBytes = out.toByteArray()
            }
        }

        val stagedName = "${System.currentTimeMillis()}_${sanitizeFileName(finalDisplayName)}"
        val stagedFile = File(destDir, stagedName)
        FileOutputStream(stagedFile).use { it.write(finalBytes) }

        val b64 = Base64.encodeToString(finalBytes, Base64.NO_WRAP)
        return mapOf(
            "kind" to "image",
            "displayName" to finalDisplayName,
            "mimeType" to finalMime,
            "byteSize" to finalBytes.size,
            "localPath" to stagedFile.absolutePath,
            "bytesBase64" to b64,
            "textContent" to null,
        )
    }

    private fun decodeSampledBitmap(
        file: File,
        origW: Int,
        origH: Int,
        maxEdge: Int,
    ): Bitmap? {
        var sampleSize = 1
        val maxDim = max(origW, origH)
        if (maxDim > maxEdge) {
            while ((maxDim / (sampleSize * 2)) >= maxEdge) {
                sampleSize *= 2
            }
        }
        val opts = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        return BitmapFactory.decodeFile(file.absolutePath, opts)
    }

    private fun applyTransform(bitmap: Bitmap, rotationDegrees: Int, maxEdge: Int): Bitmap {
        val w = bitmap.width
        val h = bitmap.height
        val maxDim = max(w, h)
        val scale = if (maxDim > maxEdge) maxEdge.toFloat() / maxDim.toFloat() else 1f
        if (rotationDegrees == 0 && scale >= 0.999f) {
            return bitmap
        }
        val matrix = Matrix()
        if (scale < 0.999f) {
            matrix.postScale(scale, scale)
        }
        if (rotationDegrees != 0) {
            matrix.postRotate(rotationDegrees.toFloat())
        }
        return Bitmap.createBitmap(bitmap, 0, 0, w, h, matrix, true)
    }

    private fun readExifRotation(file: File): Int {
        return try {
            val exif = ExifInterface(file.absolutePath)
            when (exif.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90
                ExifInterface.ORIENTATION_ROTATE_180 -> 180
                ExifInterface.ORIENTATION_ROTATE_270 -> 270
                else -> 0
            }
        } catch (_: Exception) {
            0
        }
    }

    private data class DocumentMeta(
        val displayName: String,
        val mimeType: String,
        val declaredSize: Long,
    )

    private fun queryMetadata(uri: Uri): DocumentMeta {
        var displayName = ""
        var declaredSize = -1L
        try {
            activity.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0) {
                        displayName = cursor.getString(nameIdx)?.trim() ?: ""
                    }
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        declaredSize = cursor.getLong(sizeIdx)
                    }
                }
            }
        } catch (_: Exception) {
        }

        val mimeType = activity.contentResolver.getType(uri)?.trim()?.lowercase(Locale.US) ?: ""
        if (displayName.isEmpty()) {
            val seg = uri.lastPathSegment?.substringAfterLast('/')?.trim() ?: ""
            displayName = if (seg.isNotEmpty()) {
                seg
            } else {
                val ext = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)
                if (!ext.isNullOrBlank()) "attachment_${System.currentTimeMillis()}.$ext"
                else "attachment_${System.currentTimeMillis()}"
            }
        }
        return DocumentMeta(
            displayName = displayName,
            mimeType = mimeType,
            declaredSize = declaredSize,
        )
    }

    private fun copyUriWithCap(uri: Uri, target: File, maxBytes: Long): Long? {
        val input: InputStream = activity.contentResolver.openInputStream(uri)
            ?: throw IllegalStateException("Cannot open selected document")
        input.use { stream ->
            FileOutputStream(target).use { out ->
                val buf = ByteArray(16 * 1024)
                var total = 0L
                while (true) {
                    val n = stream.read(buf)
                    if (n <= 0) break
                    total += n
                    if (total > maxBytes) {
                        return null
                    }
                    out.write(buf, 0, n)
                }
                return total
            }
        }
    }

    private fun copyFile(src: File, dst: File) {
        FileInputStream(src).use { input ->
            FileOutputStream(dst).use { out ->
                input.copyTo(out, bufferSize = 16 * 1024)
            }
        }
    }

    private fun tryReadUtf8Text(file: File): String? {
        val len = file.length()
        if (len <= 0L || len > MAX_REMOTE_TEXT_BYTES) return null
        val bytes = file.readBytes()
        for (b in bytes) {
            if (b == 0.toByte()) return null
        }
        return try {
            val decoder = StandardCharsets.UTF_8.newDecoder()
                .onMalformedInput(CodingErrorAction.REPORT)
                .onUnmappableCharacter(CodingErrorAction.REPORT)
            decoder.decode(ByteBuffer.wrap(bytes)).toString()
        } catch (_: CharacterCodingException) {
            null
        }
    }

    private fun sanitizeFileName(raw: String): String {
        val base = raw.substringAfterLast('/').substringAfterLast('\\').trim()
        val cleaned = base.replace(Regex("[^A-Za-z0-9._\\-\\u4E00-\\u9FFF]"), "_")
        val trimmed = cleaned.trim('_')
        val limited = if (trimmed.length > 80) trimmed.takeLast(80) else trimmed
        return if (limited.isEmpty()) "file" else limited
    }

    private fun replaceExtension(name: String, newExt: String): String {
        val dot = name.lastIndexOf('.')
        return if (dot > 0 && dot < name.length - 1) {
            "${name.substring(0, dot)}.$newExt"
        } else {
            "$name.$newExt"
        }
    }

    private fun guessImageMime(ext: String): String = when (ext) {
        "png" -> "image/png"
        "webp" -> "image/webp"
        "gif" -> "image/gif"
        "bmp" -> "image/bmp"
        else -> "image/jpeg"
    }

    private fun formatSize(bytes: Long): String {
        if (bytes < 1024L) return "${bytes} B"
        val kb = bytes / 1024.0
        if (kb < 1024.0) return String.format(Locale.US, "%.1f KB", kb)
        return String.format(Locale.US, "%.1f MB", kb / 1024.0)
    }
}
