package com.secondframe.client

import android.os.Process
import android.util.Log
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.atomic.AtomicBoolean

/** Framed connection: [u8 type][u32 BE length][payload]. One reader and one writer thread. */
class Connection(private val socket: Socket, private val listener: Listener) {
    interface Listener {
        fun onMessage(type: Int, buf: ByteArray, len: Int)
        fun onClosed(error: Throwable?)
    }

    private val queue = LinkedBlockingQueue<ByteArray>()
    private val closed = AtomicBoolean(false)
    private val poison = ByteArray(0)
    @Volatile private var cipher: SessionCipher? = null

    init {
        socket.tcpNoDelay = true
        try { socket.receiveBufferSize = 4 * 1024 * 1024 } catch (_: Exception) {}
        try { socket.sendBufferSize = 64 * 1024 } catch (_: Exception) {}
        try { socket.trafficClass = 0xB8 } catch (_: Exception) {} // DSCP EF: low-latency traffic
    }

    fun enableEncryption(c: SessionCipher) {
        cipher = c
    }

    fun start() {
        Thread({ readLoop() }, "sf-reader").start()
        Thread({ writeLoop() }, "sf-writer").start()
    }

    fun send(type: Int, payload: ByteArray = ByteArray(0)) {
        if (closed.get()) return
        val activeCipher = cipher
        val body = if (activeCipher != null) {
            try { activeCipher.encrypt(payload) } catch (e: Exception) { close(e); return }
        } else payload
        val msg = ByteArray(5 + body.size)
        msg[0] = type.toByte()
        val n = body.size
        msg[1] = (n ushr 24).toByte(); msg[2] = (n ushr 16).toByte()
        msg[3] = (n ushr 8).toByte(); msg[4] = n.toByte()
        System.arraycopy(body, 0, msg, 5, n)
        queue.offer(msg)
    }

    fun close(error: Throwable? = null) {
        if (!closed.compareAndSet(false, true)) return
        queue.offer(poison)
        try { socket.close() } catch (_: Exception) {}
        listener.onClosed(error)
    }

    private fun readLoop() {
        try { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_DISPLAY) } catch (_: Exception) {}
        var buf = ByteArray(1 shl 20)
        try {
            val input = DataInputStream(BufferedInputStream(socket.getInputStream(), 1 shl 20))
            while (!closed.get()) {
                val type = input.readUnsignedByte()
                val len = input.readInt()
                if (len < 0 || len > 32 * 1024 * 1024) throw IllegalStateException("bad length $len")
                if (len > buf.size) buf = ByteArray(len + (len shr 1))
                input.readFully(buf, 0, len)
                val activeCipher = cipher
                if (activeCipher != null) {
                    val plain = activeCipher.decrypt(buf, len)
                    listener.onMessage(type, plain, plain.size)
                } else {
                    listener.onMessage(type, buf, len)
                }
            }
        } catch (e: Throwable) {
            if (!closed.get()) Log.w(TAG, "reader: $e")
            close(e)
        }
    }

    private fun writeLoop() {
        try {
            val out = BufferedOutputStream(socket.getOutputStream(), 16 * 1024)
            while (!closed.get()) {
                val m = queue.take()
                if (m === poison) break
                out.write(m)
                if (queue.isEmpty()) out.flush()
            }
        } catch (e: Throwable) {
            if (!closed.get()) Log.w(TAG, "writer: $e")
            close(e)
        }
    }

    companion object { const val TAG = "SecondFrame" }
}
