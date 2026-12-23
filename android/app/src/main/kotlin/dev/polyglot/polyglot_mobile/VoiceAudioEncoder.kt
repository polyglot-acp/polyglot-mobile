package dev.polyglot.polyglot_mobile

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.min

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
    private var closed = false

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
        if (closed || length <= 0) return
        var offset = 0
        while (offset < length) {
            val inputIdx = codec.dequeueInputBuffer(10_000L)
            if (inputIdx >= 0) {
                val inputBuf = codec.getInputBuffer(inputIdx) ?: break
                inputBuf.clear()
                val toCopy = min(inputBuf.remaining(), length - offset)
                inputBuf.put(data, offset, toCopy)
                val ptsUs = (totalSamples * 1_000_000L) / sampleRate
                codec.queueInputBuffer(inputIdx, 0, toCopy, ptsUs, 0)
                totalSamples += (toCopy / bytesPerSample)
                offset += toCopy
            }
            drainEncoder(endOfStream = false)
        }
    }

    override fun finish(discard: Boolean): Boolean {
        if (closed) return !discard && file.isFile
        closed = true
        var ok = !discard
        if (!discard) {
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
        if (discard || !ok) {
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
