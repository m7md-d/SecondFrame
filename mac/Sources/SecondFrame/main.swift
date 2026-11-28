import AppKit
import Foundation
import ScreenCaptureKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let options = Options.parse(CommandLine.arguments)
    let state = AppState()
    let server = Server()
    let displays = DisplayManager()
    let injector = InputInjector()
    var session: Session?
    var hid: VirtualDigitizer?
    private var activeDisplayUUID: String?

    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?
    private var usbTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        injector.oneFingerDrag = options.touchDrag
        state.oneFingerDrag = options.touchDrag

        state.refreshPermissions()
        state.adbAvailable = Self.findADB() != nil
        state.apkAvailable = Self.findAPK() != nil

        if options.hidDigitizer {
            state.inputMode = .virtualHID
            applyInputMode(.virtualHID, mapping: state.hidMappingMode)
        }

        wireStateCallbacks()
        setupMenuBar()
        setupMainWindow()
        showMainWindow()
        promptMissingPermissionsOnLaunch()
        refreshUSBDevices()
        usbTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshUSBDevices(silent: true) }
        }

        // Sleep / Wake resilience: cleanly close on sleep, restart listener & USB tunnel on wake.
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(handleWillSleep), name: NSWorkspace.willSleepNotification, object: nil)
        nc.addObserver(self, selector: #selector(handleDidWake), name: NSWorkspace.didWakeNotification, object: nil)

        server.onConnection = { [weak self] c in
            DispatchQueue.main.async { self?.accept(c) }
        }
        server.onDiscoveredTablets = { [weak self] list in
            DispatchQueue.main.async { self?.state.discoveredTablets = list }
        }
        refreshPairingInfo()
        do {
            try server.start(port: options.port)
        } catch {
            Log.info("Cannot listen on \(options.port): \(error)")
        }
        if let host = options.connectHost { connectOut(host) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        state.refreshPermissions()
    }

    @objc private func handleWillSleep() {
        Log.info("Mac going to sleep — closing active session cleanly")
        session?.conn.close()
    }

    @objc private func handleDidWake() {
        Log.info("Mac woke from sleep — restarting listener and refreshing devices")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            do {
                try self.server.start(port: self.options.port)
            } catch {
                Log.info("Listener restart after wake failed: \(error)")
            }
            self.refreshPairingInfo()
            self.refreshUSBDevices(silent: true)
            // Re-establish adb reverse automatically if a USB tablet is plugged in.
            if let adb = Self.findADB() {
                let port = self.options.port
                DispatchQueue.global(qos: .utility).async {
                    _ = Self.runTool(adb, ["-d", "reverse", "tcp:\(port)", "tcp:\(port)"])
                }
            }
        }
    }

    /// Triggers macOS permission dialogs after the app window is active so TCC doesn't suppress them.
    private func promptMissingPermissionsOnLaunch() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self else { return }
            if !CGPreflightScreenCaptureAccess() {
                // Trigger ScreenCaptureKit's native permission dialog (more reliable than CGRequestScreenCaptureAccess alone).
                Task {
                    _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    await MainActor.run { self.state.refreshPermissions() }
                }
            }
            if !AXIsProcessTrusted() {
                _ = InputInjector.ensureAccessibilityPermission()
                self.state.refreshPermissions()
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Always bring the main window back when clicking the Dock icon (status bar items can make `flag` true).
        showMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // Stay alive in the menu bar when the main window is closed.
    }

    // MARK: - Callbacks

    private func wireStateCallbacks() {
        state.onConnectUSB = { [weak self] device in
            let serial = device?.adbSerial.trimmingCharacters(in: .whitespaces)
            self?.setupUSBTunnel(serial: (serial?.isEmpty == false) ? serial : nil)
        }
        state.onConnectUSBSerial = { [weak self] serial in
            self?.setupUSBTunnel(serial: serial)
        }
        state.onInstallAPK = { [weak self] serial, launchAfter in
            self?.installAPK(serial: serial, launchAfter: launchAfter)
        }
        state.onRefreshUSB = { [weak self] in
            self?.refreshUSBDevices(silent: false)
        }
        state.onConnectHotspot = { [weak self] in
            self?.connectOut("gateway")
        }
        state.onConnectHost = { [weak self] host in
            self?.connectOut(host)
        }
        state.onConnectDiscovered = { [weak self] tab in
            guard let self else { return }
            self.state.lastActionMessage = "Connecting to \(tab.name) over Wi-Fi…"
            self.server.connect(endpoint: tab.endpoint)
        }
        state.onRotatePairingKey = { [weak self] in
            PairingStore.rotateKey()
            self?.refreshPairingInfo()
            self?.state.lastActionMessage = "Rotated 256-bit Wi-Fi pairing key."
        }
        state.onRefreshPairingInfo = { [weak self] in
            self?.refreshPairingInfo()
        }
        state.onDisconnect = { [weak self] in
            self?.session?.conn.close()
        }
        state.onOpenMainWindow = { [weak self] in
            self?.showMainWindow()
        }
        state.onChangeDragMode = { [weak self] mode in
            self?.injector.oneFingerDrag = mode
        }
        state.onChangeCursorReturn = { [weak self] mode in
            self?.injector.cursorReturnMode = mode
        }
        state.onChangeInputMode = { [weak self] mode, mapping in
            self?.applyInputMode(mode, mapping: mapping)
        }
        state.onChangeOverlay = { [weak self] overlay in
            self?.session?.sendOverlayConfig(overlay)
        }
        state.onRequestScreenRecording = { [weak self] in
            guard let self else { return }
            Task {
                _ = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                await MainActor.run { self.state.refreshPermissions() }
            }
            CGRequestScreenCaptureAccess()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
        state.onRequestAccessibility = { [weak self] in
            _ = InputInjector.ensureAccessibilityPermission()
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            self?.state.refreshPermissions()
        }
        state.onRestartApp = {
            let bundleURL = Bundle.main.bundleURL
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
                DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
            }
        }
    }

    // MARK: - Input Mode (CGEvent vs Virtual HID)

    private func applyInputMode(_ mode: InputMode, mapping: HIDMappingMode) {
        switch mode {
        case .standard:
            injector.rawSink = nil
            hid?.stop()
            hid = nil
            state.hidActive = false
            state.hidError = ""
        case .virtualHID:
            if let existing = hid, existing.isActive, existing.displayUUID == activeDisplayUUID {
                existing.mappingMode = mapping
                injector.rawSink = { ev, bounds in existing.handle(ev, displayBounds: bounds) }
                state.hidActive = true
                state.hidError = ""
                return
            }
            hid?.stop()
            hid = nil
            if let created = VirtualDigitizer(mappingMode: mapping, displayUUID: activeDisplayUUID) {
                hid = created
                injector.rawSink = { ev, bounds in created.handle(ev, displayBounds: bounds) }
                state.hidActive = true
                state.hidError = ""
            } else {
                injector.rawSink = nil
                state.hidActive = false
                state.hidError = "Virtual HID unavailable — rebuild with HID=1 and your Apple provisioning profile."
            }
        }
    }

    // MARK: - Sessions

    private func accept(_ c: FramedConnection) {
        if let old = session { old.onEnd = nil; old.conn.close() }
        Log.info("Tablet connecting from \(c.description)")
        let s = Session(conn: c, options: options, displays: displays, injector: injector)

        let fallbackOptions = options
        let fallbackDrag = injector.oneFingerDrag
        let fallbackOverlay = state.overlayConfig
        s.resolveDevice = { [weak self] hello in
            guard let self else { return (hello.name, fallbackOptions, fallbackDrag, fallbackOverlay) }
            let saved = self.state.matchOrRegister(hello: hello)
            var merged = self.options
            if merged.looksLike == nil { merged.looksLike = saved.resolutionPreset.size }
            if merged.fpsOverride == nil, saved.fpsOverride > 0 { merged.fpsOverride = saved.fpsOverride }
            if merged.bitrateOverride == nil, saved.bitrateMbps > 0 { merged.bitrateOverride = saved.bitrateMbps * 1_000_000 }
            if let c = VideoEncoder.Codec(rawValue: saved.codec) { merged.codec = c }
            let drag = InputInjector.OneFingerDrag(rawValue: saved.touchDrag) ?? self.state.oneFingerDrag
            self.state.oneFingerDrag = drag
            self.state.cursorReturnMode = saved.cursorReturnMode
            self.injector.cursorReturnMode = saved.cursorReturnMode
            let effectiveInputMode: InputMode = self.options.hidDigitizer ? .virtualHID : saved.inputMode
            self.state.hidMappingMode = saved.hidMappingMode
            self.state.inputMode = effectiveInputMode
            self.applyInputMode(effectiveInputMode, mapping: saved.hidMappingMode)
            self.state.overlayConfig = saved.overlay
            return (saved.customName, merged, drag, saved.overlay)
        }

        s.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.state.statusText = text }
        }
        s.onPermissionNeeded = { [weak self] in
            guard let self else { return }
            self.state.hasScreenRecording = false
            self.state.lastActionMessage = "Enable SecondFrame in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen."
        }
        s.onDisplayReady = { [weak self] uuid in
            guard let self else { return }
            self.activeDisplayUUID = uuid
            if self.state.inputMode == .virtualHID {
                self.applyInputMode(.virtualHID, mapping: self.state.hidMappingMode)
            }
        }
        s.onConnected = { [weak self] name, deviceId, transport, res in
            guard let self else { return }
            self.state.isConnected = true
            self.state.activeDisplayName = name
            self.state.activeDeviceId = deviceId
            self.state.activeTransport = transport
            self.state.activeResolution = res
            self.state.lastActionMessage = ""
            self.state.refreshPermissions()
            self.updateStatusIcon(connected: true)
        }
        s.onStats = { [weak self] fps, mbps, dropped in
            guard let self else { return }
            self.state.liveFps = fps
            self.state.liveMbps = mbps
            self.state.liveDropped = dropped
        }
        s.onEnd = { [weak self, weak s] in
            guard let self, self.session === s else { return }
            self.session = nil
            self.state.isConnected = false
            self.state.activeDisplayName = ""
            self.state.activeDeviceId = nil
            self.state.activeTransport = ""
            self.state.liveFps = 0
            self.state.liveMbps = 0
            self.state.statusText = "Waiting for tablet…"
            self.updateStatusIcon(connected: false)
        }
        session = s
        s.start()
    }

    private func connectOut(_ host: String) {
        let target = host == "gateway" ? (Self.defaultGateway() ?? host) : host
        state.lastActionMessage = "Connecting to \(target):\(options.tabletPort)…"
        Log.info("Connecting to tablet at \(target):\(options.tabletPort)")
        server.connect(host: target, port: options.tabletPort)
    }

    private func refreshPairingInfo() {
        state.localIPs = PairingStore.localIPv4Addresses()
        state.pairingURI = PairingStore.pairingURI(port: options.port)
    }

    /// Scans connected USB Android devices and checks whether SecondFrame is installed on each.
    private func refreshUSBDevices(silent: Bool = false) {
        if !silent { state.isScanningUSB = true }
        DispatchQueue.global(qos: .utility).async {
            let adb = Self.findADB()
            let apk = Self.findAPK()
            guard let adb else {
                DispatchQueue.main.async {
                    self.state.adbAvailable = false
                    self.state.apkAvailable = apk != nil
                    self.state.usbDevices = []
                    self.state.isScanningUSB = false
                }
                return
            }
            let res = Self.runTool(adb, ["devices", "-l"])
            var found: [USBDevice] = []
            for line in res.output.split(separator: "\n").dropFirst() {
                let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                guard parts.count >= 2 else { continue }
                let serial = String(parts[0])
                let devState = String(parts[1])
                if serial.hasPrefix("emulator-") { continue }
                var model = ""
                for p in parts.dropFirst(2) {
                    if p.hasPrefix("model:") { model = String(p.dropFirst(6)) }
                }
                var installed = false
                if devState == "device" {
                    let pkg = Self.runTool(adb, ["-s", serial, "shell", "pm", "path", "com.secondframe.client"])
                    installed = pkg.code == 0 && pkg.output.contains("package:")
                }
                found.append(USBDevice(serial: serial, model: model, state: devState, appInstalled: installed))
            }
            DispatchQueue.main.async {
                self.state.adbAvailable = true
                self.state.apkAvailable = apk != nil
                if self.state.usbDevices != found { self.state.usbDevices = found }
                self.state.isScanningUSB = false
            }
        }
    }

    /// Installs the bundled SecondFrame APK onto the USB tablet, optionally connecting right after.
    private func installAPK(serial: String?, launchAfter: Bool) {
        guard !state.isInstallingAPK else { return }
        guard let adb = Self.findADB() else {
            state.lastActionMessage = "adb not found. Install Android platform-tools first."
            return
        }
        guard let apk = Self.findAPK() else {
            state.lastActionMessage = "SecondFrame.apk not found. Rebuild the Android app first."
            return
        }
        state.isInstallingAPK = true
        state.lastActionMessage = "Installing SecondFrame on tablet…"
        let targetArgs = (serial?.isEmpty == false) ? ["-s", serial!] : ["-d"]

        DispatchQueue.global(qos: .userInitiated).async {
            let r = Self.runTool(adb, targetArgs + ["install", "-r", apk])
            DispatchQueue.main.async {
                self.state.isInstallingAPK = false
                if r.code == 0 && r.output.contains("Success") {
                    self.state.lastActionMessage = "SecondFrame installed on tablet."
                    self.refreshUSBDevices(silent: true)
                    if launchAfter { self.setupUSBTunnel(serial: serial) }
                } else {
                    self.state.lastActionMessage = "Install failed: \(r.output.isEmpty ? "Check USB debugging on tablet" : r.output)"
                }
            }
        }
    }

    /// Runs `adb reverse` and launches the Android client in USB mode in the background.
    private func setupUSBTunnel(serial: String?) {
        let port = options.port
        state.lastActionMessage = "Setting up USB tunnel (adb)…"

        DispatchQueue.global(qos: .userInitiated).async {
            guard let adb = Self.findADB() else {
                DispatchQueue.main.async {
                    self.state.lastActionMessage = "adb not found. Install Android platform-tools or run ./scripts/usb.sh."
                }
                return
            }
            let targetArgs = (serial?.isEmpty == false) ? ["-s", serial!] : ["-d"]
            // Check if the companion app is installed before launching.
            let pkg = Self.runTool(adb, targetArgs + ["shell", "pm", "path", "com.secondframe.client"])
            if pkg.code == 0 && !pkg.output.contains("package:") {
                DispatchQueue.main.async {
                    self.state.lastActionMessage = "SecondFrame app is not installed on this tablet — click Install App to install it."
                    self.refreshUSBDevices(silent: true)
                }
                return
            }
            let r1 = Self.runTool(adb, targetArgs + ["reverse", "tcp:\(port)", "tcp:\(port)"])
            guard r1.code == 0 else {
                DispatchQueue.main.async {
                    self.state.lastActionMessage = "USB setup failed: \(r1.output.isEmpty ? "No USB tablet detected" : r1.output)"
                }
                return
            }
            _ = Self.runTool(adb, targetArgs + ["shell", "am", "start", "-n",
                                                "com.secondframe.client/.StreamActivity",
                                                "--es", "mode", "usb", "--ez", "stats", "false"])
            DispatchQueue.main.async {
                self.state.lastActionMessage = "USB tunnel ready — waiting for tablet…"
            }
        }
    }

    private static func findAPK() -> String? {
        if let bundled = Bundle.main.path(forResource: "SecondFrame", ofType: "apk"),
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        // Development fallback relative to repo root
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let repoGuess = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("android/app/build/outputs/apk/debug/app-debug.apk").path
        if FileManager.default.fileExists(atPath: repoGuess) { return repoGuess }
        return nil
    }

    private static func findADB() -> String? {
        let candidates = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk/platform-tools/adb").path,
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runTool(_ path: String, _ args: [String]) -> (code: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return (p.terminationStatus, String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    /// When the Mac is joined to the tablet's hotspot, the tablet is the default gateway.
    static func defaultGateway() -> String? {
        let r = runTool("/sbin/route", ["-n", "get", "default"])
        for line in r.output.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count == 2, parts[0] == "gateway" { return parts[1] }
        }
        return nil
    }

    // MARK: - Main Window & Menu Bar Popover

    private func setupMainWindow() {
        let hosting = NSHostingController(rootView: MainWindowView(state: state))
        let w = NSWindow(contentViewController: hosting)
        w.title = "SecondFrame"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 780, height: 520))
        w.center()
        w.isReleasedWhenClosed = false
        w.delegate = self
        mainWindow = w
    }

    private func showMainWindow() {
        if mainWindow == nil { setupMainWindow() }
        if mainWindow?.isMiniaturized == true { mainWindow?.deminiaturize(nil) }
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon(connected: false)
        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = NSHostingController(
            rootView: MenuBarPopoverView(state: state) { [weak p] in p?.performClose(nil) }
        )
        popover = p
    }

    private func updateStatusIcon(connected: Bool) {
        let symbol = connected ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SecondFrame")
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            state.refreshPermissions()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
