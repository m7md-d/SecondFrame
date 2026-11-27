package com.secondframe.client

import android.view.MotionEvent
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Wire protocol — must match mac/Sources/SecondFrame/Protocol.swift and docs/PROTOCOL.md. */
object Proto {
    const val HELLO = 0x01
    const val CONFIGURE = 0x02
    const val VIDEO = 0x03
    const val REQUEST_KEYFRAME = 0x04
    const val OVERLAY_CONFIG = 0x05
    const val AUTH_CHALLENGE = 0x06
    const val AUTH_RESPONSE = 0x07
    const val AUTH_OK = 0x08
    const val INPUT = 0x10
    const val PING = 0x20
    const val PONG = 0x21

    const val FLAG_CONFIG = 0x01
    const val FLAG_KEYFRAME = 0x02

    const val MAC_PORT = 38400     // Mac listens (USB via adb reverse, Wi-Fi via Bonjour)
    const val TABLET_PORT = 38401  // Tablet listens (tablet-hosted hotspot / Mac-initiated Wi-Fi)
    const val SERVICE_TYPE = "_secondframe._tcp."
    const val TABLET_SERVICE_TYPE = "_secondframe-tab._tcp."

    private const val POINTER_BYTES = 2 + 5 * 4

    /**
     * Encodes one pointer sample.
     * [u8 action][u8 actionIndex][u16 buttons][u8 count] then per pointer:
     * [u8 id][u8 tool][f32 x][f32 y][f32 pressure][f32 tilt][f32 orientation]
     * x/y are normalized 0..1 over the view. history < 0 means the current sample.
     */
    fun encodeInput(ev: MotionEvent, action: Int, w: Float, h: Float, history: Int = -1): ByteArray {
        val n = ev.pointerCount.coerceAtMost(16)
        val b = ByteBuffer.allocate(5 + n * POINTER_BYTES).order(ByteOrder.BIG_ENDIAN)
        b.put(action.toByte())
        b.put(ev.actionIndex.toByte())
        b.putShort(ev.buttonState.toShort())
        b.put(n.toByte())
        for (i in 0 until n) {
            b.put(ev.getPointerId(i).toByte())
            b.put(ev.getToolType(i).toByte())
            if (history >= 0) {
                b.putFloat(ev.getHistoricalX(i, history) / w)
                b.putFloat(ev.getHistoricalY(i, history) / h)
                b.putFloat(ev.getHistoricalPressure(i, history))
                b.putFloat(ev.getHistoricalAxisValue(MotionEvent.AXIS_TILT, i, history))
                b.putFloat(ev.getHistoricalOrientation(i, history))
            } else {
                b.putFloat(ev.getX(i) / w)
                b.putFloat(ev.getY(i) / h)
                b.putFloat(ev.getPressure(i))
                b.putFloat(ev.getAxisValue(MotionEvent.AXIS_TILT, i))
                b.putFloat(ev.getOrientation(i))
            }
        }
        return b.array()
    }

    fun u64(v: Long): ByteArray = ByteBuffer.allocate(8).order(ByteOrder.BIG_ENDIAN).putLong(v).array()
}
