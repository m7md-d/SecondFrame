package com.secondframe.client

import android.content.Context
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.Looper
import android.util.Log

/**
 * Direct Wi-Fi link: the tablet hosts a LocalOnlyHotspot (no router in between).
 * On devices supporting STA/AP concurrency, the tablet can stay on regular Wi-Fi too.
 *
 * Note: a LocalOnlyHotspot does not provide internet. A Mac that joins it loses Wi-Fi
 * internet unless it has another uplink (Ethernet / iPhone USB tethering).
 */
object Hotspot {
    private var reservation: WifiManager.LocalOnlyHotspotReservation? = null

    val isActive get() = reservation != null

    fun start(ctx: Context, onStarted: (ssid: String, pass: String) -> Unit, onError: (String) -> Unit) {
        if (reservation != null) { describe()?.let { onStarted(it.first, it.second) }; return }
        val wm = ctx.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        Log.i("SecondFrame", "STA+AP concurrency supported: ${wm.isStaApConcurrencySupported}")
        try {
            wm.startLocalOnlyHotspot(object : WifiManager.LocalOnlyHotspotCallback() {
                override fun onStarted(r: WifiManager.LocalOnlyHotspotReservation) {
                    reservation = r
                    val d = describe()
                    if (d != null) onStarted(d.first, d.second) else onError("Hotspot started but details unavailable")
                }
                override fun onStopped() { reservation = null }
                override fun onFailed(reason: Int) {
                    onError(when (reason) {
                        ERROR_NO_CHANNEL -> "No Wi-Fi channel available"
                        ERROR_TETHERING_DISALLOWED -> "Hotspot not allowed on this device"
                        ERROR_INCOMPATIBLE_MODE -> "Incompatible mode (turn off the regular hotspot)"
                        else -> "Hotspot failed ($reason)"
                    })
                }
            }, Handler(Looper.getMainLooper()))
        } catch (e: SecurityException) {
            onError("Permission denied: ${e.message}")
        } catch (e: Exception) {
            onError("Hotspot error: ${e.message}")
        }
    }

    private fun describe(): Pair<String, String>? {
        val cfg = reservation?.softApConfiguration ?: return null
        val ssid = cfg.wifiSsid?.toString()?.trim('"') ?: return null
        return ssid to (cfg.passphrase ?: "")
    }

    fun stop() {
        reservation?.close()
        reservation = null
    }
}
