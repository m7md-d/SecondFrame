import Foundation
import Network

/// One framed, bidirectional connection to a tablet (accepted or initiated).
final class FramedConnection {
    let connection: NWConnection
    var onMessage: ((MessageType, Data) -> Void)?
    var onClose: (() -> Void)?

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var _pendingBytes = 0
    private var closed = false
    private var cipher: SessionCipher?

    var description: String { "\(connection.endpoint)" }

    /// True when the peer is on localhost (USB via `adb reverse`).
    var isLoopback: Bool {
        let ep = "\(connection.endpoint)"
        return ep.hasPrefix("127.0.0.1:") || ep.hasPrefix("::1.") || ep.hasPrefix("[::1]:") || ep.hasPrefix("::ffff:127.0.0.1:")
    }

    func enableEncryption(_ cipher: SessionCipher) {
        lock.lock()
        self.cipher = cipher
        lock.unlock()
    }

    /// Bytes handed to the kernel but not yet acknowledged as processed. Used for back-pressure.
    var pendingBytes: Int { lock.lock(); defer { lock.unlock() }; return _pendingBytes }

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: Log.info("Connection ready: \(self?.description ?? "")")
            case .failed(let e): Log.info("Connection failed: \(e)"); self?.close()
            case .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        readHeader()
    }

    func send(_ type: MessageType, _ payload: Data = Data()) {
        lock.lock()
        let activeCipher = cipher
        lock.unlock()
        let body: Data
        if let activeCipher {
            guard let enc = try? activeCipher.encrypt(payload) else { close(); return }
            body = enc
        } else {
            body = payload
        }
        var msg = Data(capacity: body.count + 5)
        msg.append(type.rawValue)
        msg.appendBE(UInt32(body.count))
        msg.append(body)
        let n = msg.count
        lock.lock(); _pendingBytes += n; lock.unlock()
        connection.send(content: msg, completion: .contentProcessed { [weak self] _ in
            guard let self else { return }
            self.lock.lock(); self._pendingBytes -= n; self.lock.unlock()
        })
    }

    func close() {
        lock.lock()
        if closed { lock.unlock(); return }
        closed = true
        lock.unlock()
        connection.cancel()
        onClose?()
    }

    private func readHeader() {
        connection.receive(minimumIncompleteLength: 5, maximumLength: 5) { [weak self] data, _, complete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == 5 else { self.close(); return }
            var r = ByteReader(data)
            let rawType = r.u8()!, len = Int(r.u32()!)
            guard len <= 16 * 1024 * 1024 else { self.close(); return }
            if len == 0 {
                self.dispatch(rawType, Data())
                if complete { self.close() } else { self.readHeader() }
            } else {
                self.readBody(rawType, len)
            }
        }
    }

    private func readBody(_ rawType: UInt8, _ len: Int) {
        connection.receive(minimumIncompleteLength: len, maximumLength: len) { [weak self] data, _, complete, error in
            guard let self else { return }
            guard error == nil, let data, data.count == len else { self.close(); return }
            self.dispatch(rawType, data)
            if complete { self.close() } else { self.readHeader() }
        }
    }

    private func dispatch(_ rawType: UInt8, _ data: Data) {
        guard let t = MessageType(rawValue: rawType) else { return }
        lock.lock()
        let activeCipher = cipher
        lock.unlock()
        if let activeCipher {
            guard let plain = try? activeCipher.decrypt(data) else {
                Log.info("Decrypt failed for message \(t) — closing connection")
                close()
                return
            }
            onMessage?(t, plain)
        } else {
            onMessage?(t, data)
        }
    }
}

enum NetworkParams {
    static func tcp() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let p = NWParameters(tls: nil, tcp: tcp)
        p.allowLocalEndpointReuse = true
        p.serviceClass = .interactiveVideo
        return p
    }
}

struct DiscoveredTablet: Identifiable, Equatable {
    var name: String
    var endpoint: NWEndpoint
    var id: String { name }
}

/// Listens for tablets: USB (via `adb reverse`, i.e. 127.0.0.1) and Wi-Fi/LAN (advertised over Bonjour).
/// Also browses for tablets advertising `_secondframe-tab._tcp` so the Mac can initiate connections too.
final class Server {
    static let serviceType = "_secondframe._tcp"
    static let tabletServiceType = "_secondframe-tab._tcp"
    let queue = DispatchQueue(label: "sf.net", qos: .userInteractive)
    var onConnection: ((FramedConnection) -> Void)?
    var onDiscoveredTablets: (([DiscoveredTablet]) -> Void)?
    private var listener: NWListener?
    private var browser: NWBrowser?

    func stop() {
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
    }

    func start(port: UInt16) throws {
        stop()
        let l = try NWListener(using: NetworkParams.tcp(), on: NWEndpoint.Port(rawValue: port)!)
        l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: Server.serviceType)
        l.stateUpdateHandler = { state in
            switch state {
            case .ready: Log.info("Listening on TCP \(port) (Bonjour \(Server.serviceType))")
            case .failed(let e): Log.info("Listener failed: \(e)")
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            let fc = FramedConnection(c, queue: self.queue)
            self.onConnection?(fc)
        }
        l.start(queue: queue)
        listener = l

        let b = NWBrowser(for: .bonjour(type: Server.tabletServiceType, domain: nil), using: NetworkParams.tcp())
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let list: [DiscoveredTablet] = results.compactMap { r in
                if case .service(let name, _, _, _) = r.endpoint {
                    return DiscoveredTablet(name: name, endpoint: r.endpoint)
                }
                return nil
            }
            self?.onDiscoveredTablets?(list)
        }
        b.start(queue: queue)
        browser = b
    }

    /// Outgoing connection: used when the tablet hosts the network (hotspot) or listens over Wi-Fi.
    func connect(host: String, port: UInt16) {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: NetworkParams.tcp())
        onConnection?(FramedConnection(c, queue: queue))
    }

    func connect(endpoint: NWEndpoint) {
        let c = NWConnection(to: endpoint, using: NetworkParams.tcp())
        onConnection?(FramedConnection(c, queue: queue))
    }
}
