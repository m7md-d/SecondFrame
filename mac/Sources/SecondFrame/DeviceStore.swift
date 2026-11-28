import AppKit
import CoreGraphics
import Foundation

enum ConnectionMode: String, Codable, CaseIterable, Identifiable {
    case usb = "USB"
    case wifi = "Wi-Fi"
    case hotspot = "Hotspot"
    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .usb: return "cable.connector"
        case .wifi: return "wifi"
        case .hotspot: return "personalhotspot"
        }
    }
}

enum ResolutionPreset: String, Codable, CaseIterable, Identifiable {
    case auto = "Native / 2 (Pixel-Perfect)"
    case p1440x900 = "1440 × 900"
    case p1600x1000 = "1600 × 1000"
    case p1920x1200 = "1920 × 1200"
    var id: String { rawValue }

    var size: CGSize? {
        switch self {
        case .auto: return nil
        case .p1440x900: return CGSize(width: 1440, height: 900)
        case .p1600x1000: return CGSize(width: 1600, height: 1000)
        case .p1920x1200: return CGSize(width: 1920, height: 1200)
        }
    }
}

enum InputMode: String, Codable, CaseIterable, Identifiable {
    case standard = "Standard Gestures (CGEvent)"
    case virtualHID = "Native Apple Touch (Virtual HID)"
    var id: String { rawValue }
}

enum HIDMappingMode: String, Codable, CaseIterable, Identifiable {
    case display = "Virtual Display (0–1)"
    case desktop = "Full Desktop Bounds"
    var id: String { rawValue }
}

struct USBDevice: Identifiable, Equatable {
    var serial: String
    var model: String
    var state: String          // "device", "unauthorized", "offline"
    var appInstalled: Bool

    var id: String { serial }
    var isReady: Bool { state == "device" }
    var displayLabel: String { model.isEmpty ? serial : model.replacingOccurrences(of: "_", with: " ") }
}

struct SavedDevice: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    /// Matches Android's `deviceId` when the tablet connects.
    var deviceId: String? = nil
    /// Custom display name shown in SecondFrame and macOS System Settings › Displays.
    var customName: String = "My Tablet"
    var hardwareName: String = ""
    var connectionMode: ConnectionMode = .usb
    var hostAddress: String = ""
    var adbSerial: String = ""
    var resolutionPreset: ResolutionPreset = .auto
    /// 0 = match tablet panel refresh rate.
    var fpsOverride: Int = 0
    /// 0 = automatic (150 Mbps USB / 60 Mbps Wi-Fi).
    var bitrateMbps: Int = 0
    var codec: String = "hevc"
    var touchDrag: String = "mouse"
    var cursorReturnMode: InputInjector.CursorReturnMode = .otherDisplays
    var inputMode: InputMode = .standard
    var hidMappingMode: HIDMappingMode = .display
    var overlay: OverlayConfig = OverlayConfig()
    var lastConnected: Date? = nil

    enum CodingKeys: String, CodingKey {
        case id, deviceId, customName, hardwareName, connectionMode, hostAddress, adbSerial,
             resolutionPreset, fpsOverride, bitrateMbps, codec, touchDrag, cursorReturnMode,
             inputMode, hidMappingMode, overlay, lastConnected
    }

    init(id: UUID = UUID(), deviceId: String? = nil, customName: String = "My Tablet", hardwareName: String = "",
         connectionMode: ConnectionMode = .usb, hostAddress: String = "", adbSerial: String = "",
         resolutionPreset: ResolutionPreset = .auto, fpsOverride: Int = 0, bitrateMbps: Int = 0,
         codec: String = "hevc", touchDrag: String = "mouse",
         cursorReturnMode: InputInjector.CursorReturnMode = .otherDisplays,
         inputMode: InputMode = .standard, hidMappingMode: HIDMappingMode = .display,
         overlay: OverlayConfig = OverlayConfig(), lastConnected: Date? = nil) {
        self.id = id; self.deviceId = deviceId; self.customName = customName; self.hardwareName = hardwareName
        self.connectionMode = connectionMode; self.hostAddress = hostAddress; self.adbSerial = adbSerial
        self.resolutionPreset = resolutionPreset; self.fpsOverride = fpsOverride; self.bitrateMbps = bitrateMbps
        self.codec = codec; self.touchDrag = touchDrag; self.cursorReturnMode = cursorReturnMode
        self.inputMode = inputMode; self.hidMappingMode = hidMappingMode
        self.overlay = overlay; self.lastConnected = lastConnected
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        deviceId = try c.decodeIfPresent(String.self, forKey: .deviceId)
        customName = try c.decodeIfPresent(String.self, forKey: .customName) ?? "My Tablet"
        hardwareName = try c.decodeIfPresent(String.self, forKey: .hardwareName) ?? ""
        connectionMode = try c.decodeIfPresent(ConnectionMode.self, forKey: .connectionMode) ?? .usb
        hostAddress = try c.decodeIfPresent(String.self, forKey: .hostAddress) ?? ""
        adbSerial = try c.decodeIfPresent(String.self, forKey: .adbSerial) ?? ""
        resolutionPreset = try c.decodeIfPresent(ResolutionPreset.self, forKey: .resolutionPreset) ?? .auto
        fpsOverride = try c.decodeIfPresent(Int.self, forKey: .fpsOverride) ?? 0
        bitrateMbps = try c.decodeIfPresent(Int.self, forKey: .bitrateMbps) ?? 0
        codec = try c.decodeIfPresent(String.self, forKey: .codec) ?? "hevc"
        touchDrag = try c.decodeIfPresent(String.self, forKey: .touchDrag) ?? "mouse"
        cursorReturnMode = try c.decodeIfPresent(InputInjector.CursorReturnMode.self, forKey: .cursorReturnMode) ?? .otherDisplays
        inputMode = try c.decodeIfPresent(InputMode.self, forKey: .inputMode) ?? .standard
        hidMappingMode = try c.decodeIfPresent(HIDMappingMode.self, forKey: .hidMappingMode) ?? .display
        overlay = try c.decodeIfPresent(OverlayConfig.self, forKey: .overlay) ?? OverlayConfig()
        lastConnected = try c.decodeIfPresent(Date.self, forKey: .lastConnected)
    }
}

@MainActor
final class AppState: ObservableObject {
    private static let devicesKey = "SecondFrame.savedDevices.v1"

    @Published var devices: [SavedDevice] = [] {
        didSet { persistDevices() }
    }
    @Published var selectedDeviceID: UUID?

    // Live USB & Wi-Fi scan
    @Published var usbDevices: [USBDevice] = []
    @Published var discoveredTablets: [DiscoveredTablet] = []
    @Published var isScanningUSB = false
    @Published var isInstallingAPK = false
    @Published var adbAvailable = false
    @Published var apkAvailable = false

    // QR Pairing sheet
    @Published var showPairingSheet = false
    @Published var pairingURI = ""
    @Published var localIPs: [String] = []

    // Live session state
    @Published var isConnected = false
    @Published var statusText = "Waiting for tablet…"
    @Published var activeDisplayName = ""
    @Published var activeDeviceId: String? = nil
    @Published var activeTransport = ""
    @Published var activeResolution = ""
    @Published var liveFps = 0
    @Published var liveMbps = 0.0
    @Published var liveDropped = 0

    // Quick settings & permissions
    @Published var oneFingerDrag: InputInjector.OneFingerDrag = .mouse {
        didSet { onChangeDragMode?(oneFingerDrag) }
    }
    @Published var cursorReturnMode: InputInjector.CursorReturnMode = .otherDisplays {
        didSet {
            onChangeCursorReturn?(cursorReturnMode)
            if let activeId = activeDeviceId, let idx = devices.firstIndex(where: { $0.deviceId == activeId }),
               devices[idx].cursorReturnMode != cursorReturnMode {
                devices[idx].cursorReturnMode = cursorReturnMode
            }
        }
    }
    @Published var overlayConfig = OverlayConfig() {
        didSet {
            onChangeOverlay?(overlayConfig)
            if let activeId = activeDeviceId, let idx = devices.firstIndex(where: { $0.deviceId == activeId }),
               devices[idx].overlay != overlayConfig {
                devices[idx].overlay = overlayConfig
            }
        }
    }
    @Published var inputMode: InputMode = .standard {
        didSet {
            onChangeInputMode?(inputMode, hidMappingMode)
            if let activeId = activeDeviceId, let idx = devices.firstIndex(where: { $0.deviceId == activeId }),
               devices[idx].inputMode != inputMode {
                devices[idx].inputMode = inputMode
            }
        }
    }
    @Published var hidMappingMode: HIDMappingMode = .display {
        didSet {
            onChangeInputMode?(inputMode, hidMappingMode)
            if let activeId = activeDeviceId, let idx = devices.firstIndex(where: { $0.deviceId == activeId }),
               devices[idx].hidMappingMode != hidMappingMode {
                devices[idx].hidMappingMode = hidMappingMode
            }
        }
    }
    @Published var hasScreenRecording = CGPreflightScreenCaptureAccess()
    @Published var hasAccessibility = AXIsProcessTrusted()
    @Published var hidActive = false
    @Published var hidError = ""
    @Published var lastActionMessage = ""

    // Callbacks wired by AppDelegate
    var onConnectUSB: ((SavedDevice?) -> Void)?
    var onConnectUSBSerial: ((String) -> Void)?
    var onInstallAPK: ((_ serial: String?, _ launchAfter: Bool) -> Void)?
    var onRefreshUSB: (() -> Void)?
    var onConnectHotspot: (() -> Void)?
    var onConnectHost: ((String) -> Void)?
    var onConnectDiscovered: ((DiscoveredTablet) -> Void)?
    var onRotatePairingKey: (() -> Void)?
    var onRefreshPairingInfo: (() -> Void)?
    var onDisconnect: (() -> Void)?
    var onOpenMainWindow: (() -> Void)?
    var onChangeDragMode: ((InputInjector.OneFingerDrag) -> Void)?
    var onChangeCursorReturn: ((InputInjector.CursorReturnMode) -> Void)?
    var onChangeInputMode: ((InputMode, HIDMappingMode) -> Void)?
    var onChangeOverlay: ((OverlayConfig) -> Void)?
    var onRequestScreenRecording: (() -> Void)?
    var onRequestAccessibility: (() -> Void)?
    var onRestartApp: (() -> Void)?

    init() {
        loadDevices()
        selectedDeviceID = devices.first?.id
    }

    func refreshPermissions() {
        hasScreenRecording = CGPreflightScreenCaptureAccess()
        hasAccessibility = AXIsProcessTrusted()
    }

    func addDevice(name: String = "New Tablet", mode: ConnectionMode = .usb, adbSerial: String = "") -> SavedDevice {
        let d = SavedDevice(customName: name, connectionMode: mode, adbSerial: adbSerial)
        devices.append(d)
        selectedDeviceID = d.id
        return d
    }

    func deleteDevice(id: UUID) {
        devices.removeAll { $0.id == id }
        if selectedDeviceID == id { selectedDeviceID = devices.first?.id }
    }

    /// Finds an existing saved profile for an incoming tablet (or registers it automatically).
    func matchOrRegister(hello: Hello) -> SavedDevice {
        let transportMode: ConnectionMode = (hello.transport == "usb") ? .usb : .wifi
        if let did = hello.deviceId, let idx = devices.firstIndex(where: { $0.deviceId == did }) {
            devices[idx].hardwareName = hello.name
            devices[idx].lastConnected = Date()
            return devices[idx]
        }
        if let idx = devices.firstIndex(where: { $0.deviceId == nil && $0.customName.caseInsensitiveCompare(hello.name) == .orderedSame }) {
            devices[idx].deviceId = hello.deviceId
            devices[idx].hardwareName = hello.name
            devices[idx].lastConnected = Date()
            return devices[idx]
        }
        let created = SavedDevice(
            deviceId: hello.deviceId,
            customName: hello.name,
            hardwareName: hello.name,
            connectionMode: transportMode,
            lastConnected: Date()
        )
        devices.append(created)
        if selectedDeviceID == nil { selectedDeviceID = created.id }
        return created
    }

    func binding(for id: UUID) -> SavedDevice? {
        devices.first { $0.id == id }
    }

    func update(_ device: SavedDevice) {
        guard let idx = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[idx] = device
        if isConnected, let activeId = activeDeviceId, device.deviceId == activeId {
            oneFingerDrag = InputInjector.OneFingerDrag(rawValue: device.touchDrag) ?? .mouse
            if cursorReturnMode != device.cursorReturnMode { cursorReturnMode = device.cursorReturnMode }
            if hidMappingMode != device.hidMappingMode { hidMappingMode = device.hidMappingMode }
            if inputMode != device.inputMode { inputMode = device.inputMode }
            if overlayConfig != device.overlay { overlayConfig = device.overlay }
        }
    }

    private func loadDevices() {
        guard let data = UserDefaults.standard.data(forKey: Self.devicesKey),
              let decoded = try? JSONDecoder().decode([SavedDevice].self, from: data) else { return }
        devices = decoded
    }

    private func persistDevices() {
        if let data = try? JSONEncoder().encode(devices) {
            UserDefaults.standard.set(data, forKey: Self.devicesKey)
        }
    }
}
