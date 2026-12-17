package com.mohamedalahadi.dsacms_admin

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteOrder
import kotlin.concurrent.thread
import kotlin.math.min
import kotlin.math.roundToInt

// FlutterFragmentActivity مطلوبة من local_auth لعرض نافذة البصمة/الوجه.
// تنبيه بناء: سير العمل يولّد بنية أندرويد بـ flutter create، فيجب حفظ هذا
// الملف في قائمة الحفظ قبل التوليد وإلا رجع FlutterActivity وانكسرت البصمة.
// فيه أيضاً ضغط الصوت قبل الرفع (طلب الإدارة): MediaCodec أصلي بلا مكتبات،
// Opus مونو (32/48/64kbps حسب اختيار المستخدم) داخل .opus، ورجوع AAC داخل
// .m4a بنفس المعدل إن غاب مشفّر Opus (أندرويد أقدم من 10).
class MainActivity : FlutterFragmentActivity() {
    private var channel: MethodChannel? = null
    @Volatile private var compressCancelled = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "dsacms_admin/audio_compress").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "cancel" -> { compressCancelled = true; result.success(null) }
                    "compress" -> {
                        val input = call.argument<String>("input")
                        val output = call.argument<String>("output")
                        val bitrate = call.argument<Int>("bitrate") ?: 48000
                        val sampleRate = call.argument<Int>("sampleRate") ?: 48000
                        if (input == null || output == null) {
                            result.error("bad_args", "مسار الملف ناقص", null)
                        } else {
                            compressCancelled = false
                            thread(name = "audio-compress") {
                                try {
                                    val (size, format) = transcode(
                                        input, output, bitrate, sampleRate) { p ->
                                        Handler(Looper.getMainLooper()).post {
                                            channel?.invokeMethod("progress", p)
                                        }
                                    }
                                    Handler(Looper.getMainLooper()).post {
                                        result.success(mapOf(
                                            "size" to size, "format" to format))
                                    }
                                } catch (e: CancelledException) {
                                    File(output).delete()
                                    Handler(Looper.getMainLooper()).post {
                                        result.error("cancelled", "أُلغي الضغط", null)
                                    }
                                } catch (e: Exception) {
                                    File(output).delete()
                                    Handler(Looper.getMainLooper()).post {
                                        result.error("compress_failed",
                                            e.message ?: "تعذر ضغط هذا الملف", null)
                                    }
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private class CancelledException : Exception()

    // إعادة عيّنة خطية بسيطة مع حالة، كافية للكلام.
    private class Resampler(private val inRate: Int, private val outRate: Int) {
        private var prev = 0
        private var pos = 0.0
        fun process(input: ShortArray): ShortArray {
            if (inRate == outRate) return input
            val ratio = inRate.toDouble() / outRate
            val out = ArrayList<Short>((input.size / ratio).toInt() + 2)
            var i = pos
            while (i < input.size) {
                val idx = i.toInt()
                val frac = i - idx
                val a = if (idx == 0) prev else input[idx - 1].toInt()
                val b = input[idx].toInt()
                out.add((a + (b - a) * frac).roundToInt()
                    .coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort())
                i += ratio
            }
            pos = i - input.size
            if (input.isNotEmpty()) prev = input[input.size - 1].toInt()
            return out.toShortArray()
        }
    }

    private fun transcode(input: String, output: String, bitrate: Int,
                          sampleRate: Int,
                          onProgress: (Double) -> Unit): Pair<Long, String> {
        val outRate = sampleRate
        val extractor = MediaExtractor()
        extractor.setDataSource(input)
        var track = -1
        var inFormat: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val f = extractor.getTrackFormat(i)
            if ((f.getString(MediaFormat.KEY_MIME) ?: "").startsWith("audio/")) {
                track = i; inFormat = f; break
            }
        }
        if (track < 0 || inFormat == null) {
            extractor.release()
            throw IllegalArgumentException("لا يوجد مسار صوتي في الملف")
        }
        extractor.selectTrack(track)
        val durationUs = if (inFormat.containsKey(MediaFormat.KEY_DURATION))
            inFormat.getLong(MediaFormat.KEY_DURATION) else 0L

        val decoder = MediaCodec.createDecoderByType(
            inFormat.getString(MediaFormat.KEY_MIME)!!)
        decoder.configure(inFormat, null, null, 0)
        decoder.start()

        // Opus أولاً (أندرويد 10+) داخل حاوية OGG، وإلا AAC داخل MP4.
        var format = "opus"
        var encoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        if (Build.VERSION.SDK_INT >= 29) {
            try {
                val f = MediaFormat.createAudioFormat(
                    MediaFormat.MIMETYPE_AUDIO_OPUS, outRate, 1).apply {
                    setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                    setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
                }
                encoder = MediaCodec.createEncoderByType(
                    MediaFormat.MIMETYPE_AUDIO_OPUS)
                encoder.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
                encoder.start()
                muxer = MediaMuxer(output, MediaMuxer.OutputFormat.MUXER_OUTPUT_OGG)
            } catch (e: Exception) {
                try { encoder?.release() } catch (_: Exception) {}
                encoder = null; muxer = null
            }
        }
        if (encoder == null || muxer == null) {
            format = "aac"
            val f = MediaFormat.createAudioFormat(
                MediaFormat.MIMETYPE_AUDIO_AAC, outRate, 1).apply {
                setInteger(MediaFormat.KEY_AAC_PROFILE,
                    MediaCodecInfo.CodecProfileLevel.AACObjectLC)
                setInteger(MediaFormat.KEY_BIT_RATE, bitrate)
                setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16384)
            }
            encoder = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
            encoder.configure(f, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            encoder.start()
            muxer = MediaMuxer(output, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        }
        val enc = encoder!!
        val mux = muxer!!
        var muxTrack = -1
        var muxStarted = false

        var inRate = inFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var inChannels = inFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        var resampler = Resampler(inRate, outRate)
        val pending = ArrayDeque<Short>()
        var fedSamples = 0L
        var extractorDone = false
        var decoderDone = false
        var encoderDone = false
        var lastProgress = -1.0
        val info = MediaCodec.BufferInfo()

        try {
            while (!encoderDone) {
                if (compressCancelled) throw CancelledException()

                if (!extractorDone) {
                    val idx = decoder.dequeueInputBuffer(5000)
                    if (idx >= 0) {
                        val buf = decoder.getInputBuffer(idx)!!
                        val n = extractor.readSampleData(buf, 0)
                        if (n < 0) {
                            decoder.queueInputBuffer(idx, 0, 0, 0,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            extractorDone = true
                        } else {
                            val pts = extractor.sampleTime
                            decoder.queueInputBuffer(idx, 0, n, pts, 0)
                            if (durationUs > 0) {
                                val p = (pts.toDouble() / durationUs).coerceIn(0.0, 1.0)
                                if (p - lastProgress >= 0.02) {
                                    lastProgress = p; onProgress(p)
                                }
                            }
                            extractor.advance()
                        }
                    }
                }

                if (!decoderDone) {
                    val idx = decoder.dequeueOutputBuffer(info, 5000)
                    when {
                        idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                            val f = decoder.outputFormat
                            inRate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                            inChannels = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                            resampler = Resampler(inRate, outRate)
                        }
                        idx >= 0 -> {
                            if (info.size > 0) {
                                val buf = decoder.getOutputBuffer(idx)!!
                                buf.position(info.offset)
                                buf.limit(info.offset + info.size)
                                val shorts = ShortArray(info.size / 2)
                                buf.order(ByteOrder.nativeOrder())
                                    .asShortBuffer().get(shorts)
                                val ch = maxOf(1, inChannels)
                                val frames = shorts.size / ch
                                val mono = ShortArray(frames)
                                for (fr in 0 until frames) {
                                    var sum = 0
                                    for (c in 0 until ch) sum += shorts[fr * ch + c]
                                    mono[fr] = (sum / ch).toShort()
                                }
                                resampler.process(mono).forEach { pending.add(it) }
                            }
                            val eos = info.flags and
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                            decoder.releaseOutputBuffer(idx, false)
                            if (eos) decoderDone = true
                        }
                    }
                }

                run {
                    val idx = enc.dequeueInputBuffer(5000)
                    if (idx >= 0) {
                        val buf = enc.getInputBuffer(idx)!!
                        val take = min(pending.size, min(buf.capacity() / 2, 4096))
                        if (take > 0) {
                            buf.clear()
                            val sb = buf.order(ByteOrder.nativeOrder()).asShortBuffer()
                            repeat(take) { sb.put(pending.removeFirst()) }
                            val pts = fedSamples * 1_000_000L / outRate
                            fedSamples += take
                            enc.queueInputBuffer(idx, 0, take * 2, pts, 0)
                        } else if (decoderDone) {
                            val pts = fedSamples * 1_000_000L / outRate
                            enc.queueInputBuffer(idx, 0, 0, pts,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        } else {
                            enc.queueInputBuffer(idx, 0, 0, 0, 0)
                        }
                    }
                }

                val oidx = enc.dequeueOutputBuffer(info, 5000)
                when {
                    oidx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        muxTrack = mux.addTrack(enc.outputFormat)
                        mux.start(); muxStarted = true
                    }
                    oidx >= 0 -> {
                        val buf = enc.getOutputBuffer(oidx)!!
                        if (info.size > 0 && muxStarted &&
                            info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            mux.writeSampleData(muxTrack, buf, info)
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                            encoderDone = true
                        }
                        enc.releaseOutputBuffer(oidx, false)
                    }
                }
            }
        } finally {
            try { decoder.stop() } catch (_: Exception) {}
            decoder.release()
            try { enc.stop() } catch (_: Exception) {}
            enc.release()
            if (muxStarted) try { mux.stop() } catch (_: Exception) {}
            mux.release()
            extractor.release()
        }
        onProgress(1.0)
        return File(output).length() to format
    }
}
