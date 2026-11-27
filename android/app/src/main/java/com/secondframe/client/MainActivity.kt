package com.secondframe.client

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.CheckBox
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.RadioButton
import android.widget.RadioGroup
import android.widget.ScrollView
import android.widget.TextView
import java.net.NetworkInterface

class MainActivity : Activity() {
    private lateinit var modeGroup: RadioGroup
    private lateinit var hostField: EditText
    private lateinit var statsBox: CheckBox
    private lateinit var pairingStatus: TextView
    private lateinit var info: TextView
    private lateinit var discovered: LinearLayout
    private var nsd: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    private val modes = listOf(
        "usb" to "USB cable (adb reverse) — lowest latency",
        "wifi" to "Encrypted Wi-Fi — paired via QR code (LAN / Bonjour / IP)",
        "hotspot" to "Listen for Mac (Wi-Fi / Direct Hotspot)",
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val prefs = getPreferences(Context.MODE_PRIVATE)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(64, 48, 64, 48)
        }
        root.addView(TextView(this).apply {
            text = "SecondFrame"
            textSize = 30f
            typeface = Typeface.DEFAULT_BOLD
        })
        root.addView(TextView(this).apply {
            text = "Use this tablet as a real extended display for your Mac."
            textSize = 15f
            setPadding(0, 0, 0, 24)
        })

        modeGroup = RadioGroup(this)
        modes.forEachIndexed { i, (_, label) ->
            modeGroup.addView(RadioButton(this).apply { id = 100 + i; text = label; textSize = 17f })
        }
        modeGroup.check(100 + modes.indexOfFirst { it.first == prefs.getString("mode", "usb") }.coerceAtLeast(0))
        root.addView(modeGroup)

        hostField = EditText(this).apply {
            hint = "Mac IP address (Wi-Fi mode)"
            setText(prefs.getString("host", ""))
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
        }
        root.addView(hostField)

        discovered = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        root.addView(discovered)

        statsBox = CheckBox(this).apply {
            text = "Show stats overlay (fps, bitrate, latency)"
            isChecked = prefs.getBoolean("stats", false)
        }
        root.addView(statsBox)

        pairingStatus = TextView(this).apply {
            textSize = 14f
            setPadding(0, 8, 0, 12)
        }
        root.addView(pairingStatus)

        val buttons = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; gravity = Gravity.START }
        buttons.addView(Button(this).apply { text = "Connect"; setOnClickListener { connect() } })
        buttons.addView(Button(this).apply { text = "Scan QR to Pair"; setOnClickListener { openQrScanner() } })
        buttons.addView(Button(this).apply { text = "Paste Pairing Code"; setOnClickListener { pastePairingCode() } })
        buttons.addView(Button(this).apply { text = "Start direct hotspot"; setOnClickListener { startHotspot() } })
        buttons.addView(Button(this).apply { text = "Stop hotspot"; setOnClickListener { Hotspot.stop(); refreshInfo() } })
        root.addView(buttons)

        info = TextView(this).apply { textSize = 14f; setPadding(0, 24, 0, 0); setTextIsSelectable(true) }
        root.addView(info)

        setContentView(ScrollView(this).apply { addView(root) })
        refreshPairingStatus()
        refreshInfo()
    }

    @Suppress("DEPRECATION")
    private fun openQrScanner() {
        startActivityForResult(Intent(this, QrScannerActivity::class.java), 1001)
    }

    private fun pastePairingCode() {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as android.content.ClipboardManager
        val text = cm.primaryClip?.getItemAt(0)?.coerceToText(this)?.toString() ?: ""
        applyPairingUri(text)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == 1001 && resultCode == RESULT_OK) {
            val uri = data?.getStringExtra("uri") ?: return
            applyPairingUri(uri, autoConnect = true)
        }
    }

    private fun applyPairingUri(text: String, autoConnect: Boolean = false) {
        val parsed = PairingInfo.parse(text)
        if (parsed == null) {
            refreshInfo("Invalid pairing code. Copy or scan the QR code from SecondFrame on your Mac.")
            return
        }
        PairingPrefs.save(this, parsed)
        if (parsed.hosts.isNotEmpty()) {
            hostField.setText(parsed.hosts.joinToString(","))
        }
        modeGroup.check(101)
        refreshPairingStatus()
        refreshInfo("Paired with ${parsed.macName} (256-bit AES-GCM).")
        if (autoConnect) connect()
    }

    private fun refreshPairingStatus() {
        val p = PairingPrefs.load(this)
        if (p != null) {
            pairingStatus.text = "Encrypted Wi-Fi Paired: ${p.macName} (256-bit AES-GCM)"
            pairingStatus.setTextColor(Color.rgb(34, 150, 80))
        } else {
            pairingStatus.text = "Wi-Fi not paired yet — tap \"Scan QR to Pair\" (open QR in SecondFrame on Mac)"
            pairingStatus.setTextColor(Color.rgb(210, 120, 20))
        }
    }

    override fun onResume() {
        super.onResume()
        startDiscovery()
    }

    override fun onPause() {
        super.onPause()
        stopDiscovery()
    }

    private fun selectedMode() = modes[modeGroup.checkedRadioButtonId - 100].first

    private fun connect() {
        val mode = selectedMode()
        val raw = hostField.text.toString().trim()
        val (host, port) = if (raw.contains(":")) raw.substringBefore(":") to (raw.substringAfter(":").toIntOrNull() ?: Proto.MAC_PORT)
                           else raw to Proto.MAC_PORT
        if (mode == "wifi" && host.isEmpty()) { info.text = "Enter the Mac's IP or wait for it to be discovered."; return }
        getPreferences(Context.MODE_PRIVATE).edit()
            .putString("mode", mode).putString("host", raw).putBoolean("stats", statsBox.isChecked).apply()
        startActivity(Intent(this, StreamActivity::class.java).apply {
            putExtra("mode", mode)
            putExtra("host", if (mode == "usb") "127.0.0.1" else host)
            putExtra("port", port)
            putExtra("stats", statsBox.isChecked)
        })
    }

    // ---- Direct hotspot

    private fun startHotspot() {
        val perm = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.NEARBY_WIFI_DEVICES else Manifest.permission.ACCESS_FINE_LOCATION
        if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(perm), 1)
            return
        }
        Hotspot.start(this, onStarted = { ssid, pass ->
            modeGroup.check(102)
            refreshInfo("Direct hotspot is ON\n  Network: $ssid\n  Password: $pass\n\n" +
                "1. On the Mac, join \"$ssid\" from the Wi-Fi menu.\n" +
                "2. Tap Connect here (Direct Wi-Fi mode).\n" +
                "3. On the Mac: SecondFrame menu → Connect to Tablet Hotspot.\n\n" +
                "Note: this link has no internet; the Mac keeps internet only via Ethernet / USB tethering.")
        }, onError = { refreshInfo("Hotspot: $it") })
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) startHotspot()
        else refreshInfo("Permission is required to start the direct hotspot.")
    }

    private fun refreshInfo(extra: String? = null) {
        val ips = NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }
            .flatMap { ni -> ni.inetAddresses.toList().filter { it.address.size == 4 }.map { "${ni.name}: ${it.hostAddress}" } }
        info.text = (extra?.let { "$it\n\n" } ?: "") +
            "USB: enable USB debugging, plug in, then on the Mac run:\n  adb reverse tcp:38400 tcp:38400\n\n" +
            "This tablet's addresses: ${ips.joinToString(", ")}"
    }

    // ---- Bonjour discovery of Macs running SecondFrame

    @Suppress("DEPRECATION")
    private fun startDiscovery() {
        val m = getSystemService(Context.NSD_SERVICE) as NsdManager
        nsd = m
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceLost(info: NsdServiceInfo) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                m.resolveService(info, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(si: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(si: NsdServiceInfo) {
                        val addr = si.host?.hostAddress ?: return
                        runOnUiThread { addDiscovered(si.serviceName, addr, si.port) }
                    }
                })
            }
        }
        discoveryListener = l
        try { m.discoverServices(Proto.SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, l) } catch (_: Exception) {}
    }

    private fun stopDiscovery() {
        discoveryListener?.let { try { nsd?.stopServiceDiscovery(it) } catch (_: Exception) {} }
        discoveryListener = null
        discovered.removeAllViews()
    }

    private fun addDiscovered(name: String, addr: String, port: Int) {
        val target = "$addr:$port"
        for (i in 0 until discovered.childCount) if ((discovered.getChildAt(i).tag as? String) == target) return
        discovered.addView(Button(this).apply {
            tag = target
            text = "Mac found: $name ($target) — tap to use"
            isAllCaps = false
            setTextColor(Color.rgb(0, 120, 215))
            setOnClickListener {
                hostField.setText(target)
                modeGroup.check(101)
            }
        })
        if (hostField.text.isEmpty()) hostField.setText(target)
        discovered.visibility = View.VISIBLE
    }
}
