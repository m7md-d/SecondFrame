import CoreMedia
import CoreVideo
import Foundation

struct Options {
    var port: UInt16 = 38400
    var tabletPort: UInt16 = 38401
    var bitrateUSB = 150_000_000
    var bitrateWiFi = 60_000_000
    var bitrateOverride: Int?
    var codec: VideoEncoder.Codec = .hevc
    var fpsOverride: Int?
    var looksLike: CGSize?
    var touchDrag: InputInjector.OneFingerDrag = .mouse
    var hidDigitizer = false
    var connectHost: String?

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var it = args.dropFirst().makeIterator()
        while let a = it.next() {
            switch a {
            case "--port": o.port = UInt16(it.next() ?? "") ?? o.port
            case "--bitrate": o.bitrateOverride = (Int(it.next() ?? "") ?? 0) * 1_000_000
            case "--codec": o.codec = VideoEncoder.Codec(rawValue: it.next() ?? "") ?? .hevc
            case "--fps": o.fpsOverride = Int(it.next() ?? "")
            case "--looks-like":
                let parts = (it.next() ?? "").split(separator: "x").compactMap { Double($0) }
                if parts.count == 2 { o.looksLike = CGSize(width: parts[0], height: parts[1]) }
            case "--touch-drag": o.touchDrag = InputInjector.OneFingerDrag(rawValue: it.next() ?? "") ?? .mouse
            case "--hid-digitizer": o.hidDigitizer = true
            case "--connect": o.connectHost = it.next()
            case "-h", "--help":
                print("""
                SecondFrame — use an Android tablet as a real extended display.
                  --port N              listen port (default 38400; use `adb reverse tcp:38400 tcp:38400` for USB)
                  --connect HOST|gateway connect out to a tablet that hosts the hotspot (port 38401)
                  --bitrate MBPS        override bitrate (default 150 USB / 60 Wi-Fi)
                  --codec hevc|avc      video codec (default hevc)
                  --fps N               override frame rate (default: tablet refresh rate)
                  --looks-like WxH      HiDPI "looks like" size in points (default: native/2, pixel-perfect)
                  --touch-drag mouse|scroll   what a one-finger drag does (default mouse)
                  --hid-digitizer       experimental: expose touch/pen as a virtual HID digitizer
                """)
                exit(0)
            default: Log.info("Unknown option \(a)")
            }
        }
        return o
    }
}

/// Keeps the virtual display alive across short disconnects (e.g. replugging USB),
/// so macOS doesn't shuffle windows back to the main screen.
final class DisplayManager {
    private var display: VirtualDisplay?
    private var key = ""
    private var releaseWork: DispatchWorkItem?

    /// Must be called on the main thread.
    func acquire(for hello: Hello, displayName: String? = nil, options: Options) -> VirtualDisplay? {
        releaseWork?.cancel()
        let effectiveName = (displayName?.isEmpty == false) ? displayName! : hello.name
        let fps = options.fpsOverride ?? Int(hello.refreshRate.rounded())
        let looksKey = options.looksLike.map { "\(Int($0.width))x\(Int($0.height))" } ?? "auto"
        let k = "\(hello.deviceId ?? hello.name)|\(effectiveName)|\(hello.width)x\(hello.height)@\(fps)|\(looksKey)"
        if let d = display, k == key { return d }
        display = nil
        let serial = UInt32(truncatingIfNeeded: abs((hello.deviceId ?? hello.name).hashValue)) | 1
        display = VirtualDisplay(name: effectiveName, serial: serial % 0xFFFFFF, pixelWidth: hello.width, pixelHeight: hello.height,
                                 refreshRate: Double(fps),
                                 xdpi: hello.xdpi, ydpi: hello.ydpi, looksLike: options.looksLike)
        key = k
        return display
    }

    func release(after seconds: Double = 20) {
        let w = DispatchWorkItem { [weak self] in
            guard let self else { return }
            Log.info("Removing virtual display")
            self.display = nil
        }
        releaseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: w)
    }
}

/// One tablet session: virtual display + capture + encode + input.
final class Session {
    let conn: FramedConnection
    let options: Options
    let displays: DisplayManager
    let injector: InputInjector
    var onEnd: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onPermissionNeeded: (() -> Void)?
    var onDisplayReady: ((_ displayUUID: String?) -> Void)?
    var onConnected: ((_ displayName: String, _ deviceId: String?, _ transport: String, _ resolution: String) -> Void)?
    var onStats: ((_ fps: Int, _ mbps: Double, _ dropped: Int) -> Void)?
    var resolveDevice: ((Hello) -> (displayName: String, options: Options, drag: InputInjector.OneFingerDrag, overlay: OverlayConfig))?

    func sendOverlayConfig(_ overlay: OverlayConfig) {
        if let data = try? JSONEncoder().encode(overlay) {
            conn.send(.overlayConfig, data)
        }
    }

    private var capturer: ScreenCapturer?
    private var encoder: VideoEncoder?
    private var display: VirtualDisplay?
    private let frameQueue = DispatchQueue(label: "sf.frames", qos: .userInteractive)
    private var lastFrame: CVPixelBuffer?
    private var lastFrameTime = Date.distantPast
    private var refined = true
    private var refineTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var maxPending = 512 * 1024
    private var ended = false

    // auth (required for non-USB wireless links)
    private var authenticated = false
    private var serverNonce = Data()

    // adaptive bitrate (wireless only, when no manual bitrate override)
    private var adaptiveEnabled = false
    private var currentBitrate = 60_000_000
    private var minBitrate = 10_000_000
    private var maxBitrate = 90_000_000
    private var cleanSeconds = 0

    // stats
    private var sentFrames = 0, droppedFrames = 0, sentBytes = 0

    init(conn: FramedConnection, options: Options, displays: DisplayManager, injector: InputInjector) {
        self.conn = conn
        self.options = options
        self.displays = displays
        self.injector = injector
    }

    func start() {
        conn.onMessage = { [weak self] t, d in self?.handle(t, d) }
        conn.onClose = { [weak self] in self?.end() }
        if conn.isLoopback {
            authenticated = true
            conn.start()
        } else {
            authenticated = false
            serverNonce = SessionCipher.randomBytes(16)
            conn.start()
            conn.send(.authChallenge, serverNonce)
            Log.info("Wi-Fi auth challenge sent to \(conn.description)")
        }
    }

    private func handle(_ type: MessageType, _ data: Data) {
        if !authenticated {
            guard type == .authResponse, data.count == 48 else {
                Log.info("Rejected unauthenticated Wi-Fi message (\(type)) from \(conn.description)")
                onStatus?("Wi-Fi pairing required — scan QR code")
                conn.close()
                return
            }
            let clientNonce = Data(data.prefix(16))
            let receivedTag = Data(data.suffix(32))
            let psk = PairingStore.loadOrCreateKey()
            let expectedTag = SessionCipher.computeAuthTag(psk: psk, serverNonce: serverNonce, clientNonce: clientNonce)
            guard receivedTag == expectedTag else {
                Log.info("Wi-Fi authentication failed (wrong pairing key) from \(conn.description)")
                onStatus?("Wrong Wi-Fi pairing key — rescan QR code")
                conn.close()
                return
            }
            conn.send(.authOk)
            conn.enableEncryption(SessionCipher(psk: psk, serverNonce: serverNonce, clientNonce: clientNonce))
            authenticated = true
            Log.info("Wi-Fi AES-256-GCM encrypted session authenticated for \(conn.description)")
            return
        }

        switch type {
        case .hello:
            do {
                let hello = try JSONDecoder().decode(Hello.self, from: data)
                DispatchQueue.main.async { self.begin(hello) }
            } catch {
                Log.info("Bad hello: \(error)"); conn.close()
            }
        case .requestKeyframe:
            encoder?.requestKeyframe()
        case .input:
            if let ev = InputEvent.decode(data) { injector.handle(ev) }
        case .ping:
            var r = ByteReader(data)
            guard let t = r.u64() else { return }
            var p = Data(); p.appendBE(t); p.appendBE(hostMicros())
            conn.send(.pong, p)
        default: break
        }
    }

    private func begin(_ hello: Hello) {
        Log.info("Tablet: \(hello.name) \(hello.width)x\(hello.height) @\(hello.refreshRate)Hz codecs=\(hello.codecs) via \(hello.transport ?? "?")")
        let resolved = resolveDevice?(hello)
        let effectiveName = resolved?.displayName ?? hello.name
        let effectiveOptions = resolved?.options ?? options
        if let drag = resolved?.drag { injector.oneFingerDrag = drag }

        guard let display = displays.acquire(for: hello, displayName: effectiveName, options: effectiveOptions) else {
            onStatus?("Failed to create virtual display"); conn.close(); return
        }
        self.display = display

        // Bounds become valid shortly after creation; refresh them periodically.
        injector.displayBounds = display.bounds
        onDisplayReady?(display.displayUUID)

        let fps = effectiveOptions.fpsOverride ?? Int(hello.refreshRate.rounded())
        let usb = conn.isLoopback || hello.transport == "usb"
        let bitrate = effectiveOptions.bitrateOverride ?? (usb ? effectiveOptions.bitrateUSB : effectiveOptions.bitrateWiFi)
        adaptiveEnabled = !usb && effectiveOptions.bitrateOverride == nil
        currentBitrate = bitrate
        cleanSeconds = 0
        let codec: VideoEncoder.Codec = hello.codecs.contains(effectiveOptions.codec.rawValue) ? effectiveOptions.codec : .avc
        maxPending = max(512 * 1024, bitrate / 8 / 20) // ~50 ms of video in flight

        do {
            let enc = try VideoEncoder(config: .init(width: hello.width, height: hello.height, fps: fps, bitrate: bitrate, codec: codec))
            enc.onPacket = { [weak self] pkt in self?.send(pkt) }
            encoder = enc
        } catch {
            Log.info("Encoder error: \(error.localizedDescription)"); conn.close(); return
        }

        let cfg = Configure(codec: codec.rawValue, width: hello.width, height: hello.height, fps: fps, bitrate: bitrate)
        conn.send(.configure, try! JSONEncoder().encode(cfg))
        sendOverlayConfig(resolved?.overlay ?? OverlayConfig())

        let cap = ScreenCapturer()
        cap.onFrame = { [weak self] pb, pts in self?.frame(pb, pts) }
        cap.onStop = { [weak self] _ in self?.conn.close() }
        capturer = cap
        injector.onPenCursorVisibility = { [weak cap] show in cap?.setShowsCursor(show) }
        let displayID = display.displayID
        let transportLabel = usb ? "USB" : "Wi-Fi"
        let resLabel = "\(hello.width)×\(hello.height) @\(fps)Hz"
        Task {
            do {
                try await cap.start(displayID: displayID, width: hello.width, height: hello.height, fps: fps)
                DispatchQueue.main.async {
                    self.injector.displayBounds = display.bounds
                    self.onConnected?(effectiveName, hello.deviceId, transportLabel, resLabel)
                }
                self.onStatus?("Connected: \(effectiveName) (\(transportLabel))")
            } catch {
                Log.info("Capture error: \(error.localizedDescription) — grant Screen Recording permission")
                self.onStatus?("Screen Recording permission needed")
                DispatchQueue.main.async { self.onPermissionNeeded?() }
                self.conn.close()
            }
        }
        startTimers()
    }

    private func frame(_ pb: CVPixelBuffer, _ pts: CMTime) {
        frameQueue.async {
            self.lastFrame = pb
            self.lastFrameTime = Date()
            // Back-pressure: if the link is congested, skip encoding (never drop encoded frames).
            if self.conn.pendingBytes > self.maxPending {
                self.droppedFrames += 1
                self.refined = false
                return
            }
            self.refined = false
            self.encoder?.encode(pb, pts: pts)
        }
    }

    private func send(_ pkt: EncodedPacket) {
        var p = Data(capacity: pkt.data.count + 9)
        p.append(pkt.flags)
        p.appendBE(pkt.ptsMicros)
        p.append(pkt.data)
        conn.send(.video, p)
        if pkt.flags & VideoFlags.config == 0 { sentFrames += 1 }
        sentBytes += p.count
    }

    private func startTimers() {
        // When the screen goes still, re-encode the last frame once so it converges to full quality.
        let r = DispatchSource.makeTimerSource(queue: frameQueue)
        r.schedule(deadline: .now() + 0.1, repeating: 0.05)
        r.setEventHandler { [weak self] in
            guard let self, !self.refined, let pb = self.lastFrame,
                  Date().timeIntervalSince(self.lastFrameTime) > 0.12,
                  self.conn.pendingBytes < self.maxPending else { return }
            self.refined = true
            self.encoder?.encode(pb, pts: CMClockGetTime(CMClockGetHostTimeClock()))
        }
        r.resume()
        refineTimer = r

        let s = DispatchSource.makeTimerSource(queue: frameQueue)
        s.schedule(deadline: .now() + 1, repeating: 1)
        s.setEventHandler { [weak self] in
            guard let self else { return }
            let fps = self.sentFrames
            let mbps = Double(self.sentBytes) * 8 / 1_000_000
            let dropped = self.droppedFrames
            if fps > 0 || dropped > 0 {
                Log.info(String(format: "stream: %d fps, %.1f Mbps, dropped %d", fps, mbps, dropped))
            }
            self.sentFrames = 0; self.droppedFrames = 0; self.sentBytes = 0

            // Adaptive bitrate for wireless links
            if self.adaptiveEnabled {
                let congested = dropped > 0 || self.conn.pendingBytes > self.maxPending / 2
                if congested {
                    self.cleanSeconds = 0
                    let next = max(self.minBitrate, Int(Double(self.currentBitrate) * 0.75))
                    if next != self.currentBitrate {
                        self.currentBitrate = next
                        self.maxPending = max(384 * 1024, next / 8 / 16)
                        self.encoder?.updateBitrate(next)
                        Log.info("adaptive bitrate -> \(next / 1_000_000) Mbps (congestion)")
                    }
                } else if fps >= 15 && self.conn.pendingBytes < self.maxPending / 6 {
                    self.cleanSeconds += 1
                    if self.cleanSeconds >= 3 {
                        self.cleanSeconds = 0
                        let next = min(self.maxBitrate, Int(Double(self.currentBitrate) * 1.15))
                        if next != self.currentBitrate {
                            self.currentBitrate = next
                            self.maxPending = max(384 * 1024, next / 8 / 16)
                            self.encoder?.updateBitrate(next)
                            Log.info("adaptive bitrate -> \(next / 1_000_000) Mbps")
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                self.onStats?(fps, mbps, dropped)
                if let d = self.display { self.injector.displayBounds = d.bounds }
            }
        }
        s.resume()
        statsTimer = s
    }

    func end() {
        frameQueue.async {
            guard !self.ended else { return }
            self.ended = true
            self.refineTimer?.cancel(); self.statsTimer?.cancel()
            self.injector.onPenCursorVisibility = nil
            self.capturer?.stop(); self.capturer = nil
            self.encoder?.invalidate(); self.encoder = nil
            self.lastFrame = nil
            Log.info("Session ended")
            DispatchQueue.main.async {
                self.displays.release()
                self.onEnd?()
            }
        }
    }
}
