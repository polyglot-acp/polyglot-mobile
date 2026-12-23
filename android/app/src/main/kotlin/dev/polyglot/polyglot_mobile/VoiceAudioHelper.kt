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
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max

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

    private enum class RecordingState {
        IDLE,
        STARTING,
        RECORDING,
        STOPPING,
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val captureExecutor = Executors.newSingleThreadExecutor()
    private val playbackExecutor = Executors.newSingleThreadExecutor()

    private val recordingLock = Any()
    private val isRecording = AtomicBoolean(false)
    private val cancelRequested = AtomicBoolean(false)
    private var recordingState: RecordingState = RecordingState.IDLE
    private var recordingSeq: Long = 0L
    private var activeRecordingSeq: Long = 0L
    private var activeRecordSession: ActiveRecording? = null
    private val pendingStopResults = ArrayList<MethodChannel.Result>()

    private val playbackLock = Any()
    private var mediaPlayer: MediaPlayer? = null
    private var activePlaybackVoiceId: String? = null
    private var activePlaybackDurationMs: Int = 0
    private var playbackGeneration: Long = 0L

    @Volatile
    private var disposed: Boolean = false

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
        disposed = true
        pendingPermissionResult?.success(false)
        pendingPermissionResult = null
        val orphanedStops: List<MethodChannel.Result>
        synchronized(recordingLock) {
            cancelRequested.set(true)
            isRecording.set(false)
            if (recordingState == RecordingState.STARTING) {
                recordingState = RecordingState.STOPPING
            }
            try {
                activeRecordSession?.audioRecord?.stop()
            } catch (_: Exception) {
            }
            orphanedStops = ArrayList(pendingStopResults)
            pendingStopResults.clear()
        }
        for (cb in orphanedStops) {
            try {
                cb.success(mapOf("cancelled" to true))
            } catch (_: Exception) {
            }
        }
        stopPlaybackInternal(emitStopped = false)
        pcmEventSink = null
        playbackEventSink = null
        mainHandler.removeCallbacksAndMessages(null)
        captureExecutor.shutdownNow()
        playbackExecutor.shutdownNow()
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
        if (disposed) {
            result.error("DISPOSED", "Voice audio helper has been disposed", null)
            return
        }
        if (!hasRecordPermission()) {
            result.error("PERMISSION_DENIED", "RECORD_AUDIO permission not granted", null)
            return
        }
        val mySeq: Long
        synchronized(recordingLock) {
            if (recordingState != RecordingState.IDLE || activeRecordSession != null) {
                result.error("ALREADY_RECORDING", "Voice recording is already in progress", null)
                return
            }
            mySeq = ++recordingSeq
            activeRecordingSeq = mySeq
            recordingState = RecordingState.STARTING
            cancelRequested.set(false)
            isRecording.set(false)
            pendingStopResults.clear()
        }

        stopPlaybackInternal(emitStopped = true)

        try {
            captureExecutor.execute {
                fun abortStarting(
                    errorCode: String? = null,
                    errorMessage: String? = null,
                    cancelledResponse: Boolean = false,
                ) {
                    val stopCallbacks = synchronized(recordingLock) {
                        isRecording.set(false)
                        if (activeRecordingSeq == mySeq) {
                            activeRecordSession = null
                            recordingState = RecordingState.IDLE
                        }
                        val drained = ArrayList(pendingStopResults)
                        pendingStopResults.clear()
                        drained
                    }
                    mainHandler.post {
                        if (errorCode != null) {
                            result.error(errorCode, errorMessage, null)
                        } else if (cancelledResponse) {
                            result.success(mapOf("cancelled" to true))
                        }
                        for (cb in stopCallbacks) {
                            cb.success(mapOf("cancelled" to true))
                        }
                    }
                }

                val abortedEarly = synchronized(recordingLock) {
                    disposed ||
                        activeRecordingSeq != mySeq ||
                        recordingState != RecordingState.STARTING ||
                        cancelRequested.get()
                }
                if (abortedEarly) {
                    abortStarting(cancelledResponse = true)
                    return@execute
                }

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
                    abortStarting(
                        errorCode = "AUDIO_RECORD_INIT_FAILED",
                        errorMessage = "Failed to initialize microphone",
                    )
                    return@execute
                }

                val abortedAfterInit = synchronized(recordingLock) {
                    disposed ||
                        activeRecordingSeq != mySeq ||
                        recordingState != RecordingState.STARTING ||
                        cancelRequested.get()
                }
                if (abortedAfterInit) {
                    try {
                        audioRecord.release()
                    } catch (_: Exception) {
                    }
                    abortStarting(cancelledResponse = true)
                    return@execute
                }

                val stamp = System.currentTimeMillis()
                val tempDir = File(baseDir, ".tmp").apply { mkdirs() }
                val writer = createAudioWriter(tempDir, stamp)
                val session = ActiveRecording(
                    seq = mySeq,
                    audioRecord = audioRecord,
                    writer = writer,
                    baseDir = baseDir,
                    startedAtMs = SystemClock.elapsedRealtime(),
                )

                val abortedBeforeStart = synchronized(recordingLock) {
                    if (disposed ||
                        activeRecordingSeq != mySeq ||
                        recordingState != RecordingState.STARTING ||
                        cancelRequested.get()
                    ) {
                        true
                    } else {
                        activeRecordSession = session
                        recordingState = RecordingState.RECORDING
                        isRecording.set(true)
                        false
                    }
                }
                if (abortedBeforeStart) {
                    try {
                        audioRecord.release()
                    } catch (_: Exception) {
                    }
                    writer.finish(discard = true)
                    abortStarting(cancelledResponse = true)
                    return@execute
                }

                try {
                    audioRecord.startRecording()
                } catch (err: Exception) {
                    try {
                        audioRecord.release()
                    } catch (_: Exception) {
                    }
                    writer.finish(discard = true)
                    abortStarting(
                        errorCode = "AUDIO_RECORD_START_FAILED",
                        errorMessage = err.message ?: "Failed to start microphone capture",
                    )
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
        } catch (err: Exception) {
            synchronized(recordingLock) {
                if (activeRecordingSeq == mySeq) {
                    activeRecordSession = null
                    recordingState = RecordingState.IDLE
                }
            }
            result.error("EXECUTOR_REJECTED", err.message ?: "Failed to schedule capture", null)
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
        var encoderError: String? = null
        try {
            while (isRecording.get() && !disposed) {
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
                } catch (err: Exception) {
                    encoderError = err.message ?: "Audio encoder write failed"
                    isRecording.set(false)
                    break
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

            val wasCancelled = cancelRequested.get() || disposed || encoderError != null
            val finishedOk = try {
                activeWriter.finish(discard = wasCancelled)
            } catch (_: Exception) {
                false
            }

            val responseMap = if (wasCancelled || !finishedOk || !activeWriter.file.isFile || activeWriter.file.length() <= 0L) {
                activeWriter.file.delete()
                if (encoderError != null) {
                    mapOf("cancelled" to true, "error" to encoderError)
                } else {
                    mapOf("cancelled" to true)
                }
            } else {
                finalizeRecordedFile(session, activeWriter)
            }

            val stopCallbacks = synchronized(recordingLock) {
                isRecording.set(false)
                if (activeRecordSession === session || activeRecordingSeq == session.seq) {
                    activeRecordSession = null
                    recordingState = RecordingState.IDLE
                }
                val drained = ArrayList(pendingStopResults)
                pendingStopResults.clear()
                drained
            }

            if (stopCallbacks.isNotEmpty()) {
                mainHandler.post {
                    for (cb in stopCallbacks) {
                        try {
                            cb.success(responseMap)
                        } catch (_: Exception) {
                        }
                    }
                }
            }
        }
    }

    private fun stopRecording(cancel: Boolean, result: MethodChannel.Result) {
        synchronized(recordingLock) {
            when (recordingState) {
                RecordingState.IDLE -> {
                    result.success(mapOf("cancelled" to true))
                }
                RecordingState.STARTING -> {
                    cancelRequested.set(true)
                    recordingState = RecordingState.STOPPING
                    pendingStopResults.add(result)
                }
                RecordingState.RECORDING -> {
                    if (cancel) cancelRequested.set(true)
                    recordingState = RecordingState.STOPPING
                    pendingStopResults.add(result)
                    isRecording.set(false)
                    try {
                        activeRecordSession?.audioRecord?.stop()
                    } catch (_: Exception) {
                    }
                }
                RecordingState.STOPPING -> {
                    if (cancel) cancelRequested.set(true)
                    pendingStopResults.add(result)
                }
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
        val prefix = sha256.take(12).ifEmpty { "voice" }
        val stamp = System.currentTimeMillis()
        val destFile = File(destDir, "${prefix}_$stamp.${writer.extension}")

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
        if (disposed) {
            result.error("DISPOSED", "Voice audio helper has been disposed", null)
            return
        }
        val file = File(path)
        if (path.isEmpty() || !file.isFile) {
            result.error("FILE_NOT_FOUND", "Audio file not found: $path", null)
            return
        }
        val oldVoiceId: String?
        val oldDuration: Int
        val myGen: Long
        synchronized(playbackLock) {
            oldVoiceId = activePlaybackVoiceId
            oldDuration = activePlaybackDurationMs
            myGen = ++playbackGeneration
            releasePlayerLocked()
        }
        if (!oldVoiceId.isNullOrEmpty()) {
            emitPlaybackEvent(
                mapOf(
                    "voiceId" to oldVoiceId,
                    "state" to "stopped",
                    "positionMs" to 0,
                    "durationMs" to oldDuration,
                ),
            )
        }

        try {
            playbackExecutor.execute {
                val staleBeforePrepare = synchronized(playbackLock) {
                    disposed || playbackGeneration != myGen
                }
                if (staleBeforePrepare) {
                    mainHandler.post {
                        result.success(mapOf("voiceId" to voiceId, "durationMs" to 0, "cancelled" to true))
                    }
                    return@execute
                }

                var preparedPlayer: MediaPlayer? = null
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
                    preparedPlayer = player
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

                    val started = synchronized(playbackLock) {
                        if (disposed || playbackGeneration != myGen) {
                            false
                        } else {
                            mediaPlayer = player
                            activePlaybackVoiceId = voiceId
                            activePlaybackDurationMs = durationMs
                            player.start()
                            true
                        }
                    }

                    if (!started) {
                        try {
                            player.release()
                        } catch (_: Exception) {
                        }
                        mainHandler.post {
                            result.success(mapOf("voiceId" to voiceId, "durationMs" to 0, "cancelled" to true))
                        }
                        return@execute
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
                    try {
                        preparedPlayer?.release()
                    } catch (_: Exception) {
                    }
                    synchronized(playbackLock) {
                        if (playbackGeneration == myGen) {
                            releasePlayerLocked()
                        }
                    }
                    mainHandler.post {
                        result.error("PLAYBACK_FAILED", err.message ?: "Failed to play audio", null)
                    }
                }
            }
        } catch (err: Exception) {
            result.error("EXECUTOR_REJECTED", err.message ?: "Failed to schedule playback", null)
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
            playbackGeneration++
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

    private class ActiveRecording(
        val seq: Long,
        val audioRecord: AudioRecord,
        val writer: VoiceAudioFileWriter,
        val baseDir: File,
        val startedAtMs: Long,
    ) {
        var totalPcmBytes: Long = 0L
        val rawPeaks = ArrayList<Int>(128)
    }
}
