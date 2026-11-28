import AppKit
import SwiftUI

// MARK: - Main Window

struct MainWindowView: View {
    @ObservedObject var state: AppState

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 250, ideal: 275, max: 320)
        } detail: {
            if let id = state.selectedDeviceID, let dev = state.binding(for: id) {
                DeviceDetailView(device: dev, state: state)
            } else {
                OverviewView(state: state)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    state.onRefreshPairingInfo?()
                    state.showPairingSheet = true
                } label: {
                    Label("Pair Wi-Fi (QR)", systemImage: "qrcode")
                }
                .help("Show encrypted Wi-Fi pairing QR code")

                Button {
                    state.onRefreshUSB?()
                } label: {
                    Label("Scan USB", systemImage: "arrow.clockwise")
                }
                .help("Scan for connected USB Android tablets")

                Button {
                    _ = state.addDevice()
                } label: {
                    Label("Add Device", systemImage: "plus")
                }
                .help("Add a new saved device profile")

                Button {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
                } label: {
                    Label("Displays", systemImage: "display.2")
                }
                .help("Open macOS Display Settings")
            }
        }
        .sheet(isPresented: $state.showPairingSheet) {
            QRPairingSheetView(state: state)
        }
        .frame(minWidth: 800, minHeight: 540)
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Live status card
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill((state.isConnected ? Color.green : Color.secondary).opacity(0.2))
                            .frame(width: 18, height: 18)
                        Circle()
                            .fill(state.isConnected ? Color.green : Color.secondary.opacity(0.55))
                            .frame(width: 8, height: 8)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.isConnected ? state.activeDisplayName : "Ready to Connect")
                            .font(.headline)
                            .lineLimit(1)
                        Text(state.isConnected ? state.activeResolution : state.statusText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                }

                if state.isConnected {
                    HStack(spacing: 6) {
                        badge(state.activeTransport.uppercased(), color: .blue)
                        badge("\(state.liveFps) fps", color: .green)
                        badge(String(format: "%.1f Mbps", state.liveMbps), color: .purple)
                        Spacer()
                        Button("Disconnect") { state.onDisconnect?() }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                    }
                }
            }
            .padding(12)
            .background(
                LinearGradient(
                    colors: state.isConnected
                        ? [Color.accentColor.opacity(0.14), Color(nsColor: .controlBackgroundColor)]
                        : [Color(nsColor: .controlBackgroundColor), Color(nsColor: .controlBackgroundColor)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )

            Divider()

            // Permissions banner if needed
            if !state.hasScreenRecording || !state.hasAccessibility {
                VStack(alignment: .leading, spacing: 8) {
                    Label("macOS Permissions Needed", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.bold())
                        .foregroundColor(.orange)

                    if !state.hasScreenRecording {
                        HStack {
                            Text("Screen Recording").font(.caption2)
                            Spacer()
                            Button("Grant…") { state.onRequestScreenRecording?() }
                                .controlSize(.mini)
                        }
                    }
                    if !state.hasAccessibility {
                        HStack {
                            Text("Accessibility (touch/stylus)").font(.caption2)
                            Spacer()
                            Button("Grant…") { state.onRequestAccessibility?() }
                                .controlSize(.mini)
                        }
                    }
                    HStack(spacing: 6) {
                        Button("Recheck") { state.refreshPermissions() }
                            .controlSize(.mini)
                        Button("Restart App") { state.onRestartApp?() }
                            .controlSize(.mini)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10))
                Divider()
            }

            List(selection: $state.selectedDeviceID) {
                // Live plugged-in USB devices
                Section {
                    if state.usbDevices.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "cable.connector.slash")
                                .foregroundColor(.secondary)
                            Text(state.adbAvailable ? "No USB tablet plugged in" : "adb not found")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 2)
                    } else {
                        ForEach(state.usbDevices) { usb in
                            USBDeviceRow(usb: usb, state: state)
                        }
                    }
                } header: {
                    HStack {
                        Text("USB Detected")
                        Spacer()
                        if state.isScanningUSB {
                            ProgressView().controlSize(.mini)
                        }
                    }
                }

                // Live Wi-Fi tablets discovered via Bonjour
                if !state.discoveredTablets.isEmpty {
                    Section("Wi-Fi Detected") {
                        ForEach(state.discoveredTablets) { tab in
                            HStack(spacing: 6) {
                                Image(systemName: "wifi")
                                    .foregroundColor(.accentColor)
                                Text(tab.name)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer()
                                Button("Connect") {
                                    state.onConnectDiscovered?(tab)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.mini)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                // Saved profiles
                Section("Saved Devices") {
                    if state.devices.isEmpty {
                        Text("No saved devices yet")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(state.devices) { dev in
                            HStack(spacing: 8) {
                                Image(systemName: "ipad.landscape")
                                    .foregroundColor(isActive(dev) ? .accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dev.customName)
                                        .font(.body)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Image(systemName: dev.connectionMode.symbol)
                                            .font(.caption2)
                                        Text(dev.connectionMode.rawValue)
                                            .font(.caption2)
                                    }
                                    .foregroundColor(.secondary)
                                }
                                Spacer()
                                if isActive(dev) {
                                    Circle().fill(Color.green).frame(width: 7, height: 7)
                                }
                            }
                            .tag(dev.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private func isActive(_ dev: SavedDevice) -> Bool {
        state.isConnected && dev.deviceId != nil && dev.deviceId == state.activeDeviceId
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold().monospacedDigit())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.16))
            .foregroundColor(color)
            .cornerRadius(4)
    }
}

private struct USBDeviceRow: View {
    let usb: USBDevice
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "cable.connector")
                    .foregroundColor(usb.isReady ? .accentColor : .orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text(usb.displayLabel)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if !usb.isReady {
                        Text("Allow USB debugging on tablet")
                            .font(.caption2)
                            .foregroundColor(.orange)
                    } else if !usb.appInstalled {
                        Text("SecondFrame app not installed")
                            .font(.caption2)
                            .foregroundColor(.orange)
                    } else {
                        Text("Ready · App installed")
                            .font(.caption2)
                            .foregroundColor(.green)
                    }
                }
                Spacer()
            }

            if usb.isReady {
                HStack(spacing: 6) {
                    if !usb.appInstalled {
                        Button {
                            state.onInstallAPK?(usb.serial, true)
                        } label: {
                            Label(state.isInstallingAPK ? "Installing…" : "Install & Connect", systemImage: "arrow.down.app")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                        .disabled(state.isInstallingAPK || !state.apkAvailable)
                    } else {
                        Button {
                            state.onConnectUSBSerial?(usb.serial)
                        } label: {
                            Label("Connect", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                        Button {
                            state.onInstallAPK?(usb.serial, false)
                        } label: {
                            Image(systemName: "arrow.down.app")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .disabled(state.isInstallingAPK || !state.apkAvailable)
                        .help("Reinstall / Update SecondFrame on tablet")
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Overview (when no device profile is selected)

private struct OverviewView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.tint)

            VStack(spacing: 6) {
                Text("SecondFrame")
                    .font(.largeTitle.bold())
                Text("Turn your Android tablet into a real extended macOS display with low-latency video, multi-touch, and stylus input.")
                    .multilineTextAlignment(.center)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: 420)
            }

            HStack(spacing: 12) {
                Button {
                    state.onConnectUSB?(nil)
                } label: {
                    Label("Connect via USB", systemImage: "cable.connector")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    state.onConnectHotspot?()
                } label: {
                    Label("Connect Hotspot", systemImage: "personalhotspot")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                if let firstUSB = state.usbDevices.first(where: { $0.isReady && !$0.appInstalled }) {
                    Button {
                        state.onInstallAPK?(firstUSB.serial, true)
                    } label: {
                        Label("Install App on Tablet", systemImage: "arrow.down.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    .disabled(state.isInstallingAPK || !state.apkAvailable)
                }
            }

            if !state.lastActionMessage.isEmpty {
                Text(state.lastActionMessage)
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .cornerRadius(8)
            }
            Spacer()
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Device Detail (macOS Grouped Settings Style)

private struct DeviceDetailView: View {
    let device: SavedDevice
    @ObservedObject var state: AppState
    @State private var draft: SavedDevice

    init(device: SavedDevice, state: AppState) {
        self.device = device
        self.state = state
        _draft = State(initialValue: device)
    }

    private var isActive: Bool {
        state.isConnected && draft.deviceId != nil && draft.deviceId == state.activeDeviceId
    }

    private var matchingUSB: USBDevice? {
        let s = draft.adbSerial.trimmingCharacters(in: .whitespaces)
        if !s.isEmpty { return state.usbDevices.first { $0.serial == s } }
        return state.usbDevices.first { $0.isReady }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header bar
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 48, height: 48)
                    Image(systemName: "ipad.landscape")
                        .font(.system(size: 24))
                        .foregroundColor(.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(draft.customName.isEmpty ? "Unnamed Tablet" : draft.customName)
                            .font(.title2.bold())
                        if isActive {
                            Text("LIVE")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.18))
                                .foregroundColor(.green)
                                .cornerRadius(4)
                        }
                    }
                    HStack(spacing: 10) {
                        if !draft.hardwareName.isEmpty {
                            Text(draft.hardwareName)
                        }
                        if let d = draft.lastConnected {
                            Text("Last connected \(d.formatted(.relative(presentation: .named)))")
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }

                Spacer()

                if isActive {
                    Button("Disconnect") { state.onDisconnect?() }
                        .buttonStyle(.bordered)
                } else {
                    Button {
                        connectDevice()
                    } label: {
                        Label("Connect", systemImage: draft.connectionMode.symbol)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            if !state.lastActionMessage.isEmpty {
                HStack(spacing: 8) {
                    if state.isInstallingAPK {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "info.circle").foregroundColor(.accentColor)
                    }
                    Text(state.lastActionMessage)
                        .font(.callout)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            Form {
                Section("Device & Connection") {
                    TextField("Display Name", text: $draft.customName)
                    Picker("Connection Mode", selection: $draft.connectionMode) {
                        ForEach(ConnectionMode.allCases) { m in
                            Label(m.rawValue, systemImage: m.symbol).tag(m)
                        }
                    }
                    if draft.connectionMode == .usb {
                        TextField("ADB Serial (optional)", text: $draft.adbSerial)
                    } else {
                        TextField("Tablet IP (leave blank for hotspot gateway)", text: $draft.hostAddress)
                    }
                }

                Section("Display & Video") {
                    Picker("Logical Resolution (HiDPI)", selection: $draft.resolutionPreset) {
                        ForEach(ResolutionPreset.allCases) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    Picker("Refresh Rate", selection: $draft.fpsOverride) {
                        Text("Auto (Tablet Max)").tag(0)
                        Text("120 Hz").tag(120)
                        Text("60 Hz").tag(60)
                    }
                    Picker("Video Codec", selection: $draft.codec) {
                        Text("HEVC (Recommended)").tag("hevc")
                        Text("H.264 (AVC)").tag("avc")
                    }
                    Picker("Bitrate", selection: $draft.bitrateMbps) {
                        Text("Auto (150 Mbps USB / 60 Mbps Wi-Fi)").tag(0)
                        Text("40 Mbps").tag(40)
                        Text("80 Mbps").tag(80)
                        Text("120 Mbps").tag(120)
                        Text("150 Mbps").tag(150)
                        Text("200 Mbps").tag(200)
                    }
                }

                Section("Touch & Stylus Input") {
                    Picker("Input Engine", selection: $draft.inputMode) {
                        ForEach(InputMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    if draft.inputMode == .virtualHID {
                        Picker("HID Coordinate Map", selection: $draft.hidMappingMode) {
                            ForEach(HIDMappingMode.allCases) { map in
                                Text(map.rawValue).tag(map)
                            }
                        }
                        LabeledContent("Virtual HID Status") {
                            if state.hidActive {
                                Label("Active (Touch Screen + Pen)", systemImage: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                            } else if !state.hidError.isEmpty {
                                Label(state.hidError, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                    .font(.caption)
                            } else {
                                Text("Will activate on connect")
                                    .foregroundColor(.secondary)
                            }
                        }
                    } else {
                        Picker("One-Finger Drag", selection: $draft.touchDrag) {
                            Text("Mouse Drag (select & move windows)").tag("mouse")
                            Text("Scroll").tag("scroll")
                        }
                        Picker("Return Cursor After Touch", selection: $draft.cursorReturnMode) {
                            ForEach(InputInjector.CursorReturnMode.allCases) { mode in
                                Text(mode.rawValue).tag(mode)
                            }
                        }
                    }
                }

                Section("On-Screen Stats Overlay (Tablet)") {
                    Toggle("Show Stats in Corner", isOn: $draft.overlay.enabled)
                    if draft.overlay.enabled {
                        Toggle("Frame Rate (FPS)", isOn: $draft.overlay.showFps)
                        Toggle("Latency (capture → decode)", isOn: $draft.overlay.showLatency)
                        Toggle("Network RTT", isOn: $draft.overlay.showRtt)
                        Toggle("Bitrate (Mbps)", isOn: $draft.overlay.showBitrate)
                        Toggle("Codec & Resolution", isOn: $draft.overlay.showResolution)
                    }
                }

                Section("Tablet Companion App (USB)") {
                    LabeledContent("Status") {
                        if let usb = matchingUSB {
                            if usb.appInstalled {
                                Label("Installed on \(usb.displayLabel)", systemImage: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                            } else {
                                Label("Not installed on \(usb.displayLabel)", systemImage: "exclamationmark.circle.fill")
                                    .foregroundColor(.orange)
                            }
                        } else {
                            Text("Plug in tablet via USB to check or install")
                                .foregroundColor(.secondary)
                        }
                    }

                    HStack {
                        Button {
                            let serial = draft.adbSerial.trimmingCharacters(in: .whitespaces)
                            state.onInstallAPK?(serial.isEmpty ? matchingUSB?.serial : serial, true)
                        } label: {
                            Label(
                                state.isInstallingAPK
                                    ? "Installing…"
                                    : (matchingUSB?.appInstalled == true ? "Reinstall & Launch App" : "Install App on Tablet"),
                                systemImage: "arrow.down.app"
                            )
                        }
                        .disabled(state.isInstallingAPK || !state.apkAvailable || matchingUSB == nil)

                        Spacer()

                        Button(role: .destructive) {
                            state.deleteDevice(id: draft.id)
                        } label: {
                            Label("Remove Profile", systemImage: "trash")
                        }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: device) { _, newValue in draft = newValue }
        .onChange(of: draft) { _, newValue in state.update(newValue) }
    }

    private func connectDevice() {
        switch draft.connectionMode {
        case .usb:
            state.onConnectUSB?(draft)
        case .hotspot:
            let ip = draft.hostAddress.trimmingCharacters(in: .whitespaces)
            if ip.isEmpty { state.onConnectHotspot?() } else { state.onConnectHost?(ip) }
        case .wifi:
            let ip = draft.hostAddress.trimmingCharacters(in: .whitespaces)
            if ip.isEmpty {
                state.lastActionMessage = "Open SecondFrame on your tablet and select this Mac under Wi-Fi."
            } else {
                state.onConnectHost?(ip)
            }
        }
    }
}

// MARK: - Menu Bar Quick-Access Popover

struct MenuBarPopoverView: View {
    @ObservedObject var state: AppState
    var closePopover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack(spacing: 8) {
                Circle()
                    .fill(state.isConnected ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.isConnected ? state.activeDisplayName : "SecondFrame")
                        .font(.headline)
                        .lineLimit(1)
                    Text(state.isConnected
                         ? "\(state.activeTransport.uppercased()) · \(state.liveFps) fps · \(String(format: "%.1f", state.liveMbps)) Mbps"
                         : state.statusText)
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if state.isConnected {
                    Button("Disconnect") { state.onDisconnect?() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            Divider()

            // Quick connect / install banner for newly plugged-in USB tablet missing the app
            if let usbMissing = state.usbDevices.first(where: { $0.isReady && !$0.appInstalled }) {
                VStack(alignment: .leading, spacing: 6) {
                    Label("\(usbMissing.displayLabel) needs the app", systemImage: "arrow.down.app")
                        .font(.caption.bold())
                        .foregroundColor(.orange)
                    Button {
                        state.onInstallAPK?(usbMissing.serial, true)
                    } label: {
                        Text(state.isInstallingAPK ? "Installing…" : "Install SecondFrame on Tablet")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.small)
                    .disabled(state.isInstallingAPK || !state.apkAvailable)
                }
                .padding(8)
                .background(Color.orange.opacity(0.1))
                .cornerRadius(8)
            }

            // Quick connect actions
            HStack(spacing: 8) {
                Button {
                    state.onConnectUSB?(selectedOrFirstUSB)
                } label: {
                    Label("USB Cable", systemImage: "cable.connector")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    state.onConnectHotspot?()
                } label: {
                    Label("Hotspot", systemImage: "personalhotspot")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    closePopover()
                    state.onOpenMainWindow?()
                    state.onRefreshPairingInfo?()
                    state.showPairingSheet = true
                } label: {
                    Image(systemName: "qrcode")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Pair Wi-Fi via QR Code")
            }

            // Saved devices quick list
            if !state.devices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("My Devices")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                    ForEach(state.devices.prefix(4)) { dev in
                        HStack {
                            Image(systemName: dev.connectionMode.symbol)
                                .foregroundColor(.secondary)
                                .frame(width: 16)
                            Text(dev.customName)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer()
                            if state.isConnected && dev.deviceId == state.activeDeviceId {
                                Text("Live")
                                    .font(.caption2.bold())
                                    .foregroundColor(.green)
                            } else {
                                Button("Connect") {
                                    if dev.connectionMode == .usb { state.onConnectUSB?(dev) }
                                    else if dev.hostAddress.isEmpty { state.onConnectHotspot?() }
                                    else { state.onConnectHost?(dev.hostAddress) }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Divider()

            // Quick input engine switcher
            HStack {
                Text("Touch Engine")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $state.inputMode) {
                    Text("CGEvent").tag(InputMode.standard)
                    Text("Apple HID").tag(InputMode.virtualHID)
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            if state.inputMode == .virtualHID {
                HStack(spacing: 6) {
                    Image(systemName: state.hidActive ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(state.hidActive ? .green : .orange)
                        .font(.caption)
                    Text(state.hidActive ? "Virtual HID Touch + Pen active" : (state.hidError.isEmpty ? "HID ready" : state.hidError))
                        .font(.caption2)
                        .foregroundColor(state.hidActive ? .secondary : .orange)
                        .lineLimit(2)
                }
            } else {
                // Quick touch mode toggle
                HStack {
                    Text("1-Finger Drag")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: $state.oneFingerDrag) {
                        Text("Mouse").tag(InputInjector.OneFingerDrag.mouse)
                        Text("Scroll").tag(InputInjector.OneFingerDrag.scroll)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 140)
                }

                HStack {
                    Text("Return Cursor")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: $state.cursorReturnMode) {
                        Text("Off").tag(InputInjector.CursorReturnMode.off)
                        Text("Other").tag(InputInjector.CursorReturnMode.otherDisplays)
                        Text("Always").tag(InputInjector.CursorReturnMode.always)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
            }

            // Quick stats overlay toggle + metric chips
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Corner Stats Overlay", isOn: $state.overlayConfig.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.caption)

                if state.overlayConfig.enabled {
                    HStack(spacing: 4) {
                        metricChip("FPS", isOn: $state.overlayConfig.showFps)
                        metricChip("Latency", isOn: $state.overlayConfig.showLatency)
                        metricChip("RTT", isOn: $state.overlayConfig.showRtt)
                        metricChip("Mbps", isOn: $state.overlayConfig.showBitrate)
                    }
                }
            }

            if !state.lastActionMessage.isEmpty {
                Text(state.lastActionMessage)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Divider()

            // Footer actions
            HStack {
                Button("Open Window…") {
                    closePopover()
                    state.onOpenMainWindow?()
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Spacer()

                Button("Displays…") {
                    closePopover()
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension")!)
                }
                .buttonStyle(.borderless)
                .font(.caption)

                Spacer()

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundColor(.red)
            }
        }
        .padding(14)
        .frame(width: 310)
    }

    private func metricChip(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption2.weight(.medium))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(isOn.wrappedValue ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.12))
                .foregroundColor(isOn.wrappedValue ? .accentColor : .secondary)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
    }

    private var selectedOrFirstUSB: SavedDevice? {
        if let id = state.selectedDeviceID, let d = state.binding(for: id), d.connectionMode == .usb { return d }
        return state.devices.first { $0.connectionMode == .usb }
    }
}

// MARK: - QR Pairing Sheet (256-bit AES-GCM Pre-Shared Key)

private struct QRPairingSheetView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Label("Encrypted Wi-Fi Pairing", systemImage: "lock.shield.fill")
                    .font(.title3.bold())
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Text("Scan this QR code from SecondFrame on your tablet to pair with a 256-bit AES-GCM key. Only paired tablets can connect over Wi-Fi.")
                .font(.callout)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if let img = PairingStore.qrImage(for: state.pairingURI, size: 220) {
                Image(nsImage: img)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 210, height: 210)
                    .padding(14)
                    .background(Color.white)
                    .cornerRadius(14)
                    .shadow(radius: 4, y: 2)
            }

            if !state.localIPs.isEmpty {
                Text("Mac Addresses: \(state.localIPs.joined(separator: " · "))")
                    .font(.caption.monospaced())
                    .foregroundColor(.secondary)
                    .textSelection(.enabled)
            }

            HStack(spacing: 10) {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.pairingURI, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: {
                    Label(copied ? "Copied!" : "Copy Pairing Code", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.bordered)

                Button {
                    state.onRotatePairingKey?()
                } label: {
                    Label("Rotate Key", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.bordered)
                .help("Generate a new 256-bit key and revoke previously paired Wi-Fi tablets")
            }
        }
        .padding(22)
        .frame(width: 390)
    }
}
