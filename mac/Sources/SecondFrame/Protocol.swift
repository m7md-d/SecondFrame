import Foundation

/// Wire protocol. Every message: [u8 type][u32 BE length][payload]. See docs/PROTOCOL.md.
enum MessageType: UInt8 {
    case hello = 0x01            // tablet -> mac, JSON
    case configure = 0x02        // mac -> tablet, JSON
    case video = 0x03            // mac -> tablet, [u8 flags][u64 ptsMicros][annex-b]
    case requestKeyframe = 0x04  // tablet -> mac, empty
    case overlayConfig = 0x05    // mac -> tablet, JSON
    case authChallenge = 0x06    // mac -> tablet, [16B serverNonce]
    case authResponse = 0x07     // tablet -> mac, [16B clientNonce][32B hmac]
    case authOk = 0x08           // mac -> tablet, empty (all subsequent frames AES-256-GCM encrypted)
    case input = 0x10            // tablet -> mac, binary pointer event
    case ping = 0x20             // tablet -> mac, [u64 tabletMicros]
    case pong = 0x21             // mac -> tablet, [u64 tabletMicros][u64 macMicros]
}

struct VideoFlags {
    static let config: UInt8 = 0x01    // payload = codec parameter sets (VPS/SPS/PPS)
    static let keyframe: UInt8 = 0x02
}

struct Hello: Decodable {
    var version: Int
    var name: String
    var deviceId: String?
    var width: Int          // physical pixels (landscape)
    var height: Int
    var refreshRate: Double
    var xdpi: Double?
    var ydpi: Double?
    var codecs: [String]    // ["hevc", "avc"]
    var transport: String?  // "usb" | "wifi"
}

struct Configure: Encodable {
    var codec: String
    var width: Int
    var height: Int
    var fps: Int
    var bitrate: Int
}

struct OverlayConfig: Codable, Equatable {
    var enabled: Bool = false
    var showFps: Bool = true
    var showLatency: Bool = true
    var showRtt: Bool = false
    var showBitrate: Bool = false
    var showResolution: Bool = false
}

/// Android MotionEvent constants we care about.
enum AMotion {
    static let actionDown = 0, actionUp = 1, actionMove = 2, actionCancel = 3
    static let actionPointerDown = 5, actionPointerUp = 6
    static let actionHoverMove = 7, actionHoverEnter = 9, actionHoverExit = 10
    static let toolFinger = 1, toolStylus = 2, toolMouse = 3, toolEraser = 4
    static let buttonStylusPrimary = 0x20, buttonStylusSecondary = 0x40
}

struct InputPointer {
    var id: Int
    var tool: Int
    var x: Double         // normalized 0...1 across the video surface
    var y: Double
    var pressure: Double  // 0...1
    var tilt: Double      // radians, 0 = perpendicular
    var orientation: Double // radians
}

struct InputEvent {
    var action: Int
    var actionIndex: Int
    var buttons: Int
    var pointers: [InputPointer]

    var actionPointer: InputPointer? {
        pointers.indices.contains(actionIndex) ? pointers[actionIndex] : pointers.first
    }

    /// [u8 action][u8 actionIndex][u16 buttons][u8 count] then per pointer:
    /// [u8 id][u8 tool][f32 x][f32 y][f32 pressure][f32 tilt][f32 orientation]
    static func decode(_ d: Data) -> InputEvent? {
        var r = ByteReader(d)
        guard let action = r.u8(), let idx = r.u8(), let buttons = r.u16(), let count = r.u8() else { return nil }
        var ps: [InputPointer] = []
        for _ in 0..<count {
            guard let id = r.u8(), let tool = r.u8(), let x = r.f32(), let y = r.f32(),
                  let p = r.f32(), let t = r.f32(), let o = r.f32() else { return nil }
            ps.append(InputPointer(id: Int(id), tool: Int(tool), x: Double(x), y: Double(y),
                                   pressure: Double(p), tilt: Double(t), orientation: Double(o)))
        }
        return InputEvent(action: Int(action), actionIndex: Int(idx), buttons: Int(buttons), pointers: ps)
    }
}

struct ByteReader {
    private let data: Data
    private var pos: Int
    init(_ d: Data) { data = d; pos = d.startIndex }

    mutating func u8() -> UInt8? {
        guard pos < data.endIndex else { return nil }
        defer { pos += 1 }
        return data[pos]
    }
    mutating func u16() -> UInt16? {
        guard let a = u8(), let b = u8() else { return nil }
        return UInt16(a) << 8 | UInt16(b)
    }
    mutating func u32() -> UInt32? {
        guard let a = u16(), let b = u16() else { return nil }
        return UInt32(a) << 16 | UInt32(b)
    }
    mutating func u64() -> UInt64? {
        guard let a = u32(), let b = u32() else { return nil }
        return UInt64(a) << 32 | UInt64(b)
    }
    mutating func f32() -> Float? {
        guard let bits = u32() else { return nil }
        return Float(bitPattern: bits)
    }
}

extension Data {
    mutating func appendBE<T: FixedWidthInteger>(_ v: T) {
        var be = v.bigEndian
        Swift.withUnsafeBytes(of: &be) { append(contentsOf: $0) }
    }
}
