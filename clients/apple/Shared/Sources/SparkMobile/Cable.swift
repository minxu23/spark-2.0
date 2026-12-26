import Foundation
import Network

/// Spark Personal over the cable. The system of the Mac can reach a port on a plugged-in iPhone or iPad,
/// but nothing on the device can reach the Mac. So the Mac dials in and keeps a few connections waiting,
/// and the device sends its requests back through them.
///
/// Nothing of the protocol changes: the same TLS with the certificate of the QR code and the same credential
/// go from one end to the other, and whoever sits in between sees only that.

/// Two connections that are one: what arrives at either is sent on to the other. Everything happens on the queue.
public final class CableTunnel: @unchecked Sendable {
    private let first, second: NWConnection
    private let queue: DispatchQueue
    private var finished = 0
    private var ended: (@Sendable () -> Void)?

    public init(_ first: NWConnection, _ second: NWConnection, queue: DispatchQueue, ended: @escaping @Sendable () -> Void) {
        (self.first, self.second, self.queue, self.ended) = (first, second, queue, ended)
    }

    public func read(_ from: NWConnection) {
        from.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [self] data, _, isComplete, error in
            pass(from, data, isComplete, error)
        }
    }

    /// Also for what was received before the two were put together.
    public func pass(_ from: NWConnection, _ data: Data?, _ isComplete: Bool, _ error: NWError?) {
        guard error == nil else { return end() }
        let other = from === first ? second : first
        if isComplete {
            other.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [self] _ in
                finished += 1
                if finished == 2 { end() } else { queue.asyncAfter(deadline: .now() + 10) { [self] in end() } }
            })
        } else {
            other.send(content: data, completion: .contentProcessed { [self] error in
                if error == nil { read(from) } else { end() }
            })
        }
    }

    public func end() {
        guard let ended else { return }
        self.ended = nil
        first.cancel()
        second.cancel()
        ended()
    }
}

/// The side of the iPhone and iPad. Both ports are reached only from the device itself; what comes over the cable counts as that.
public final class CableLink: @unchecked Sendable {
    /// The most connections of a Mac that wait.
    static let most = 4

    private let queue = DispatchQueue(label: "spark.cable")
    private let port: UInt16
    // Everything below only on the queue.
    private var outer, inner: NWListener?
    private var innerPort: UInt16 = 0
    private var idle = [NWConnection]()
    private var tunnels = [ObjectIdentifier: CableTunnel]()
    private var arrived: (@Sendable () -> Void)?

    public init(port: UInt16 = MacShare.cablePort) { self.port = port }

    /// Where the Mac is reached over the cable, while one of its connections waits.
    public var address: URL? {
        queue.sync { idle.isEmpty || innerPort == 0 ? nil : URL(string: "https://127.0.0.1:\(innerPort)") }
    }

    /// The port that the Mac dials, once it is open.
    var openPort: UInt16 { queue.sync { outer?.port?.rawValue ?? 0 } }

    /// May be asked again at any time. `arrived` is told when a Mac is there that was not there before.
    public func start(arrived: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            self.arrived = arrived
            if outer == nil {
                outer = listen(port, ready: { _ in }, failed: { [weak self] in self?.outer = nil }) { [weak self] in self?.wait($0) }
            }
            if inner == nil {
                inner = listen(0, ready: { [weak self] in self?.innerPort = $0 }, failed: { [weak self] in
                    self?.inner = nil
                    self?.innerPort = 0
                }) { [weak self] in self?.take($0) }
            }
        }
    }

    public func stop() {
        queue.async { [self] in
            outer?.cancel()
            inner?.cancel()
            (outer, inner, innerPort, arrived) = (nil, nil, 0, nil)
            for connection in idle { connection.cancel() }
            idle = []
            for tunnel in Array(tunnels.values) { tunnel.end() }
        }
    }

    private func listen(_ port: UInt16, ready: @escaping @Sendable (UInt16) -> Void, failed: @escaping @Sendable () -> Void,
                        take: @escaping @Sendable (NWConnection) -> Void) -> NWListener? {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!) else { return nil }
        listener.stateUpdateHandler = { [weak listener] state in
            switch state {
            case .ready: ready(listener?.port?.rawValue ?? 0)
            case .failed, .waiting:
                listener?.cancel()
                failed()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            // The system shows the listener on every address, so who is at the other end is looked at as well.
            guard let self, Self.isOwn(connection.endpoint) else { return connection.cancel() }
            connection.start(queue: queue)
            take(connection)
        }
        listener.start(queue: queue)
        return listener
    }

    static func isOwn(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return address.rawValue.first == 127
        case .ipv6(let address): return address.isLoopback || address.isIPv4Mapped && address.rawValue.dropFirst(12).first == 127
        default: return false
        }
    }

    /// A connection of the Mac. It says nothing before it was asked, but it may go away.
    private func wait(_ connection: NWConnection) {
        guard idle.count < Self.most else { return connection.cancel() }
        let isNew = idle.isEmpty && tunnels.isEmpty
        idle.append(connection)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            if let tunnel = tunnels[ObjectIdentifier(connection)] { return tunnel.pass(connection, data, isComplete, error) }
            idle.removeAll { $0 === connection }
            connection.cancel()
        }
        if isNew { arrived?() }
    }

    /// A request of this device. It goes to the Mac through the connection that came last, which is the most likely to live.
    private func take(_ connection: NWConnection) {
        guard let cable = idle.popLast() else { return connection.cancel() }
        let id = ObjectIdentifier(cable)
        let tunnel = CableTunnel(cable, connection, queue: queue) { [weak self] in self?.tunnels[id] = nil }
        tunnels[id] = tunnel
        tunnel.read(connection)
    }
}
