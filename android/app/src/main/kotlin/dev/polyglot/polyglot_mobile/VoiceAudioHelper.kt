package dev.polyglot.polyglot_mobile

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * ADR 0013 native Android voice capture, dual-track fan-out (hardware AAC-LC
 * `.m4a` persistence + live PCM16 streaming), and single-active-player audio
 * playback helper.
 */
class VoiceAudioHelper(private val activity: Activity) {

    companion object {
        const val METHOD_CHANNEL = "dev.polyglot.polyglot_mobile/voice_audio"
        const val PCM_EVENT_CHANNEL = "dev.polyglot.polyglot_mobile/voice_audio_stream"
        const val PLAYBACK_EVENT_CHANNEL = "dev.polyglot.polyglot_mobile/voice_playback_events"

        private const val REQ_RECORD_AUDIO = 4201
        private const val SAMPLE_RATE = 16000
        private const val CHANNEL_COUNT = 1
        private const val BYTES_PER_SAMPLE = 2
        private const val CHUNK_SAMPLES = 1600 // 100 ms at 16 kHz
        private const val CHUNK_BYTES = CHUNK_SAMPLES * BYTES_PER_SAMPLE
        private const val AAC_BITRATE = 28000
        private const val WAVEFORM_BAR_COUNT = 36
        private const val PLAYBACK_TICK_MS = 100L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val captureExecutor = Executors.newSingleThreadExecutor()
    private val playbackExecutor = Executors.newSingleThreadExecutor()

    private val recordingLock = Any()
    private val isRecording = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)
    private var activeRecordSession: ActiveRecording? = null

    private val playbackLock = Any()
    private var mediaPlayer: MediaPlayer? = null
    private var activePlaybackVoiceId: String? = null
    private var activePlaybackDurationMs: Int = 0

    @Volatile
    private var pcmEventSink: EventChannel.EventSink? = null

    @Volatile
    private var playbackEventSink: EventChannel.EventSink? = null

    private var pendingPermissionResult: MethodChannel.Result? = null

    private val playbackTicker = object : Runnable {
        override fun run() {
            val payload = synchronized(playbackLock) {
                val player = mediaPlayer ?: return@synchronized null
                val voiceId = activePlaybackVoiceId ?: return@synchronized null
                val playing = try {
                    player.isPlaying
                } catch (_: Exception) {
                    false
                }
                if (!playing) return@synchronized null
                val pos = try {
                    player.currentPosition
                } catch (_: Exception) {
                    0
                }
                val dur = max(activePlaybackDurationMs, try {
                    player.duration
                } catch (_: Exception) {
                    0
                })
                activePlaybackDurationMs = dur
                mapOf(
                    "voiceId" to voiceId,
                    "state" to "playing",
                    "positionMs" to pos,
                    "durationMs" to dur,
                )
            }
            if (payload != null) {
                emitPlaybackEvent(payload)
                mainHandler.postDelayed(this, PLAYBACK_TICK_MS)
            }
        }
    }

    val pcmStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            pcmEventSink = events
        }

        override fun onCancel(arguments: Any?) {
            pcmEventSink = null
        }
    }

    val playbackStreamHandler = object : EventChannel.StreamHandler {
        override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
            playbackEventSink = events
        }

        override fun onCancel(arguments: Any?) {
            playbackEventSink = null
        }
    }

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "hasRecordPermission" -> result.success(hasRecordPermission())
            "requestRecordPermission" -> requestRecordPermission(result)
            "startRecording" -> startRecording(
                voiceDir = call.argument<String>("voiceDir")?.trim(),
                result = result,
            )
            "stopRecording" -> stopRecording(cancel = false, result = result)
            "cancelRecording" -> stopRecording(cancel = true, result = result)
            "playAudio" -> playAudio(
                voiceId = call.argument<String>("voiceId")?.trim() ?: "",
                path = call.argument<String>("path")?.trim() ?: "",
                positionMs = call.argument<Int>("positionMs") ?: 0,
                result = result,
            )
            "pauseAudio" -> {
                pauseAudio()
                result.success(true)
            }
            "resumeAudio" -> {
                resumeAudio()
                result.success(true)
            }
            "seekAudio" -> {
                seekAudio(call.argument<Int>("positionMs") ?: 0)
                result.success(true)
            }
            "stopAudio" -> {
                stopPlaybackInternal(emitStopped = true)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    fun handlePermissionResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQ_RECORD_AUDIO) return false
        val callback = pendingPermissionResult
        pendingPermissionResult = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        callback?.success(granted)
        return true
    }

    fun dispose() {
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        cancelRequested.set(true)
        isRecording.set(false)
        synchronized(recordingLock) {
            try {
                activeRecordSession?.audioRecord?.stop()
            } catch (_: Exception) {
            }
        }
        stopPlaybackInternal(emitStopped = false)
        pcmEventSink = null
        playbackEventSink = null
    }

    private fun hasRecordPermission(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    private fun requestRecordPermission(result: MethodChannel.Result) {
        if (hasRecordPermission()) {
            result.success(true)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("PERMISSION_IN_FLIGHT", "Microphone permission request already active", null)
            return
        }
        pendingPermissionResult = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQ_RECORD_AUDIO,
        )
    }

    @SuppressLint("MissingPermission")
    private fun startRecording(voiceDir: String?, result: MethodChannel.Result) {
        if (!hasRecordPermission()) {
            result.error("PERMISSION_DENIED", "RECORD_AUDIO permission not granted", null)
            return
        }
        synchronized(recordingLock) {
            if (isRecording.get() || activeRecordSession != null) {
                result.error("ALREADY_RECORDING", "Voice recording is already in progress", null)
                return
            }
        }

        stopPlaybackInternal(emitStopped = true)

        captureExecutor.execute {
            val baseDir = if (!voiceDir.isNullOrEmpty()) {
                File(voiceDir)
            } else {
                File(activity.filesDir, "media/voice")
            }
            if (!baseDir.exists()) baseDir.mkdirs()

            val minBuf = AudioRecord.getMinBufferSize(
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
            )
            val bufferSize = max(
                if (minBuf > 0) minBuf * 2 else CHUNK_BYTES * 4,
                SAMPLE_RATE * BYTES_PER_SAMPLE,
            )

            val audioRecord = createAudioRecord(bufferSize)
            if (audioRecord == null || audioRecord.state != AudioRecord.STATE_INITIALIZED) {
                try {
                    audioRecord?.release()
                } catch (_: Exception) {
                }
                mainHandler.post {
                    result.error("AUDIO_RECORD_INIT_FAILED", "Failed to initialize microphone", null)
                }
                return@execute
            }

            val stamp = System.currentTimeMillis()
            val tempDir = File(baseDir, ".tmp").apply { mkdirs() }
            val writer = createAudioWriter(tempDir, stamp)
            val session = ActiveRecording(
                audioRecord = audioRecord,
                writer = writer,
                baseDir = baseDir,
                startedAtMs = SystemClock.elapsedRealtime(),
            )

            synchronized(recordingLock) {
                activeRecordSession = session
                cancelRequested.set(false)
                isRecording.set(true)
            }

            try {
                audioRecord.startRecording()
            } catch (err: Exception) {
                synchronized(recordingLock) {
                    isRecording.set(false)
                    activeRecordSession = null
                }
                try {
                    audioRecord.release()
                } catch (_: Exception) {
                }
                writer.finish(discard = true)
                mainHandler.post {
                    result.error(
                        "AUDIO_RECORD_START_FAILED",
                        err.message ?: "Failed to start microphone capture",
                        null,
                    )
                }
                return@execute
            }

            mainHandler.post {
                result.success(
                    mapOf(
                        "sampleRate" to SAMPLE_RATE,
                        "channels" to CHANNEL_COUNT,
                        "codec" to writer.codecName,
                    ),
                )
            }

            runCaptureLoop(session)
        }
    }

    @SuppressLint("MissingPermission")
    private fun createAudioRecord(bufferSize: Int): AudioRecord? {
        val sources = intArrayOf(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            MediaRecorder.AudioSource.MIC,
        )
        for (source in sources) {
            try {
                val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    AudioRecord.Builder()
                        .setAudioSource(source)
                        .setAudioFormat(
                            AudioFormat.Builder()
                                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                                .setSampleRate(SAMPLE_RATE)
                                .setChannelMask(AudioFormat.CHANNEL_IN_MONO)
                                .build(),
                        )
                        .setBufferSizeInBytes(bufferSize)
                        .build()
                } else {
                    @Suppress("DEPRECATION")
                    AudioRecord(
                        source,
                        SAMPLE_RATE,
                        AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,
                        bufferSize,
                    )
                }
                if (rec.state == AudioRecord.STATE_INITIALIZED) return rec
                rec.release()
            } catch (_: Exception) {
            }
        }
        return null
    }

    private fun createAudioWriter(tempDir: File, stamp: Long): VoiceAudioFileWriter {
        val m4aTemp = File(tempDir, "rec_$stamp.m4a")
        try {
            return AacVoiceFileWriter(
                file = m4aTemp,
                sampleRate = SAMPLE_RATE,
                channelCount = CHANNEL_COUNT,
                bytesPerSample = BYTES_PER_SAMPLE,
                bitRate = AAC_BITRATE,
            )
        } catch (_: Exception) {
            m4aTemp.delete()
        }
        return WavVoiceFileWriter(
            file = File(tempDir, "rec_$stamp.wav"),
            sampleRate = SAMPLE_RATE,
            channelCount = CHANNEL_COUNT,
            bytesPerSample = BYTES_PER_SAMPLE,
        )
    }

    private fun runCaptureLoop(session: ActiveRecording) {
        val buffer = ByteArray(CHUNK_BYTES)
        val activeWriter = session.writer
        try {
            while (isRecording.get()) {
                val read = session.audioRecord.read(buffer, 0, buffer.size)
                if (read <= 0) {
                    if (read == AudioRecord.ERROR_INVALID_OPERATION ||
                        read == AudioRecord.ERROR_BAD_VALUE ||
                        read == AudioRecord.ERROR_DEAD_OBJECT
                    ) {
                        break
                    }
                    continue
                }
                session.totalPcmBytes += read
                val peak = computeNormalizedPeak(buffer, read)
                session.rawPeaks.add(peak)

                try {
                    activeWriter.writePcm(buffer, read)
                } catch (_: Exception) {
                }

                if (pcmEventSink != null && isRecording.get() && !cancelRequested.get()) {
                    val chunkCopy = buffer.copyOf(read)
                    val elapsedMs = (SystemClock.elapsedRealtime() - session.startedAtMs).toInt()
                    mainHandler.post {
                        try {
                            pcmEventSink?.success(
                                mapOf(
                                    "pcm" to chunkCopy,
                                    "peak" to peak,
                                    "elapsedMs" to elapsedMs,
                                ),
                            )
                        } catch (_: Exception) {
                        }
                    }
                }
            }
        } finally {
            try {
                session.audioRecord.stop()
            } catch (_: Exception) {
            }
            try {
                session.audioRecord.release()
            } catch (_: Exception) {
            }

            val wasCancelled = cancelRequested.get()
            val finishedOk = try {
                activeWriter.finish(discard = wasCancelled)
            } catch (_: Exception) {
                false
            }

            val responseMap = if (wasCancelled || !finishedOk || !activeWriter.file.isFile || activeWriter.file.length() <= 0L) {
                activeWriter.file.delete()
                mapOf("cancelled" to true)
            } else {
                finalizeRecordedFile(session, activeWriter)
            }

            val pendingStop = synchronized(recordingLock) {
                isRecording.set(false)
                val callback = session.stopResult
                session.stopResult = null
                if (activeRecordSession === session) {
                    activeRecordSession = null
                }
                callback
            }

            if (pendingStop != null) {
                mainHandler.post { pendingStop.success(responseMap) }
            }
        }
    }

    private fun stopRecording(cancel: Boolean, result: MethodChannel.Result) {
        synchronized(recordingLock) {
            val session = activeRecordSession
            if (session == null) {
                result.success(mapOf("cancelled" to true))
                return
            }
            if (cancel) cancelRequested.set(true)
            session.stopResult = result
            isRecording.set(false)
            try {
                session.audioRecord.stop()
            } catch (_: Exception) {
            }
        }
    }

    private fun finalizeRecordedFile(
        session: ActiveRecording,
        writer: VoiceAudioFileWriter,
    ): Map<String, Any?> {
        val tempFile = writer.file
        val sha256 = sha256Hex(tempFile)
        val monthFolder = SimpleDateFormat("yyyy-MM", Locale.US).format(Date())
        val destDir = File(session.baseDir, monthFolder).apply { mkdirs() }
        val prefix = sha256.take(16).ifEmpty { System.currentTimeMillis().toString() }
        val destFile = File(destDir, "$prefix.${writer.extension}")

        if (destFile.exists()) {
            tempFile.delete()
        } else if (!tempFile.renameTo(destFile)) {
            try {
                tempFile.copyTo(destFile, overwrite = true)
            } finally {
                tempFile.delete()
            }
        }

        val durationMs = max(
            ((session.totalPcmBytes * 1000L) / (SAMPLE_RATE * BYTES_PER_SAMPLE)).toInt(),
            (SystemClock.elapsedRealtime() - session.startedAtMs).toInt().coerceAtLeast(0),
        )
        return mapOf(
            "cancelled" to false,
            "localPath" to destFile.absolutePath,
            "codec" to writer.codecName,
            "mimeType" to writer.mimeType,
            "durationMs" to durationMs,
            "byteSize" to destFile.length().toInt(),
            "sha256" to sha256,
            "waveformPeaks" to downsampleWaveform(session.rawPeaks, WAVEFORM_BAR_COUNT),
        )
    }

    private fun playAudio(
        voiceId: String,
        path: String,
        positionMs: Int,
        result: MethodChannel.Result,
    ) {
        val file = File(path)
        if (path.isEmpty() || !file.isFile) {
            result.error("FILE_NOT_FOUND", "Audio file not found: $path", null)
            return
        }
        playbackExecutor.execute {
            stopPlaybackInternal(emitStopped = true)
            try {
                val player = MediaPlayer().apply {
                    setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    setDataSource(file.absolutePath)
                    prepare()
                }
                val durationMs = max(player.duration, 0)
                if (positionMs > 0 && positionMs < durationMs) {
                    player.seekTo(positionMs)
                }
                player.setOnCompletionListener {
                    val completedDur = synchronized(playbackLock) {
                        val d = max(activePlaybackDurationMs, durationMs)
                        if (mediaPlayer === player) releasePlayerLocked()
                        d
                    }
                    emitPlaybackEvent(
                        mapOf(
                            "voiceId" to voiceId,
                            "state" to "completed",
                            "positionMs" to completedDur,
                            "durationMs" to completedDur,
                        ),
                    )
                }
                player.setOnErrorListener { _, what, extra ->
                    synchronized(playbackLock) {
                        if (mediaPlayer === player) releasePlayerLocked()
                    }
                    emitPlaybackEvent(
                        mapOf(
                            "voiceId" to voiceId,
                            "state" to "error",
                            "error" to "MediaPlayer error ($what/$extra)",
                        ),
                    )
                    true
                }

                synchronized(playbackLock) {
                    mediaPlayer = player
                    activePlaybackVoiceId = voiceId
                    activePlaybackDurationMs = durationMs
                    player.start()
                }

                emitPlaybackEvent(
                    mapOf(
                        "voiceId" to voiceId,
                        "state" to "playing",
                        "positionMs" to positionMs.coerceIn(0, durationMs),
                        "durationMs" to durationMs,
                    ),
                )
                mainHandler.removeCallbacks(playbackTicker)
                mainHandler.postDelayed(playbackTicker, PLAYBACK_TICK_MS)

                mainHandler.post {
                    result.success(mapOf("voiceId" to voiceId, "durationMs" to durationMs))
                }
            } catch (err: Exception) {
                stopPlaybackInternal(emitStopped = false)
                mainHandler.post {
                    result.error("PLAYBACK_FAILED", err.message ?: "Failed to play audio", null)
                }
            }
        }
    }

    private fun pauseAudio() {
        val payload = synchronized(playbackLock) {
            val player = mediaPlayer ?: return@synchronized null
            val voiceId = activePlaybackVoiceId ?: return@synchronized null
            val pos = try {
                if (player.isPlaying) player.pause()
                player.currentPosition
            } catch (_: Exception) {
                0
            }
            mainHandler.removeCallbacks(playbackTicker)
            mapOf(
                "voiceId" to voiceId,
                "state" to "paused",
                "positionMs" to pos,
                "durationMs" to activePlaybackDurationMs,
            )
        }
        if (payload != null) emitPlaybackEvent(payload)
    }

    private fun resumeAudio() {
        val payload = synchronized(playbackLock) {
            val player = mediaPlayer ?: return@synchronized null
            val voiceId = activePlaybackVoiceId ?: return@synchronized null
            val pos = try {
                if (!player.isPlaying) player.start()
                player.currentPosition
            } catch (_: Exception) {
                0
            }
            mainHandler.removeCallbacks(playbackTicker)
            mainHandler.postDelayed(playbackTicker, PLAYBACK_TICK_MS)
            mapOf(
                "voiceId" to voiceId,
                "state" to "playing",
                "positionMs" to pos,
                "durationMs" to activePlaybackDurationMs,
            )
        }
        if (payload != null) emitPlaybackEvent(payload)
    }

    private fun seekAudio(positionMs: Int) {
        val payload = synchronized(playbackLock) {
            val player = mediaPlayer ?: return@synchronized null
            val voiceId = activePlaybackVoiceId ?: return@synchronized null
            val clamped = positionMs.coerceIn(0, max(activePlaybackDurationMs, 0))
            val playing = try {
                player.seekTo(clamped)
                player.isPlaying
            } catch (_: Exception) {
                false
            }
            mapOf(
                "voiceId" to voiceId,
                "state" to if (playing) "playing" else "paused",
                "positionMs" to clamped,
                "durationMs" to activePlaybackDurationMs,
            )
        }
        if (payload != null) emitPlaybackEvent(payload)
    }

    private fun stopPlaybackInternal(emitStopped: Boolean) {
        val oldVoiceId: String?
        val oldDuration: Int
        synchronized(playbackLock) {
            oldVoiceId = activePlaybackVoiceId
            oldDuration = activePlaybackDurationMs
            releasePlayerLocked()
        }
        if (emitStopped && !oldVoiceId.isNullOrEmpty()) {
            emitPlaybackEvent(
                mapOf(
                    "voiceId" to oldVoiceId,
                    "state" to "stopped",
                    "positionMs" to 0,
                    "durationMs" to oldDuration,
                ),
            )
        }
    }

    private fun releasePlayerLocked() {
        mainHandler.removeCallbacks(playbackTicker)
        val player = mediaPlayer
        mediaPlayer = null
        activePlaybackVoiceId = null
        activePlaybackDurationMs = 0
        if (player != null) {
            try {
                if (player.isPlaying) player.stop()
            } catch (_: Exception) {
            }
            try {
                player.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun emitPlaybackEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            try {
                playbackEventSink?.success(payload)
            } catch (_: Exception) {
            }
        }
    }

    private fun computeNormalizedPeak(pcmBytes: ByteArray, length: Int): Int {
        val sampleCount = length / 2
        if (sampleCount <= 0) return 0
        var sumSq = 0.0
        var maxAbs = 0
        var i = 0
        while (i + 1 < length) {
            val lo = pcmBytes[i].toInt() and 0xFF
            val hi = pcmBytes[i + 1].toInt()
            val sample = (hi shl 8) or lo
            val absVal = abs(sample)
            if (absVal > maxAbs) maxAbs = absVal
            sumSq += sample.toDouble() * sample.toDouble()
            i += 2
        }
        val rms = sqrt(sumSq / sampleCount) / 32768.0
        val peak = maxAbs / 32768.0
        val blended = (rms * 0.65 + peak * 0.35).coerceIn(0.0, 1.0)
        return (sqrt(blended) * 100.0).roundToInt().coerceIn(0, 100)
    }

    private fun downsampleWaveform(raw: List<Int>, targetCount: Int): List<Int> {
        if (raw.isEmpty()) return List(targetCount) { 10 }
        if (raw.size == targetCount) return raw.map { it.coerceIn(4, 100) }
        val result = ArrayList<Int>(targetCount)
        if (raw.size > targetCount) {
            val step = raw.size.toDouble() / targetCount
            for (i in 0 until targetCount) {
                val start = (i * step).toInt().coerceIn(0, raw.size - 1)
                val end = max(start + 1, ((i + 1) * step).toInt().coerceAtMost(raw.size))
                var bucketMax = 0
                for (j in start until end) {
                    if (raw[j] > bucketMax) bucketMax = raw[j]
                }
                result.add(bucketMax.coerceIn(4, 100))
            }
        } else {
            for (i in 0 until targetCount) {
                val pos = if (targetCount <= 1) 0.0 else i.toDouble() * (raw.size - 1) / (targetCount - 1)
                val lo = pos.toInt().coerceIn(0, raw.size - 1)
                val hi = min(lo + 1, raw.size - 1)
                val frac = pos - lo
                val interp = (raw[lo] * (1.0 - frac) + raw[hi] * frac).roundToInt()
                result.add(interp.coerceIn(4, 100))
            }
        }
        return result
    }

    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        val buf = ByteArray(8192)
        FileInputStream(file).use { fis ->
            while (true) {
                val n = fis.read(buf)
                if (n <= 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private class ActiveRecording(
        val audioRecord: AudioRecord,
        val writer: VoiceAudioFileWriter,
        val baseDir: File,
        val startedAtMs: Long,
    ) {
        var totalPcmBytes: Long = 0L
        val rawPeaks = ArrayList<Int>(128)
        var stopResult: MethodChannel.Result? = null
    }
}
