package com.secondframe.client

import android.Manifest
import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Bundle
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView
import java.net.NetworkInterface

class MainActivity : Activity() {
    private val bgColor = Color.parseColor("#0A0F1E")
    private val cardColor = Color.parseColor("#131B31")
    private val cardSelected = Color.parseColor("#18294A")
    private val borderColor = Color.parseColor("#243254")
    private val accentColor = Color.parseColor("#22A7F2")
    private val textPrimary = Color.parseColor("#F1F5F9")
    private val textSecondary = Color.parseColor("#94A3B8")
    private val greenColor = Color.parseColor("#22C55E")
    private val amberColor = Color.parseColor("#F59E0B")

    private var selectedMode = "usb"
    private var pinApp = false
    private val modeCards = mutableMapOf<String, LinearLayout>()
    private lateinit var hostField: EditText
    private lateinit var pairingBadge: TextView
    private lateinit var infoText: TextView
    private lateinit var discoveredBox: LinearLayout
    private lateinit var emptyDiscovered: TextView
    private lateinit var hotspotBtn: Button

    private var nsd: NsdManager? = null
    private var discoveryListener: NsdManager.DiscoveryListener? = null

    private val modes = listOf(
        Triple("usb", "USB Cable", "Lowest latency · 120 Hz · Uses adb reverse"),
        Triple("wifi", "Encrypted Wi-Fi", "AES-256-GCM · QR paired · LAN or Bonjour"),
        Triple("hotspot", "Listen / Direct Hotspot", "Tablet listens on port 38401 for Mac"),
    )

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()

    private fun roundedBg(fill: Int, stroke: Int = 0, strokeWidth: Int = 0, radiusDp: Int = 14) =
        GradientDrawable().apply {
            setColor(fill)
            cornerRadius = dp(radiusDp).toFloat()
            if (stroke != 0 && strokeWidth > 0) setStroke(dp(strokeWidth), stroke)
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.statusBarColor = bgColor
        window.navigationBarColor = bgColor

        val prefs = getPreferences(Context.MODE_PRIVATE)
        selectedMode = prefs.getString("mode", "usb") ?: "usb"
        pinApp = prefs.getBoolean("pinApp", false)

        val maxContentW = kotlin.math.min(dp(920), resources.displayMetrics.widthPixels - dp(40))
        val page = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(bgColor)
            setPadding(dp(24), dp(24), dp(24), dp(24))
            layoutParams = android.widget.FrameLayout.LayoutParams(maxContentW, -2, Gravity.CENTER_HORIZONTAL)
        }

        // Top Header
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 0, 0, dp(20))
        }
        header.addView(ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44)).apply { marginEnd = dp(14) }
        })
        val titleCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        titleCol.addView(TextView(this).apply {
            text = "SecondFrame"
            textSize = 24f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(textPrimary)
        })
        titleCol.addView(TextView(this).apply {
            text = "Extended macOS display with low-latency video, touch & stylus"
            textSize = 13f
            setTextColor(textSecondary)
        })
        header.addView(titleCol, LinearLayout.LayoutParams(0, -2, 1f))

        pairingBadge = TextView(this).apply {
            textSize = 12f
            typeface = Typeface.DEFAULT_BOLD
            setPadding(dp(12), dp(6), dp(12), dp(6))
        }
        header.addView(pairingBadge)
        page.addView(header)

        // Two-column responsive body
        val columns = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            layoutParams = LinearLayout.LayoutParams(-1, -2)
        }

        // LEFT COLUMN: Connection Modes + Primary Connect Button
        val leftCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(16) }
        }
        leftCol.addView(sectionTitle("CONNECTION MODE"))

        for ((key, title, subtitle) in modes) {
            val card = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                setPadding(dp(16), dp(14), dp(16), dp(14))
                layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(10) }
                isClickable = true
                setOnClickListener { selectMode(key) }
            }
            card.addView(TextView(this).apply {
                text = title
                textSize = 16f
                typeface = Typeface.DEFAULT_BOLD
                setTextColor(textPrimary)
            })
            card.addView(TextView(this).apply {
                text = subtitle
                textSize = 12.5f
                setTextColor(textSecondary)
                setPadding(0, dp(3), 0, 0)
            })
            modeCards[key] = card
            leftCol.addView(card)
        }

        // Lock to Screen (App Pinning) option card
        val pinCard = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = roundedBg(cardColor, borderColor, 1, 14)
            setPadding(dp(16), dp(12), dp(14), dp(12))
            layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(2); bottomMargin = dp(10) }
        }
        val pinTextCol = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        pinTextCol.addView(TextView(this).apply {
            text = "Lock to Screen (Pin App)"
            textSize = 14.5f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(textPrimary)
        })
        pinTextCol.addView(TextView(this).apply {
            text = "Require tablet PIN/biometrics to exit SecondFrame"
            textSize = 11.5f
            setTextColor(textSecondary)
            setPadding(0, dp(2), 0, 0)
        })
        val pinSwitch = Switch(this).apply {
            isChecked = pinApp
            setOnCheckedChangeListener { _, checked ->
                pinApp = checked
                prefs.edit().putBoolean("pinApp", checked).apply()
            }
        }
        pinCard.addView(pinTextCol, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(10) })
        pinCard.addView(pinSwitch)
        leftCol.addView(pinCard)

        val connectBtn = styledButton("Connect Now", accentColor, Color.WHITE, primary = true) { connect() }
        connectBtn.layoutParams = LinearLayout.LayoutParams(-1, dp(52)).apply { topMargin = dp(4) }
        leftCol.addView(connectBtn)

        // RIGHT COLUMN: QR Pairing, Discovered Macs, Network/Hotspot
        val rightCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = LinearLayout.LayoutParams(0, -2, 1f)
        }

        // Card 1: Encrypted Wi-Fi Pairing
        rightCol.addView(sectionTitle("ENCRYPTED WI-FI PAIRING"))
        val pairCard = cardContainer()
        pairCard.addView(TextView(this).apply {
            text = "Open Pair Wi-Fi (QR) in SecondFrame on your Mac, then scan once to exchange the 256-bit AES-GCM key."
            textSize = 13f
            setTextColor(textSecondary)
            setPadding(0, 0, 0, dp(12))
        })
        val pairRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val qrBtn = styledButton("Scan QR Code", accentColor, Color.WHITE) { openQrScanner() }
        val pasteBtn = styledButton("Paste Code", Color.parseColor("#1E293B"), textPrimary) { pastePairingCode() }
        pairRow.addView(qrBtn, LinearLayout.LayoutParams(0, dp(42), 1f).apply { marginEnd = dp(8) })
        pairRow.addView(pasteBtn, LinearLayout.LayoutParams(0, dp(42), 1f))
        pairCard.addView(pairRow)
        rightCol.addView(pairCard)

        // Card 2: Discovered Macs + Manual Host
        rightCol.addView(sectionTitle("MACS ON THIS NETWORK"))
        val netCard = cardContainer()
        discoveredBox = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        emptyDiscovered = TextView(this).apply {
            text = "Searching for Macs running SecondFrame…"
            textSize = 12.5f
            setTextColor(textSecondary)
            setPadding(0, 0, 0, dp(10))
        }
        netCard.addView(emptyDiscovered)
        netCard.addView(discoveredBox)

        hostField = EditText(this).apply {
            hint = "Mac IP address (optional for Wi-Fi)"
            setHintTextColor(Color.parseColor("#64748B"))
            setTextColor(textPrimary)
            setText(prefs.getString("host", ""))
            textSize = 14f
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            background = roundedBg(Color.parseColor("#0C1326"), borderColor, 1, 10)
            setPadding(dp(14), dp(10), dp(14), dp(10))
            layoutParams = LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(4) }
        }
        netCard.addView(hostField)
        rightCol.addView(netCard)

        // Card 3: Direct Hotspot & Status
        rightCol.addView(sectionTitle("DIRECT HOTSPOT & STATUS"))
        val hsCard = cardContainer()
        val hsRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        hotspotBtn = styledButton("Start Direct Hotspot", Color.parseColor("#1E293B"), textPrimary) {
            if (Hotspot.isActive) { Hotspot.stop(); updateHotspotButton(); refreshInfo() }
            else startHotspot()
        }
        hsRow.addView(hotspotBtn, LinearLayout.LayoutParams(-1, dp(40)))
        hsCard.addView(hsRow)

        infoText = TextView(this).apply {
            textSize = 12f
            setTextColor(textSecondary)
            setPadding(0, dp(10), 0, 0)
            setTextIsSelectable(true)
        }
        hsCard.addView(infoText)
        rightCol.addView(hsCard)

        columns.addView(leftCol)
        columns.addView(rightCol)
        page.addView(columns)

        val hostWrapper = android.widget.FrameLayout(this).apply {
            setBackgroundColor(bgColor)
            addView(page)
        }
        setContentView(ScrollView(this).apply {
            setBackgroundColor(bgColor)
            isFillViewport = true
            addView(hostWrapper)
        })

        selectMode(selectedMode)
        refreshPairingBadge()
        updateHotspotButton()
        refreshInfo()
    }

    private fun sectionTitle(label: String) = TextView(this).apply {
        text = label
        textSize = 11f
        typeface = Typeface.DEFAULT_BOLD
        letterSpacing = 0.08f
        setTextColor(textSecondary)
        setPadding(dp(4), dp(4), 0, dp(8))
    }

    private fun cardContainer() = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        background = roundedBg(cardColor, borderColor, 1, 14)
        setPadding(dp(16), dp(14), dp(16), dp(14))
        layoutParams = LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(14) }
    }

    private fun styledButton(label: String, fill: Int, fg: Int, primary: Boolean = false, onClick: () -> Unit) =
        Button(this).apply {
            text = label
            isAllCaps = false
            textSize = if (primary) 15.5f else 13.5f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(fg)
            minimumHeight = 0; minHeight = 0
            setPadding(dp(16), dp(10), dp(16), dp(10))
            background = roundedBg(fill, if (primary) 0 else borderColor, if (primary) 0 else 1, 12)
            setOnClickListener { onClick() }
        }

    private fun selectMode(key: String) {
        selectedMode = key
        for ((k, card) in modeCards) {
            val active = k == key
            card.background = roundedBg(
                if (active) cardSelected else cardColor,
                if (active) accentColor else borderColor,
                if (active) 2 else 1,
                14
            )
        }
    }

    private fun updateHotspotButton() {
        hotspotBtn.text = if (Hotspot.isActive) "Stop Direct Hotspot" else "Start Direct Hotspot"
    }

    override fun onResume() {
        super.onResume()
        refreshPairingBadge()
        startDiscovery()
    }

    override fun onPause() {
        super.onPause()
        stopDiscovery()
    }

    private fun connect() {
        val raw = hostField.text.toString().trim()
        val (host, port) = if (raw.contains(":") && !raw.contains(",")) {
            raw.substringBefore(":") to (raw.substringAfter(":").toIntOrNull() ?: Proto.MAC_PORT)
        } else {
            raw to Proto.MAC_PORT
        }
        if (selectedMode == "wifi" && host.isEmpty()) {
            refreshInfo("Select a discovered Mac, scan the QR code, or enter the Mac's IP.")
            return
        }
        getPreferences(Context.MODE_PRIVATE).edit()
            .putString("mode", selectedMode).putString("host", raw).putBoolean("pinApp", pinApp).apply()
        startActivity(Intent(this, StreamActivity::class.java).apply {
            putExtra("mode", selectedMode)
            putExtra("host", if (selectedMode == "usb") "127.0.0.1" else host)
            putExtra("port", port)
            putExtra("pinApp", pinApp)
        })
    }

    // ---- QR Pairing

    @Suppress("DEPRECATION")
    private fun openQrScanner() {
        startActivityForResult(Intent(this, QrScannerActivity::class.java), 1001)
    }

    private fun pastePairingCode() {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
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
            refreshInfo("Invalid pairing code. Scan or copy the QR code from SecondFrame on your Mac.")
            return
        }
        PairingPrefs.save(this, parsed)
        if (parsed.hosts.isNotEmpty()) hostField.setText(parsed.hosts.joinToString(","))
        selectMode("wifi")
        refreshPairingBadge()
        refreshInfo("Paired with ${parsed.macName} (256-bit AES-GCM).")
        if (autoConnect) connect()
    }

    private fun refreshPairingBadge() {
        val p = PairingPrefs.load(this)
        if (p != null) {
            pairingBadge.text = "Encrypted · ${p.macName}"
            pairingBadge.setTextColor(greenColor)
            pairingBadge.background = roundedBg(Color.parseColor("#112A22"), greenColor, 1, 20)
        } else {
            pairingBadge.text = "Not Paired (Wi-Fi)"
            pairingBadge.setTextColor(amberColor)
            pairingBadge.background = roundedBg(Color.parseColor("#2A2011"), amberColor, 1, 20)
        }
    }

    // ---- Direct Hotspot

    private fun startHotspot() {
        val perm = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.NEARBY_WIFI_DEVICES else Manifest.permission.ACCESS_FINE_LOCATION
        if (checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(perm), 1)
            return
        }
        Hotspot.start(this, onStarted = { ssid, pass ->
            selectMode("hotspot")
            updateHotspotButton()
            refreshInfo("Hotspot active\nNetwork: $ssid  ·  Password: $pass\nJoin from Mac Wi-Fi, tap Connect Now, then click Hotspot in SecondFrame on Mac.")
        }, onError = { refreshInfo("Hotspot: $it") })
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) startHotspot()
        else refreshInfo("Permission is required to start the direct hotspot.")
    }

    private fun refreshInfo(extra: String? = null) {
        val ips = try {
            NetworkInterface.getNetworkInterfaces().toList().filter { it.isUp && !it.isLoopback }
                .flatMap { ni -> ni.inetAddresses.toList().filter { it.address.size == 4 }.map { "${ni.name}: ${it.hostAddress}" } }
        } catch (_: Exception) { emptyList() }
        val base = if (ips.isEmpty()) "Tablet offline" else "Tablet IPs: ${ips.joinToString(" · ")}"
        infoText.text = if (extra != null) "$extra\n\n$base" else base
    }

    // ---- Bonjour discovery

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
        discoveredBox.removeAllViews()
        emptyDiscovered.visibility = View.VISIBLE
    }

    private fun addDiscovered(name: String, addr: String, port: Int) {
        val target = "$addr:$port"
        for (i in 0 until discoveredBox.childCount) if ((discoveredBox.getChildAt(i).tag as? String) == target) return
        emptyDiscovered.visibility = View.GONE
        val btn = styledButton("$name  ($addr)", Color.parseColor("#18294A"), textPrimary) {
            hostField.setText(target)
            selectMode("wifi")
            connect()
        }.apply {
            tag = target
            layoutParams = LinearLayout.LayoutParams(-1, dp(42)).apply { bottomMargin = dp(8) }
        }
        discoveredBox.addView(btn)
        if (hostField.text.isEmpty()) hostField.setText(target)
    }
}
