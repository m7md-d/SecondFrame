package com.secondframe.client

import android.annotation.SuppressLint
import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.Gravity
import android.view.InputDevice
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.TextView
import org.json.JSONArray
import org.json.JSONObject
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min

/**
 * Full-screen receiver: shows the Mac's virtual display and sends touch / stylus input back.
 *
 * Modes:
 *  - usb:     connect to 127.0.0.1:38400 (requires `adb reverse tcp:38400 tcp:38400`)
 *  - wifi:    connect to host:port (from Bonjour discovery or typed in)
 *  - hotspot: listen on 38401; the Mac connects to us (tablet hosts the direct Wi-Fi link)
 */
class StreamActivity : Activity(), SurfaceHolder.Callback, Connection.Listener {
    private lateinit var surfaceView: SurfaceView
    private lateinit var stylusDot: StylusDotView
    private lateinit var overlay: TextView
    private lateinit var waitingCard: LinearLayout
    private lateinit var waitingTitle: TextView
    private lateinit var waitingDetail: TextView
    private lateinit var quickBar: LinearLayout
    private lateinit var menuPill: TextView
    private var decoder: VideoDecoder? = null
    @Volatile private var conn: Connection? = null
    @Volatile private var running = false
    @Volatile private var lastActivityMs = 0L
    private var serverSocket: ServerSocket? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var nsdManager: NsdManager? = null
    private var nsdRegListener: NsdManager.RegistrationListener? = null
    private var pendingCipher: SessionCipher? = null
    @Volatile private var authenticated = false

    private lateinit var mode: String
    private lateinit var host: String
    private var port = Proto.MAC_PORT
    private var pinApp = false
    @Volatile private var showStats = false
    @Volatile private var showFps = true
    @Volatile private var showLatency = true
    @Volatile private var showRtt = false
    @Volatile private var showBitrate = false
    @Volatile private var showResolution = false
    @Volatile private var receivedVideo = false

    private var panelW = 2560
    private var panelH = 1600
    private var refreshRate = 120f

    // stats
    private val frames = AtomicLong()
    private val bytes = AtomicLong()
    private val latencySumUs = AtomicLong()
    @Volatile private var clockOffsetUs = Long.MIN_VALUE   // mac - tablet
    @Volatile private var bestRttUs = Long.MAX_VALUE
    @Volatile private var lastRttUs = 0L
    @Volatile private var lastKeyframeRequest = 0L
    private var lastPenTime = 0L

    @SuppressLint("ClickableViewAccessibility")
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        mode = intent.getStringExtra("mode") ?: "usb"
        host = intent.getStringExtra("host") ?: "127.0.0.1"
        port = intent.getIntExtra("port", Proto.MAC_PORT)
        pinApp = intent.getBooleanExtra("pinApp", false)
        showStats = intent.getBooleanExtra("stats", false)

        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
        }
        pickDisplayMode()

        fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()
        fun rounded(fill: Int, stroke: Int = 0, radiusDp: Int = 14) = GradientDrawable().apply {
            setColor(fill)
            cornerRadius = dp(radiusDp).toFloat()
            if (stroke != 0) setStroke(dp(1), stroke)
        }

        surfaceView = SurfaceView(this)
        surfaceView.holder.addCallback(this)
        surfaceView.holder.setFixedSize(panelW, panelH)

        // Corner stats pill (hidden by default; controlled live from Mac)
        overlay = TextView(this).apply {
            setTextColor(Color.WHITE)
            background = rounded(0xAA0A0F1E.toInt(), 0x44FFFFFF, 8)
            textSize = 12f
            setPadding(dp(12), dp(6), dp(12), dp(6))
            visibility = View.GONE
        }

        // Centered waiting / reconnect card with fixed clean proportions
        waitingTitle = TextView(this).apply {
            text = "Connecting…"
            textSize = 19f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(-1, -2)
        }
        waitingDetail = TextView(this).apply {
            text = "Starting session…"
            textSize = 13.5f
            setTextColor(Color.parseColor("#94A3B8"))
            gravity = Gravity.CENTER
            setLineSpacing(dp(3).toFloat(), 1f)
            setPadding(0, dp(8), 0, dp(22))
            layoutParams = LinearLayout.LayoutParams(-1, -2)
        }
        val waitButtons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            layoutParams = LinearLayout.LayoutParams(-1, -2)
        }
        val backBtn = Button(this).apply {
            text = "← Back to Menu"
            isAllCaps = false
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            minimumHeight = 0; minHeight = 0
            background = rounded(Color.parseColor("#1E293B"), Color.parseColor("#334155"), 12)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setOnClickListener { exitToMenu() }
        }
        val retryBtn = Button(this).apply {
            text = "Retry"
            isAllCaps = false
            textSize = 14f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(Color.WHITE)
            minimumHeight = 0; minHeight = 0
            background = rounded(Color.parseColor("#22A7F2"), 0, 12)
            setPadding(dp(16), dp(12), dp(16), dp(12))
            setOnClickListener { conn?.close() }
        }
        waitButtons.addView(backBtn, LinearLayout.LayoutParams(0, dp(46), 1.2f).apply { marginEnd = dp(10) })
        waitButtons.addView(retryBtn, LinearLayout.LayoutParams(0, dp(46), 0.8f))

        waitingCard = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            background = rounded(Color.parseColor("#F2131B31"), Color.parseColor("#2A3B63"), 20)
            setPadding(dp(28), dp(26), dp(28), dp(24))
            elevation = dp(8).toFloat()
            addView(ProgressBar(this@StreamActivity).apply {
                layoutParams = LinearLayout.LayoutParams(dp(36), dp(36)).apply { bottomMargin = dp(14) }
            })
            addView(waitingTitle)
            addView(waitingDetail)
            addView(waitButtons)
        }

        // Subtle floating corner menu pill during active streaming
        menuPill = TextView(this).apply {
            text = "⋯"
            textSize = 16f
            typeface = Typeface.DEFAULT_BOLD
            setTextColor(0x99FFFFFF.toInt())
            background = rounded(0x550A0F1E.toInt(), 0x33FFFFFF, 16)
            setPadding(dp(12), dp(4), dp(12), dp(4))
            visibility = View.GONE
            setOnClickListener { showQuickBar() }
        }

        // Floating quick-control bar (auto-hides after 4 seconds)
        quickBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            background = rounded(0xDD131B31.toInt(), Color.parseColor("#2A3B63"), 14)
            setPadding(dp(10), dp(8), dp(10), dp(8))
            visibility = View.GONE
            addView(Button(this@StreamActivity).apply {
                text = "← Menu"
                isAllCaps = false
                textSize = 13f
                setTextColor(Color.WHITE)
                background = rounded(Color.parseColor("#1E293B"), 0, 8)
                setPadding(dp(12), dp(4), dp(12), dp(4))
                setOnClickListener { exitToMenu() }
            }, LinearLayout.LayoutParams(-2, dp(34)).apply { marginEnd = dp(8) })
            addView(Button(this@StreamActivity).apply {
                text = "Reconnect"
                isAllCaps = false
                textSize = 13f
                setTextColor(Color.WHITE)
                background = rounded(Color.parseColor("#22A7F2"), 0, 8)
                setPadding(dp(12), dp(4), dp(12), dp(4))
                setOnClickListener { quickBar.visibility = View.GONE; conn?.close() }
            }, LinearLayout.LayoutParams(-2, dp(34)))
        }

        stylusDot = StylusDotView(this)
        val root = FrameLayout(this)
        root.setBackgroundColor(Color.parseColor("#0A0F1E"))
        root.addView(surfaceView, FrameLayout.LayoutParams(-1, -1))
        root.addView(stylusDot, FrameLayout.LayoutParams(-1, -1))
        root.addView(overlay, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.START).apply {
            topMargin = dp(12); leftMargin = dp(12)
        })
        root.addView(menuPill, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END).apply {
            topMargin = dp(12); rightMargin = dp(12)
        })
        root.addView(quickBar, FrameLayout.LayoutParams(-2, -2, Gravity.TOP or Gravity.END).apply {
            topMargin = dp(12); rightMargin = dp(12)
        })
        val cardW = min(dp(420), (resources.displayMetrics.widthPixels * 0.85f).toInt())
        root.addView(waitingCard, FrameLayout.LayoutParams(cardW, -2, Gravity.CENTER))
        setContentView(root)

        surfaceView.setOnTouchListener { v, ev -> onPointer(v, ev); true }
        surfaceView.setOnHoverListener { v, ev -> onPointer(v, ev); true }
        surfaceView.setOnGenericMotionListener { v, ev ->
            if (ev.isFromSource(InputDevice.SOURCE_CLASS_POINTER)) { onPointer(v, ev); true } else false
        }

        if (mode != "usb") {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            wifiLock = wm.createWifiLock(WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "SecondFrame").apply { acquire() }
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemBars()
    }

    private fun hideSystemBars() {
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
    }

    /** Highest resolution, highest refresh rate mode supported by the display. */
    private fun pickDisplayMode() {
        val d = display ?: return
        val best = d.supportedModes.maxWith(compareBy({ it.physicalWidth * it.physicalHeight }, { it.refreshRate }))
        window.attributes = window.attributes.apply { preferredDisplayModeId = best.modeId }
        panelW = max(best.physicalWidth, best.physicalHeight)
        panelH = min(best.physicalWidth, best.physicalHeight)
        refreshRate = best.refreshRate
        Log.i(TAG, "display mode ${panelW}x$panelH @$refreshRate")
    }

    // ---- Surface lifecycle

    private fun isPinned(): Boolean {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        return am.lockTaskModeState != ActivityManager.LOCK_TASK_MODE_NONE
    }

    private fun startPinIfRequested() {
        if (pinApp && !isPinned()) {
            try { startLockTask() } catch (e: Exception) { Log.w(TAG, "startLockTask: $e") }
        }
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        holder.surface.setFrameRate(refreshRate, Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE,
            Surface.CHANGE_FRAME_RATE_ALWAYS)
        decoder = VideoDecoder(holder.surface) { pts -> onRendered(pts) }
        running = true
        Thread({ connectLoop() }, "sf-connect").start()
        Thread({ pingLoop() }, "sf-ping").start()
        overlay.postDelayed(statsTick, 1000)
        startPinIfRequested()
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

    private val hideQuickBar = Runnable { quickBar.visibility = View.GONE }

    private fun showQuickBar() {
        quickBar.visibility = View.VISIBLE
        quickBar.removeCallbacks(hideQuickBar)
        quickBar.postDelayed(hideQuickBar, 4000)
    }

    private fun exitToMenu() {
        if (isPinned()) return
        running = false
        conn?.close()
        startActivity(Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        })
        finish()
    }

    @Suppress("DEPRECATION")
    override fun onBackPressed() {
        if (isPinned()) return
        if (receivedVideo && conn != null && quickBar.visibility != View.VISIBLE) {
            showQuickBar()
        } else {
            exitToMenu()
        }
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        running = false
        overlay.removeCallbacks(statsTick)
        quickBar.removeCallbacks(hideQuickBar)
        unregisterTabletService()
        conn?.close()
        try { serverSocket?.close() } catch (_: Exception) {}
        serverSocket = null
        decoder?.release()
        decoder = null
    }

    override fun onDestroy() {
        super.onDestroy()
        wifiLock?.release()
    }

    // ---- Networking

    private fun connectLoop() {
        Log.i(TAG, "connectLoop start: mode=$mode host=$host port=$port")
        while (running) {
            try {
                val targetPort = port
                val s = if (mode == "hotspot") {
                    acceptOne()
                } else {
                    val candidates = host.split(",").map { it.trim() }.filter { it.isNotEmpty() }
                    connectAny(candidates.ifEmpty { listOf("127.0.0.1") }, targetPort)
                }
                Log.i(TAG, "connected to ${s.inetAddress.hostAddress}:$targetPort")
                receivedVideo = false
                pendingCipher = null
                authenticated = (mode == "usb")
                val connectedAt = SystemClock.uptimeMillis()
                lastActivityMs = connectedAt
                status(if (authenticated) "Connected — waiting for video…" else "Connected — authenticating…")
                val c = Connection(s, this)
                conn = c
                c.start()
                if (authenticated) {
                    c.send(Proto.HELLO, hello().toString().toByteArray())
                }
                synchronized(this) { while (running && conn === c) (this as Object).wait(500) }
                // Avoid spinning in a tight reconnect loop if the Mac closed the session immediately.
                if (running && SystemClock.uptimeMillis() - connectedAt < 1500) {
                    SystemClock.sleep(1000)
                }
            } catch (e: Exception) {
                if (!running) break
                Log.w(TAG, "connectLoop failed: $e")
                status(when (mode) {
                    "usb" -> "Waiting for Mac over USB…\nRun on the Mac: adb reverse tcp:38400 tcp:38400\n($e)"
                    "hotspot" -> "Waiting for the Mac to connect (port ${Proto.TABLET_PORT})…"
                    else -> "Cannot reach $host:$port — retrying…"
                }, force = true)
                SystemClock.sleep(1000)
            }
        }
    }

    private fun connectAny(hosts: List<String>, targetPort: Int): Socket {
        var lastErr: Exception? = null
        for (h in hosts) {
            try {
                return Socket().apply { connect(InetSocketAddress(h, targetPort), 1800) }
            } catch (e: Exception) {
                lastErr = e
            }
        }
        throw lastErr ?: java.io.IOException("No reachable host")
    }

    private fun acceptOne(): Socket {
        val ss = serverSocket ?: ServerSocket().apply {
            reuseAddress = true
            bind(InetSocketAddress(Proto.TABLET_PORT))
            serverSocket = this
            registerTabletService(Proto.TABLET_PORT)
        }
        status("Waiting for the Mac to connect (port ${Proto.TABLET_PORT})…", force = true)
        return ss.accept()
    }

    private fun registerTabletService(listenPort: Int) {
        try {
            val m = getSystemService(Context.NSD_SERVICE) as NsdManager
            nsdManager = m
            val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
            val info = NsdServiceInfo().apply {
                serviceName = name
                serviceType = Proto.TABLET_SERVICE_TYPE
                port = listenPort
            }
            val l = object : NsdManager.RegistrationListener {
                override fun onServiceRegistered(si: NsdServiceInfo) { Log.i(TAG, "NSD registered: ${si.serviceName}") }
                override fun onRegistrationFailed(si: NsdServiceInfo, err: Int) {}
                override fun onServiceUnregistered(si: NsdServiceInfo) {}
                override fun onUnregistrationFailed(si: NsdServiceInfo, err: Int) {}
            }
            nsdRegListener = l
            m.registerService(info, NsdManager.PROTOCOL_DNS_SD, l)
        } catch (_: Exception) {}
    }

    private fun unregisterTabletService() {
        nsdRegListener?.let { try { nsdManager?.unregisterService(it) } catch (_: Exception) {} }
        nsdRegListener = null
    }

    private fun hello(): JSONObject {
        val dm = resources.displayMetrics
        val name = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL
        return JSONObject().apply {
            put("version", 1)
            put("name", name)
            put("deviceId", Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID))
            put("width", panelW)
            put("height", panelH)
            put("refreshRate", refreshRate.toDouble())
            put("xdpi", dm.xdpi.toDouble())
            put("ydpi", dm.ydpi.toDouble())
            put("codecs", JSONArray(VideoDecoder.supportedCodecs()))
            put("transport", if (mode == "usb") "usb" else "wifi")
        }
    }

    override fun onMessage(type: Int, buf: ByteArray, len: Int) {
        when (type) {
            Proto.AUTH_CHALLENGE -> {
                val psk = PairingPrefs.load(this)?.keyBytes()
                if (psk == null || len != 16) {
                    status("Wi-Fi not paired — go back and scan the Mac's QR code.", force = true)
                    conn?.close()
                    return
                }
                val serverNonce = buf.copyOfRange(0, 16)
                val clientNonce = SessionCipher.randomBytes(16)
                val tag = SessionCipher.computeAuthTag(psk, serverNonce, clientNonce)
                pendingCipher = SessionCipher(psk, serverNonce, clientNonce)
                val resp = ByteArray(48)
                System.arraycopy(clientNonce, 0, resp, 0, 16)
                System.arraycopy(tag, 0, resp, 16, 32)
                conn?.send(Proto.AUTH_RESPONSE, resp)
            }
            Proto.AUTH_OK -> {
                val cipher = pendingCipher ?: return
                conn?.enableEncryption(cipher)
                authenticated = true
                Log.i(TAG, "Wi-Fi AES-256-GCM session active")
                status("Encrypted Wi-Fi connected — waiting for video…")
                conn?.send(Proto.HELLO, hello().toString().toByteArray())
            }
            Proto.CONFIGURE -> {
                val j = JSONObject(String(buf, 0, len))
                Log.i(TAG, "configure $j")
                decoder?.configure(j.getString("codec"), j.getInt("width"), j.getInt("height"), j.getInt("fps"))
                status("${j.getString("codec").uppercase()} ${j.getInt("width")}x${j.getInt("height")} @${j.getInt("fps")}")
            }
            Proto.OVERLAY_CONFIG -> {
                val j = JSONObject(String(buf, 0, len))
                showStats = j.optBoolean("enabled", false)
                showFps = j.optBoolean("showFps", true)
                showLatency = j.optBoolean("showLatency", true)
                showRtt = j.optBoolean("showRtt", false)
                showBitrate = j.optBoolean("showBitrate", false)
                showResolution = j.optBoolean("showResolution", false)
                runOnUiThread { applyOverlayVisibility() }
            }
            Proto.VIDEO -> {
                lastActivityMs = SystemClock.uptimeMillis()
                if (!receivedVideo) {
                    receivedVideo = true
                    runOnUiThread { applyOverlayVisibility() }
                }
                val bb = ByteBuffer.wrap(buf, 0, len)
                val flags = bb.get().toInt()
                val pts = bb.long
                bytes.addAndGet(len.toLong())
                val ok = decoder?.feed(flags, pts, buf, 9, len - 9) ?: false
                if (!ok) requestKeyframe()
            }
            Proto.PONG -> {
                lastActivityMs = SystemClock.uptimeMillis()
                val bb = ByteBuffer.wrap(buf, 0, len)
                val t0 = bb.long
                val mac = bb.long
                val t3 = nowUs()
                val rtt = t3 - t0
                lastRttUs = rtt
                // Keep the offset from the lowest-RTT sample (most accurate), slowly forgetting it.
                if (rtt <= bestRttUs) { bestRttUs = rtt; clockOffsetUs = mac - (t0 + t3) / 2 }
                else bestRttUs += 50
            }
        }
    }

    override fun onClosed(error: Throwable?) {
        synchronized(this) {
            conn = null
            (this as Object).notifyAll()
        }
        if (running) status("Disconnected — reconnecting…", force = true)
    }

    private fun requestKeyframe() {
        val now = SystemClock.uptimeMillis()
        if (now - lastKeyframeRequest > 250) {
            lastKeyframeRequest = now
            conn?.send(Proto.REQUEST_KEYFRAME)
        }
    }

    private fun pingLoop() {
        while (running) {
            val c = conn
            if (c != null && authenticated) {
                val idleMs = SystemClock.uptimeMillis() - lastActivityMs
                if (idleMs > 4500) {
                    Log.w(TAG, "Heartbeat timeout (${idleMs}ms) — reconnecting")
                    c.close()
                } else {
                    c.send(Proto.PING, Proto.u64(nowUs()))
                }
            }
            SystemClock.sleep(500)
        }
    }

    private fun nowUs() = SystemClock.elapsedRealtimeNanos() / 1000

    private fun onRendered(ptsUs: Long) {
        frames.incrementAndGet()
        val off = clockOffsetUs
        if (off != Long.MIN_VALUE) latencySumUs.addAndGet(nowUs() + off - ptsUs)
    }

    // ---- Input

    private fun onPointer(v: View, ev: MotionEvent) {
        val c = conn ?: return
        val action = ev.actionMasked
        if (action == MotionEvent.ACTION_DOWN) v.requestUnbufferedDispatch(ev)
        val isPen = (0 until ev.pointerCount).any {
            val t = ev.getToolType(it)
            t == MotionEvent.TOOL_TYPE_STYLUS || t == MotionEvent.TOOL_TYPE_ERASER
        }
        if (isPen) {
            lastPenTime = SystemClock.uptimeMillis()
            val idx = ev.actionIndex.coerceIn(0, ev.pointerCount - 1)
            val isEraser = ev.getToolType(idx) == MotionEvent.TOOL_TYPE_ERASER
            when (action) {
                MotionEvent.ACTION_HOVER_ENTER, MotionEvent.ACTION_HOVER_MOVE ->
                    stylusDot.show(ev.getX(idx), ev.getY(idx), touching = false, eraser = isEraser)
                MotionEvent.ACTION_DOWN, MotionEvent.ACTION_MOVE ->
                    stylusDot.show(ev.getX(idx), ev.getY(idx), touching = true, eraser = isEraser)
                MotionEvent.ACTION_UP ->
                    stylusDot.show(ev.getX(idx), ev.getY(idx), touching = false, eraser = isEraser, autoHideMs = 220L)
                MotionEvent.ACTION_HOVER_EXIT, MotionEvent.ACTION_CANCEL ->
                    stylusDot.hide()
            }
        } else if (action == MotionEvent.ACTION_DOWN) {
            stylusDot.hide()
        }
        val w = v.width.toFloat()
        val h = v.height.toFloat()
        // Send intermediate (batched) samples too: smoother pen strokes at the 240 Hz+ digitizer rate.
        if (action == MotionEvent.ACTION_MOVE || action == MotionEvent.ACTION_HOVER_MOVE) {
            for (i in 0 until ev.historySize) c.send(Proto.INPUT, Proto.encodeInput(ev, action, w, h, i))
        }
        c.send(Proto.INPUT, Proto.encodeInput(ev, action, w, h))
    }

    // ---- Status / stats overlay

    private var lastStatus = ""
    private fun status(text: String, force: Boolean = false) {
        if (!force && text == lastStatus) return
        lastStatus = text
        runOnUiThread {
            if (!receivedVideo || conn == null) {
                waitingCard.visibility = View.VISIBLE
                menuPill.visibility = View.GONE
                overlay.visibility = View.GONE
                waitingTitle.text = if (conn == null) "Waiting for Mac" else "Connecting…"
                waitingDetail.text = text
            } else {
                applyOverlayVisibility()
            }
        }
    }

    private fun applyOverlayVisibility() {
        if (conn == null || !receivedVideo) {
            waitingCard.visibility = View.VISIBLE
            menuPill.visibility = View.GONE
            overlay.visibility = View.GONE
            return
        }
        waitingCard.visibility = View.GONE
        menuPill.visibility = View.GONE
        val anyMetric = showFps || showLatency || showRtt || showBitrate || showResolution
        overlay.visibility = if (showStats && anyMetric) View.VISIBLE else View.GONE
    }

    private val statsTick = object : Runnable {
        override fun run() {
            val f = frames.getAndSet(0)
            val b = bytes.getAndSet(0)
            val lat = latencySumUs.getAndSet(0)
            if (conn != null && receivedVideo && showStats) {
                val parts = mutableListOf<String>()
                if (showResolution && lastStatus.isNotEmpty()) parts += lastStatus
                if (showFps) parts += "$f fps"
                if (showBitrate) parts += "%.1f Mbps".format(b * 8 / 1e6)
                if (showLatency) {
                    val latMs = if (f > 0 && clockOffsetUs != Long.MIN_VALUE) "%.1f ms".format(lat / f / 1000.0) else "–"
                    parts += "lat $latMs"
                }
                if (showRtt) parts += "RTT %.1f ms".format(lastRttUs / 1000.0)
                if (parts.isNotEmpty()) {
                    overlay.visibility = View.VISIBLE
                    overlay.text = parts.joinToString(" · ")
                } else {
                    overlay.visibility = View.GONE
                }
            }
            if (running) overlay.postDelayed(this, 1000)
        }
    }

    /** Zero-latency 120Hz dot pointer drawn directly under the stylus tip instead of the macOS arrow cursor. */
    private inner class StylusDotView(ctx: Context) : View(ctx) {
        private var dotX = -1f
        private var dotY = -1f
        private var active = false
        private var touching = false
        private var eraser = false
        private val hideRunnable = Runnable { hide() }

        private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.FILL }
        private val outerStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = 0x88000000.toInt()
            strokeWidth = dp(1.5f)
        }
        private val innerStrokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = 0xEEFFFFFF.toInt()
            strokeWidth = dp(1.5f)
        }

        private fun dp(v: Float): Float = v * resources.displayMetrics.density

        init {
            isClickable = false
            isFocusable = false
        }

        fun show(x: Float, y: Float, touching: Boolean, eraser: Boolean, autoHideMs: Long = 0L) {
            removeCallbacks(hideRunnable)
            dotX = x
            dotY = y
            this.touching = touching
            this.eraser = eraser
            active = true
            invalidate()
            if (autoHideMs > 0L) postDelayed(hideRunnable, autoHideMs)
        }

        fun hide() {
            removeCallbacks(hideRunnable)
            if (!active) return
            active = false
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            if (!active) return
            if (touching) {
                val r = dp(3.5f)
                fillPaint.color = if (eraser) 0xDDF472B6.toInt() else 0xEEFFFFFF.toInt()
                canvas.drawCircle(dotX, dotY, r, fillPaint)
                canvas.drawCircle(dotX, dotY, r, outerStrokePaint)
            } else {
                val r = dp(5.5f)
                fillPaint.color = if (eraser) 0x44F472B6 else 0x44FFFFFF
                canvas.drawCircle(dotX, dotY, r, fillPaint)
                canvas.drawCircle(dotX, dotY, r + dp(0.8f), outerStrokePaint)
                canvas.drawCircle(dotX, dotY, r, innerStrokePaint)
            }
        }
    }

    companion object { const val TAG = "SecondFrame" }
}
