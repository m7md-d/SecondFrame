import CoreGraphics
import CoreHID
import Foundation

/// EXPERIMENTAL (Level B): exposes the tablet as a real HID digitizer — a 10-finger
/// touch screen plus a pressure/tilt pen — using CoreHID virtual devices.
///
/// The idea is to let macOS 27's native touch stack consume the contacts directly
/// (NSTouchTypeDirect) instead of us synthesising mouse/scroll events.
///
/// Requirements / caveats:
///  - The app must be signed with the `com.apple.developer.hid.virtual.device`
///    entitlement (see mac/SecondFrame.entitlements); otherwise creation fails and
///    we transparently fall back to CGEvent injection.
///  - How macOS maps an external absolute digitizer to a display is not documented.
///    `SF_HID_MAP=display` (default) sends coordinates relative to the virtual display;
///    `SF_HID_MAP=desktop` maps them into the bounding box of all displays.
final class VirtualDigitizer {
    private var touchDevice: HIDVirtualDevice?
    private var penDevice: HIDVirtualDevice?
    private let continuation: AsyncStream<(Bool, Data)>.Continuation
    var mappingMode: HIDMappingMode
    let displayUUID: String?
    private(set) var isActive = false

    static let maxContacts = 10

    init?(mappingMode: HIDMappingMode = .display, displayUUID: String? = nil) {
        guard #available(macOS 15, *) else { return nil }
        self.displayUUID = displayUUID
        if ProcessInfo.processInfo.environment["SF_HID_MAP"] == "desktop" {
            self.mappingMode = .desktop
        } else {
            self.mappingMode = mappingMode
        }
        let (stream, cont) = AsyncStream<(Bool, Data)>.makeStream(bufferingPolicy: .bufferingNewest(256))
        continuation = cont

        var extra: [String: AnyObject] = [
            "DisplayIntegrated": kCFBooleanTrue,
        ]
        if let uuid = displayUUID, !uuid.isEmpty {
            extra["DisplayUUID"] = uuid as NSString
        }

        let touchProps = HIDVirtualDevice.Properties(
            descriptor: Data(Self.touchDescriptor), vendorID: 0x5346, productID: 0x0001, transport: .usb,
            product: "SecondFrame Touch Screen", manufacturer: "SecondFrame", serialNumber: "SF-TOUCH-1",
            extraProperties: extra)
        let penProps = HIDVirtualDevice.Properties(
            descriptor: Data(Self.penDescriptor), vendorID: 0x5346, productID: 0x0002, transport: .usb,
            product: "SecondFrame Pen", manufacturer: "SecondFrame", serialNumber: "SF-PEN-1",
            extraProperties: extra)

        guard let touch = HIDVirtualDevice(properties: touchProps),
              let pen = HIDVirtualDevice(properties: penProps) else {
            Log.info("HID digitizer: could not create virtual devices (missing com.apple.developer.hid.virtual.device entitlement?) — falling back to CGEvent input")
            return nil
        }
        touchDevice = touch
        penDevice = pen
        isActive = true

        Task {
            await touch.activate(delegate: Delegate())
            await pen.activate(delegate: Delegate())
            Log.info("HID digitizer: virtual touch screen + pen active (displayUUID=\(displayUUID ?? "none"))")
            for await (isPen, report) in stream {
                do {
                    try await (isPen ? pen : touch).dispatchInputReport(data: report, timestamp: SuspendingClock().now)
                } catch {
                    Log.info("HID digitizer: dispatch failed: \(error)")
                }
            }
            Log.info("HID digitizer: stopped")
        }
    }

    func stop() {
        isActive = false
        continuation.finish()
        touchDevice = nil
        penDevice = nil
    }

    /// Returns true if the event was consumed.
    func handle(_ ev: InputEvent, displayBounds: CGRect) -> Bool {
        guard isActive, let ap = ev.actionPointer else { return false }
        let isPen = ap.tool == AMotion.toolStylus || ap.tool == AMotion.toolEraser
        if isPen { continuation.yield((true, penReport(ev, ap, displayBounds))) }
        else { continuation.yield((false, touchReport(ev, displayBounds))) }
        return true
    }

    // MARK: - Reports

    private func map(_ p: InputPointer, _ b: CGRect) -> (UInt16, UInt16) {
        var x = min(max(p.x, 0), 1), y = min(max(p.y, 0), 1)
        if mappingMode == .desktop {
            let all = NSScreenUnion.globalBounds()
            x = (b.minX + x * b.width - all.minX) / all.width
            y = (b.minY + y * b.height - all.minY) / all.height
        }
        return (UInt16(x * 32767), UInt16(y * 32767))
    }

    private func touchReport(_ ev: InputEvent, _ b: CGRect) -> Data {
        var d = Data([0x01])
        let lifted: Int? = (ev.action == AMotion.actionUp || ev.action == AMotion.actionPointerUp || ev.action == AMotion.actionCancel)
            ? ev.actionPointer?.id : nil
        let fingers = ev.pointers.filter { $0.tool == AMotion.toolFinger }.prefix(Self.maxContacts)
        for i in 0..<Self.maxContacts {
            if i < fingers.count {
                let p = fingers[fingers.startIndex + i]
                let (x, y) = map(p, b)
                let down = p.id != lifted
                // Bit 0: Tip Switch, Bit 1: In Range, Bit 2: Confidence
                let flags: UInt8 = down ? 0x07 : 0x06
                d.append(flags)
                d.append(UInt8(p.id & 0x7F))
                d.append(contentsOf: [UInt8(x & 0xFF), UInt8(x >> 8), UInt8(y & 0xFF), UInt8(y >> 8)])
            } else {
                d.append(contentsOf: [0, 0, 0, 0, 0, 0])
            }
        }
        d.append(UInt8(fingers.count))
        return d
    }

    private func penReport(_ ev: InputEvent, _ p: InputPointer, _ b: CGRect) -> Data {
        let hover = ev.action == AMotion.actionHoverEnter || ev.action == AMotion.actionHoverMove
        let gone = ev.action == AMotion.actionHoverExit
        let up = ev.action == AMotion.actionUp || ev.action == AMotion.actionCancel
        let tip = !(hover || gone || up)
        let barrel = ev.buttons & (AMotion.buttonStylusPrimary | AMotion.buttonStylusSecondary) != 0
        let eraser = p.tool == AMotion.toolEraser
        var flags: UInt8 = 0
        if tip && !eraser { flags |= 0x01 }
        if barrel { flags |= 0x02 }
        if eraser && tip { flags |= 0x04 }
        if !gone { flags |= 0x08 } // in range
        let (x, y) = map(p, b)
        // Responsive pressure curve with a light-touch floor so gentle taps register immediately as clicks.
        let pNorm = pow(max(0.0, min(1.0, Double(p.pressure))), 0.6)
        let pressure: UInt16 = tip ? max(700, UInt16(pNorm * 4095.0)) : 0
        let deg = 180 / Double.pi
        let tx = Int8(clamping: Int((asin(sin(p.tilt) * sin(p.orientation))) * deg))
        let ty = Int8(clamping: Int((asin(-sin(p.tilt) * cos(p.orientation))) * deg))
        return Data([0x02, flags, UInt8(x & 0xFF), UInt8(x >> 8), UInt8(y & 0xFF), UInt8(y >> 8),
                     UInt8(pressure & 0xFF), UInt8(pressure >> 8), UInt8(bitPattern: tx), UInt8(bitPattern: ty)])
    }

    // MARK: - Descriptors

    private static let touchDescriptor: [UInt8] = {
        var d: [UInt8] = [0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x85, 0x01]   // Digitizer / Touch Screen, report 1
        for _ in 0..<maxContacts {
            d += [0x09, 0x22, 0xA1, 0x02,                                       // Finger, logical
                  0x09, 0x42, 0x09, 0x32, 0x09, 0x47,                           // Tip Switch, In Range, Confidence
                  0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x03, 0x81, 0x02,
                  0x75, 0x05, 0x95, 0x01, 0x81, 0x03,                           // padding
                  0x09, 0x51, 0x15, 0x00, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, // Contact ID
                  0x05, 0x01,                                                   // Generic Desktop
                  0x55, 0x0E, 0x65, 0x11,                                       // Unit Exponent (-2), Unit (cm)
                  0x15, 0x00, 0x26, 0xFF, 0x7F,                                 // Logical Min 0, Max 32767
                  0x35, 0x00, 0x46, 0x24, 0x0A,                                 // Physical Min 0, Max 25.96 cm
                  0x75, 0x10, 0x95, 0x01, 0x09, 0x30, 0x81, 0x02,               // X
                  0x46, 0x56, 0x06,                                             // Physical Max 16.22 cm
                  0x09, 0x31, 0x81, 0x02,                                       // Y
                  0x55, 0x00, 0x65, 0x00,                                       // Reset Unit
                  0x05, 0x0D, 0xC0]
        }
        d += [0x09, 0x54, 0x15, 0x00, 0x25, 0x0A, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02, // Contact Count
              0x09, 0x55, 0x25, 0x0A, 0xB1, 0x02,                                     // Contact Count Maximum (feature)
              0xC0]
        return d
    }()

    private static let penDescriptor: [UInt8] = [
        0x05, 0x0D, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x02,                         // Digitizer / Pen, report 2
        0x09, 0x20, 0xA1, 0x00,                                                 // Stylus, physical
        0x09, 0x42, 0x09, 0x44, 0x09, 0x45, 0x09, 0x32,                         // Tip, Barrel, Eraser, In Range
        0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x04, 0x81, 0x02,
        0x75, 0x04, 0x95, 0x01, 0x81, 0x03,                                     // padding
        0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x26, 0xFF, 0x7F, 0x75, 0x10, 0x95, 0x02, 0x81, 0x02, // X, Y
        0x05, 0x0D, 0x09, 0x30, 0x26, 0xFF, 0x0F, 0x75, 0x10, 0x95, 0x01, 0x81, 0x02,             // Tip Pressure
        0x09, 0x3D, 0x09, 0x3E, 0x15, 0xA6, 0x25, 0x5A, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02,       // X/Y Tilt
        0xC0, 0xC0,
    ]

    @available(macOS 15, *)
    private struct Delegate: HIDVirtualDeviceDelegate {
        func hidVirtualDevice(_ device: HIDVirtualDevice, receivedSetReportRequestOfType type: HIDReportType,
                              id: HIDReportID?, data: Data) async throws {}
        func hidVirtualDevice(_ device: HIDVirtualDevice, receivedGetReportRequestOfType type: HIDReportType,
                              id: HIDReportID?, maxSize: Int) async throws -> Data {
            Data([UInt8(VirtualDigitizer.maxContacts)])
        }
    }
}

enum NSScreenUnion {
    static func globalBounds() -> CGRect {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
    }
}
