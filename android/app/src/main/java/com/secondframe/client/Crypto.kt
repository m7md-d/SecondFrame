package com.secondframe.client

import android.content.Context
import android.net.Uri
import android.util.Base64
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

data class PairingInfo(
    val hosts: List<String>,
    val port: Int,
    val keyBase64Url: String,
    val macName: String,
) {
    fun keyBytes(): ByteArray? = try {
        val raw = Base64.decode(keyBase64Url, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
        if (raw.size == 32) raw else null
    } catch (_: Exception) { null }

    companion object {
        fun parse(text: String): PairingInfo? {
            val trimmed = text.trim()
            if (!trimmed.startsWith("sf://pair")) return null
            val uri = Uri.parse(trimmed)
            val key = uri.getQueryParameter("k") ?: return null
            val hosts = (uri.getQueryParameter("h") ?: "")
                .split(",").map { it.trim() }.filter { it.isNotEmpty() }
            val port = uri.getQueryParameter("p")?.toIntOrNull() ?: Proto.MAC_PORT
            val name = uri.getQueryParameter("n") ?: "Mac"
            val info = PairingInfo(hosts, port, key, name)
            return if (info.keyBytes() != null) info else null
        }
    }
}

object PairingPrefs {
    private const val FILE = "secondframe_pairing"

    fun save(ctx: Context, info: PairingInfo) {
        ctx.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit()
            .putString("key", info.keyBase64Url)
            .putString("hosts", info.hosts.joinToString(","))
            .putInt("port", info.port)
            .putString("name", info.macName)
            .apply()
    }

    fun load(ctx: Context): PairingInfo? {
        val p = ctx.getSharedPreferences(FILE, Context.MODE_PRIVATE)
        val key = p.getString("key", null) ?: return null
        val hosts = (p.getString("hosts", "") ?: "").split(",").map { it.trim() }.filter { it.isNotEmpty() }
        val port = p.getInt("port", Proto.MAC_PORT)
        val name = p.getString("name", "Mac") ?: "Mac"
        val info = PairingInfo(hosts, port, key, name)
        return if (info.keyBytes() != null) info else null
    }
}

/**
 * Per-session AES-256-GCM cipher matching mac/Sources/SecondFrame/Pairing.swift byte-for-byte.
 * Uses separate send/recv 256-bit keys and monotonic 64-bit big-endian sequence nonces.
 */
class SessionCipher(psk: ByteArray, serverNonce: ByteArray, clientNonce: ByteArray) {
    private val sendKey = SecretKeySpec(deriveKey(psk, serverNonce, clientNonce, "sf-t2m"), "AES")
    private val recvKey = SecretKeySpec(deriveKey(psk, serverNonce, clientNonce, "sf-m2t"), "AES")
    private val sendCipher = Cipher.getInstance("AES/GCM/NoPadding")
    private val recvCipher = Cipher.getInstance("AES/GCM/NoPadding")
    private val sendLock = Any()
    private val recvLock = Any()
    private var sendSeq = 0L
    private var recvSeq = 0L

    fun encrypt(plain: ByteArray): ByteArray = synchronized(sendLock) {
        val nonce = buildNonce(sendSeq++)
        sendCipher.init(Cipher.ENCRYPT_MODE, sendKey, GCMParameterSpec(128, nonce))
        sendCipher.doFinal(plain)
    }

    fun decrypt(buf: ByteArray, len: Int): ByteArray = synchronized(recvLock) {
        val nonce = buildNonce(recvSeq++)
        recvCipher.init(Cipher.DECRYPT_MODE, recvKey, GCMParameterSpec(128, nonce))
        recvCipher.doFinal(buf, 0, len)
    }

    private fun buildNonce(seq: Long): ByteArray {
        val b = ByteBuffer.allocate(12).order(ByteOrder.BIG_ENDIAN)
        b.putInt(0)
        b.putLong(seq)
        return b.array()
    }

    companion object {
        private val rng = SecureRandom()

        fun randomBytes(count: Int): ByteArray = ByteArray(count).also { rng.nextBytes(it) }

        fun computeAuthTag(psk: ByteArray, serverNonce: ByteArray, clientNonce: ByteArray): ByteArray {
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(psk, "HmacSHA256"))
            mac.update(serverNonce)
            mac.update(clientNonce)
            return mac.doFinal()
        }

        private fun deriveKey(psk: ByteArray, s: ByteArray, c: ByteArray, label: String): ByteArray {
            val md = MessageDigest.getInstance("SHA-256")
            md.update(psk)
            md.update(s)
            md.update(c)
            md.update(label.toByteArray(Charsets.UTF_8))
            return md.digest()
        }
    }
}
