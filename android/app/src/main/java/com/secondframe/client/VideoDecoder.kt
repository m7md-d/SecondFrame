package com.secondframe.client

import android.media.MediaCodec
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.os.Process
import android.util.Log
import android.view.Surface
import java.nio.ByteBuffer
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/**
 * Low-latency hardware decoder rendering straight to the SurfaceView's surface.
 * Frames are presented as soon as they are decoded (no jitter buffer).
 */
class VideoDecoder(private val surface: Surface, private val onRendered: (ptsUs: Long) -> Unit) {
    private val thread = HandlerThread("sf-decoder", Process.THREAD_PRIORITY_URGENT_DISPLAY).apply { start() }
    private val handler = Handler(thread.looper)
    private val freeInputs = LinkedBlockingQueue<Int>()

    @Volatile private var codec: MediaCodec? = null
    private var mime = MediaFormat.MIMETYPE_VIDEO_HEVC
    private var width = 0
    private var height = 0
    private var fps = 120
    private var csd: ByteArray? = null

    fun configure(codecName: String, w: Int, h: Int, frameRate: Int) {
        mime = if (codecName == "avc") MediaFormat.MIMETYPE_VIDEO_AVC else MediaFormat.MIMETYPE_VIDEO_HEVC
        width = w; height = h; fps = frameRate
        csd = null
        stopCodec()
    }

    /** Returns false if the frame could not be decoded (caller should request a keyframe). */
    fun feed(flags: Int, ptsUs: Long, data: ByteArray, off: Int, len: Int): Boolean {
        if (flags and Proto.FLAG_CONFIG != 0) {
            val newCsd = data.copyOfRange(off, off + len)
            if (codec == null || !newCsd.contentEquals(csd)) {
                csd = newCsd
                startCodec()
            }
            return true
        }
        val c = codec ?: return false
        val idx = freeInputs.poll(40, TimeUnit.MILLISECONDS) ?: return false
        return try {
            val buf = c.getInputBuffer(idx) ?: return false
            buf.clear()
            buf.put(data, off, len)
            c.queueInputBuffer(idx, 0, len, ptsUs, if (flags and Proto.FLAG_KEYFRAME != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
            true
        } catch (e: Exception) {
            Log.w(TAG, "queueInputBuffer: $e")
            false
        }
    }

    private fun startCodec() {
        stopCodec()
        val fmt = MediaFormat.createVideoFormat(mime, width, height).apply {
            setByteBuffer("csd-0", ByteBuffer.wrap(csd!!))
            setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
            setInteger(MediaFormat.KEY_PRIORITY, 0) // realtime
            setInteger(MediaFormat.KEY_OPERATING_RATE, Short.MAX_VALUE.toInt())
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, width * height)
            setInteger(MediaFormat.KEY_FRAME_RATE, fps)
            // Qualcomm vendor low-latency switches (ignored on non-Qualcomm decoders).
            setInteger("vendor.qti-ext-dec-low-latency.enable", 1)
            setInteger("vendor.qti-ext-dec-picture-order.enable", 1)
        }
        val c = MediaCodec.createDecoderByType(mime)
        Log.i(TAG, "decoder ${c.name} $mime ${width}x$height @$fps")
        c.setCallback(object : MediaCodec.Callback() {
            override fun onInputBufferAvailable(mc: MediaCodec, index: Int) {
                if (mc === codec) freeInputs.offer(index)
            }
            override fun onOutputBufferAvailable(mc: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
                if (mc !== codec) return
                try { mc.releaseOutputBuffer(index, true) } catch (_: Exception) { return }
                onRendered(info.presentationTimeUs)
            }
            override fun onError(mc: MediaCodec, e: MediaCodec.CodecException) {
                Log.e(TAG, "codec error: $e")
            }
            override fun onOutputFormatChanged(mc: MediaCodec, format: MediaFormat) {
                Log.i(TAG, "output format: $format")
            }
        }, handler)
        c.configure(fmt, surface, null, 0)
        freeInputs.clear()
        codec = c
        c.start()
    }

    private fun stopCodec() {
        val c = codec ?: return
        codec = null
        freeInputs.clear()
        try { c.stop() } catch (_: Exception) {}
        try { c.release() } catch (_: Exception) {}
    }

    fun release() {
        stopCodec()
        thread.quitSafely()
    }

    companion object {
        const val TAG = "SecondFrame"

        fun supportedCodecs(): List<String> {
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { !it.isEncoder }
            val out = mutableListOf<String>()
            if (list.any { ci -> ci.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, true) } }) out += "hevc"
            if (list.any { ci -> ci.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_AVC, true) } }) out += "avc"
            return out
        }
    }
}
