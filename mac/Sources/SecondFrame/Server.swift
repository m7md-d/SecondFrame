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

    var description: String { "\(connection.endpoint)" }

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
        var msg = Data(capacity: payload.count + 5)
        msg.append(type.rawValue)
        msg.appendBE(UInt32(payload.count))
        msg.append(payload)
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
        if let t = MessageType(rawValue: rawType) { onMessage?(t, data) }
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

/// Listens for tablets: USB (via `adb reverse`, i.e. 127.0.0.1) and Wi-Fi/LAN (advertised over Bonjour).
final class Server {
    static let serviceType = "_secondframe._tcp"
    let queue = DispatchQueue(label: "sf.net", qos: .userInteractive)
    var onConnection: ((FramedConnection) -> Void)?
    private var listener: NWListener?

    func start(port: UInt16) throws {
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
    }

    /// Outgoing connection: used when the tablet hosts the network (hotspot) and listens itself.
    func connect(host: String, port: UInt16) {
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: NetworkParams.tcp())
        onConnection?(FramedConnection(c, queue: queue))
    }
}
