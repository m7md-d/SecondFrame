import AppKit
import CoreImage
import CryptoKit
import Foundation

/// Manages the 256-bit pre-shared pairing key, QR code generation, and per-session AES-256-GCM encryption.
enum PairingStore {
    private static let keyPref = "SecondFrame.pairingKey.v1"

    static func loadOrCreateKey() -> Data {
        if let b64 = UserDefaults.standard.string(forKey: keyPref),
           let data = Data(base64URL: b64), data.count == 32 {
            return data
        }
        return rotateKey()
    }

    @discardableResult
    static func rotateKey() -> Data {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let data = Data(bytes)
        UserDefaults.standard.set(data.base64URLString, forKey: keyPref)
        return data
    }

    static func pairingURI(port: UInt16) -> String {
        let key = loadOrCreateKey().base64URLString
        let ips = localIPv4Addresses().joined(separator: ",")
        let name = (Host.current().localizedName ?? "Mac")
            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "Mac"
        return "sf://pair?h=\(ips)&p=\(port)&k=\(key)&n=\(name)"
    }

    static func qrImage(for text: String, size: CGFloat = 220) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = size / max(output.extent.width, 1)
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: transformed)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }

    static func localIPv4Addresses() -> [String] {
        var addrs: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let p = ptr {
            defer { ptr = p.pointee.ifa_next }
            let flags = Int32(p.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0,
                  let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                let ifName = String(cString: p.pointee.ifa_name)
                if !ip.hasPrefix("169.254."), !addrs.contains(ip) {
                    // Put primary Wi-Fi/Ethernet (en*) first, then VPN/other interfaces
                    if ifName.hasPrefix("en") { addrs.insert(ip, at: 0) } else { addrs.append(ip) }
                }
            }
        }
        return addrs
    }
}

/// Per-session AES-256-GCM cipher with separate send/receive keys and monotonic 64-bit sequence nonces.
final class SessionCipher {
    private let sendKey: SymmetricKey
    private let recvKey: SymmetricKey
    private var sendSeq: UInt64 = 0
    private var recvSeq: UInt64 = 0
    private let sendLock = NSLock()
    private let recvLock = NSLock()

    init(psk: Data, serverNonce: Data, clientNonce: Data) {
        sendKey = Self.deriveKey(psk: psk, s: serverNonce, c: clientNonce, label: "sf-m2t")
        recvKey = Self.deriveKey(psk: psk, s: serverNonce, c: clientNonce, label: "sf-t2m")
    }

    private static func deriveKey(psk: Data, s: Data, c: Data, label: String) -> SymmetricKey {
        var h = SHA256()
        h.update(data: psk)
        h.update(data: s)
        h.update(data: c)
        h.update(data: Data(label.utf8))
        return SymmetricKey(data: Data(h.finalize()))
    }

    static func computeAuthTag(psk: Data, serverNonce: Data, clientNonce: Data) -> Data {
        var mac = HMAC<SHA256>(key: SymmetricKey(data: psk))
        mac.update(data: serverNonce)
        mac.update(data: clientNonce)
        return Data(mac.finalize())
    }

    static func randomBytes(_ count: Int) -> Data {
        var b = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &b)
        return Data(b)
    }

    private static func nonce(seq: UInt64) -> AES.GCM.Nonce {
        var raw = Data(count: 12)
        var be = seq.bigEndian
        Swift.withUnsafeBytes(of: &be) { raw.replaceSubrange(4..<12, with: $0) }
        return try! AES.GCM.Nonce(data: raw)
    }

    /// Returns ciphertext || 16-byte GCM tag.
    func encrypt(_ plaintext: Data) throws -> Data {
        sendLock.lock()
        let seq = sendSeq
        sendSeq &+= 1
        sendLock.unlock()
        let sealed = try AES.GCM.seal(plaintext, using: sendKey, nonce: Self.nonce(seq: seq))
        var out = Data(capacity: sealed.ciphertext.count + 16)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    func decrypt(_ combined: Data) throws -> Data {
        guard combined.count >= 16 else { throw CryptoKitError.authenticationFailure }
        recvLock.lock()
        let seq = recvSeq
        recvSeq &+= 1
        recvLock.unlock()
        let ctEnd = combined.endIndex - 16
        let box = try AES.GCM.SealedBox(nonce: Self.nonce(seq: seq),
                                        ciphertext: combined[combined.startIndex..<ctEnd],
                                        tag: combined[ctEnd..<combined.endIndex])
        return try AES.GCM.open(box, using: recvKey)
    }
}

extension Data {
    var base64URLString: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL: String) {
        var s = base64URL
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem > 0 { s.append(String(repeating: "=", count: 4 - rem)) }
        self.init(base64Encoded: s)
    }
}
