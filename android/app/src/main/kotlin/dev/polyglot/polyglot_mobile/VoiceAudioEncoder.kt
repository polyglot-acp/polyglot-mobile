package dev.polyglot.polyglot_mobile

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Audio persistence writer contract for [VoiceAudioHelper] Track A.
 */
internal interface VoiceAudioFileWriter {
    val file: File
    val extension: String
    val codecName: String
    val mimeType: String
    fun writePcm(data: ByteArray, length: Int)
    fun finish(discard: Boolean): Boolean
}

/**
 * Hardware-accelerated AAC-LC encoder writing directly to an `.m4a` MP4
 * container (16 kHz mono, 28 kbps).
 */
internal class AacVoiceFileWriter(
    override val file: File,
    private val sampleRate: Int = 16000,
    private val channelCount: Int = 1,
    private val bytesPerSample: Int = 2,
    bitRate: Int = 28000,
) : VoiceAudioFileWriter {
    override val extension = "m4a"
    override val codecName = "aac"
    override val mimeType = "audio/mp4"

    private val codec: MediaCodec
    private val muxer: MediaMuxer
    private val bufferInfo = MediaCodec.BufferInfo()
    private var trackIndex = -1
    private var muxerStarted = false
    private var totalSamples: Long = 0L
    private var lastWrittenPtsUs: Long = -1L
    private var failed = false
    private var closed = false

    companion object {
        private const val MAX_INPUT_DEQUEUE_ATTEMPTS = 25
    }

    init {
        val format = MediaFormat.createAudioFormat(
            MediaFormat.MIMETYPE_AUDIO_AAC,
            sampleRate,
            channelCount,
        ).apply {
            setInteger(
                MediaFormat.KEY_AAC_PROFILE,
                MediaCodecInfo.CodecProfileLevel.AACObjectLC,
            )
            setInteger(MediaFormat.KEY_BIT_RATE, bitRate)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
        }
        codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        try {
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            codec.start()
            muxer = MediaMuxer(
                file.absolutePath,
                MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4,
            )
        } catch (err: Exception) {
            try {
                codec.release()
            } catch (_: Exception) {
            }
            throw err
        }
    }

    override fun writePcm(data: ByteArray, length: Int) {
        if (closed || failed || length <= 0) return
        var offset = 0
        var stalledAttempts = 0
        while (offset < length) {
            val inputIdx = codec.dequeueInputBuffer(10_000L)
            if (inputIdx >= 0) {
                stalledAttempts = 0
                val inputBuf = codec.getInputBuffer(inputIdx)
                    ?: throw IllegalStateException("AAC encoder returned null input buffer")
                inputBuf.clear()
                val toCopy = min(inputBuf.remaining(), length - offset)
                if (toCopy <= 0) {
                    throw IllegalStateException("AAC encoder input buffer has zero capacity")
                }
                inputBuf.put(data, offset, toCopy)
                val ptsUs = (totalSamples * 1_000_000L) / sampleRate
                codec.queueInputBuffer(inputIdx, 0, toCopy, ptsUs, 0)
                totalSamples += (toCopy / bytesPerSample)
                offset += toCopy
            } else {
                stalledAttempts++
                if (stalledAttempts >= MAX_INPUT_DEQUEUE_ATTEMPTS) {
                    failed = true
                    throw IllegalStateException("AAC encoder input buffer stalled")
                }
            }
            drainEncoder(endOfStream = false)
        }
    }

    override fun finish(discard: Boolean): Boolean {
        if (closed) return !discard && !failed && file.isFile
        closed = true
        val shouldDiscard = discard || failed
        var ok = !shouldDiscard
        if (!shouldDiscard) {
            try {
                var queuedEos = false
                for (attempt in 0 until 20) {
                    val inputIdx = codec.dequeueInputBuffer(20_000L)
                    if (inputIdx >= 0) {
                        val ptsUs = (totalSamples * 1_000_000L) / sampleRate
                        codec.queueInputBuffer(
                            inputIdx,
                            0,
                            0,
                            ptsUs,
                            MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                        )
                        queuedEos = true
                        break
                    }
                    drainEncoder(endOfStream = false)
                }
                if (queuedEos) {
                    drainEncoder(endOfStream = true)
                }
            } catch (_: Exception) {
                ok = false
            }
        }
        try {
            codec.stop()
        } catch (_: Exception) {
        }
        try {
            codec.release()
        } catch (_: Exception) {
        }
        try {
            if (muxerStarted) {
                muxer.stop()
            } else {
                ok = false
            }
        } catch (_: Exception) {
            ok = false
        }
        try {
            muxer.release()
        } catch (_: Exception) {
        }
        if (shouldDiscard || !ok) {
            file.delete()
            return false
        }
        return file.isFile && file.length() > 0L
    }

    private fun drainEncoder(endOfStream: Boolean) {
        var iterations = 0
        while (iterations < 128) {
            iterations++
            val outputIdx = codec.dequeueOutputBuffer(
                bufferInfo,
                if (endOfStream) 15_000L else 0L,
            )
            when {
                outputIdx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!endOfStream) break
                }
                outputIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    if (!muxerStarted) {
                        trackIndex = muxer.addTrack(codec.outputFormat)
                        muxer.start()
                        muxerStarted = true
                    }
                }
                outputIdx >= 0 -> {
                    val outBuf = codec.getOutputBuffer(outputIdx)
                    if (outBuf != null &&
                        bufferInfo.size > 0 &&
                        (bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) == 0 &&
                        muxerStarted
                    ) {
                        val rawPts = bufferInfo.presentationTimeUs
                        val monotonicPts = if (lastWrittenPtsUs < 0L) {
                            rawPts.coerceAtLeast(0L)
                        } else if (rawPts <= lastWrittenPtsUs) {
                            lastWrittenPtsUs + 1L
                        } else {
                            rawPts
                        }
                        bufferInfo.presentationTimeUs = monotonicPts
                        lastWrittenPtsUs = monotonicPts
                        outBuf.position(bufferInfo.offset)
                        outBuf.limit(bufferInfo.offset + bufferInfo.size)
                        muxer.writeSampleData(trackIndex, outBuf, bufferInfo)
                    }
                    val reachedEos =
                        (bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0
                    codec.releaseOutputBuffer(outputIdx, false)
                    if (reachedEos) break
                }
            }
        }
    }
}

/**
 * Zero-dependency 16 kHz mono PCM16 WAV fallback if AAC hardware encoding fails.
 */
internal class WavVoiceFileWriter(
    override val file: File,
    private val sampleRate: Int = 16000,
    private val channelCount: Int = 1,
    private val bytesPerSample: Int = 2,
) : VoiceAudioFileWriter {
    override val extension = "wav"
    override val codecName = "wav"
    override val mimeType = "audio/wav"

    private val out = FileOutputStream(file)
    private var dataBytes = 0L
    private var closed = false

    init {
        out.write(ByteArray(44))
    }

    override fun writePcm(data: ByteArray, length: Int) {
        if (closed || length <= 0) return
        out.write(data, 0, length)
        dataBytes += length
    }

    override fun finish(discard: Boolean): Boolean {
        if (closed) return !discard && file.isFile
        closed = true
        try {
            out.flush()
            out.close()
        } catch (_: Exception) {
        }
        if (discard || dataBytes <= 0L) {
            file.delete()
            return false
        }
        return try {
            RandomAccessFile(file, "rw").use { raf ->
                raf.seek(0)
                raf.write(buildWavHeader(dataBytes))
            }
            true
        } catch (_: Exception) {
            file.delete()
            false
        }
    }

    private fun buildWavHeader(pcmLength: Long): ByteArray {
        val totalDataLen = pcmLength + 36
        val byteRate = sampleRate * channelCount * bytesPerSample
        val buf = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(totalDataLen.toInt())
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        buf.put("fmt ".toByteArray(Charsets.US_ASCII))
        buf.putInt(16)
        buf.putShort(1)
        buf.putShort(channelCount.toShort())
        buf.putInt(sampleRate)
        buf.putInt(byteRate)
        buf.putShort((channelCount * bytesPerSample).toShort())
        buf.putShort((bytesPerSample * 8).toShort())
        buf.put("data".toByteArray(Charsets.US_ASCII))
        buf.putInt(pcmLength.toInt())
        return buf.array()
    }
}

internal fun computeNormalizedPeak(pcmBytes: ByteArray, length: Int): Int {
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

internal fun downsampleWaveform(raw: List<Int>, targetCount: Int): List<Int> {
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

internal fun sha256Hex(file: File): String {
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
