import Foundation
import Network
import SparkMobile

/// The iPhones and iPads that are plugged into this Mac.
protocol CableMux: Sendable {
    func devices(on queue: DispatchQueue, _ done: @escaping @Sendable ([Int]) -> Void)
    /// A connection to a port on the device, or nil when nothing listens there.
    func connect(_ device: Int, port: UInt16, on queue: DispatchQueue, _ done: @escaping @Sendable (NWConnection?) -> Void)
}

/// Keeps a few connections to each plugged-in device, while Spark is open there.
/// What the device sends through one goes to the server of this Mac, as if it came over the network.
final class PersonalCable: @unchecked Sendable {
    /// Waiting connections per device.
    static let spare = 2

    private let queue = DispatchQueue(label: "spark.personal.cable")
    private let mux: any CableMux
    private let serverPort, devicePort: UInt16
    // Everything below only on the queue.
    private var timer: (any DispatchSourceTimer)?
    private var count = [Int: Int]()
    private var idle = [ObjectIdentifier: NWConnection]()
    private var tunnels = [ObjectIdentifier: CableTunnel]()
    private var isStopped = false

    init(_ mux: any CableMux, serverPort: UInt16, devicePort: UInt16 = MacShare.cablePort, every: TimeInterval = 2) {
        (self.mux, self.serverPort, self.devicePort) = (mux, serverPort, devicePort)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: every, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.look() }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        queue.async { [self] in
            isStopped = true
            timer?.cancel()
            timer = nil
            for connection in idle.values { connection.cancel() }
            idle = [:]
            for tunnel in Array(tunnels.values) { tunnel.end() }
        }
    }

    private func look() {
        mux.devices(on: queue) { [weak self] devices in
            for device in devices { self?.fill(device) }
        }
    }

    private func fill(_ device: Int) {
        while !isStopped, count[device, default: 0] < Self.spare {
            count[device, default: 0] += 1
            mux.connect(device, port: devicePort, on: queue) { [weak self] connection in
                guard let self else { connection?.cancel(); return }
                guard let connection, !isStopped else {
                    connection?.cancel()
                    count[device, default: 1] -= 1
                    return
                }
                wait(connection, device)
            }
        }
    }

    private func wait(_ connection: NWConnection, _ device: Int) {
        let id = ObjectIdentifier(connection)
        idle[id] = connection
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            count[device, default: 1] -= 1
            // Spark was left on the device, or the cable was pulled. The next look tries again.
            guard idle.removeValue(forKey: id) != nil, error == nil, data?.isEmpty == false else { return connection.cancel() }
            let server = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: serverPort)!, using: .tcp)
            let tunnel = CableTunnel(connection, server, queue: queue) { [weak self] in self?.tunnels[id] = nil }
            tunnels[id] = tunnel
            server.start(queue: queue)
            tunnel.pass(connection, data, isComplete, nil)
            tunnel.read(server)
            fill(device)
        }
    }
}

/// `usbmuxd` of macOS, which Finder and Xcode use to talk to devices. Apple does not describe it;
/// a message is four little-endian numbers (length, version 1, type 8, tag) and a property list.
struct UsbMux: CableMux {
    var path = "/var/run/usbmuxd"

    func devices(on queue: DispatchQueue, _ done: @escaping @Sendable ([Int]) -> Void) {
        ask(["MessageType": "ListDevices"], on: queue) { connection, answer in
            connection?.cancel()
            done(Self.plugged(answer))
        }
    }

    func connect(_ device: Int, port: UInt16, on queue: DispatchQueue, _ done: @escaping @Sendable (NWConnection?) -> Void) {
        // The port is given in the byte order of the network.
        ask(["MessageType": "Connect", "DeviceID": device, "PortNumber": Int(port.bigEndian)], on: queue) { connection, answer in
            guard Self.isConnected(answer) else {
                connection?.cancel()
                return done(nil)
            }
            done(connection)
        }
    }

    static func packet(_ message: [String: Any]) -> Data? {
        var message = message
        (message["ClientVersionString"], message["ProgName"]) = ("Spark", "Spark")
        guard let body = try? PropertyListSerialization.data(fromPropertyList: message, format: .xml, options: 0) else { return nil }
        var data = Data()
        for number in [UInt32(16 + body.count), 1, 8, 1] { withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) } }
        return data + body
    }

    /// The length of the property list behind a head of 16 bytes.
    static func length(_ head: Data) -> Int? {
        guard head.count == 16 else { return nil }
        let length = head.prefix(4).reversed().reduce(0) { $0 << 8 | Int($1) } - 16
        return (1...(1 << 20)).contains(length) ? length : nil
    }

    private static func values(_ body: Data?) -> [String: Any] {
        body.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
    }

    /// Only those on a cable: the same list holds devices that Finder sees over the network.
    static func plugged(_ body: Data?) -> [Int] {
        (values(body)["DeviceList"] as? [[String: Any]] ?? []).compactMap { device in
            (device["Properties"] as? [String: Any])?["ConnectionType"] as? String == "USB" ? device["DeviceID"] as? Int : nil
        }
    }

    static func isConnected(_ body: Data?) -> Bool { values(body)["Number"] as? Int == 0 }

    /// One question. The connection is handed on, because after `Connect` it leads to the device.
    private func ask(_ message: [String: Any], on queue: DispatchQueue, _ done: @escaping @Sendable (NWConnection?, Data?) -> Void) {
        guard let packet = Self.packet(message) else { return done(nil, nil) }
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        let once = Once(done)
        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .waiting:
                connection.cancel()
                once.call(nil, nil)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) {
            guard !once.isDone else { return }
            connection.cancel()
            once.call(nil, nil)
        }
        connection.send(content: packet, completion: .contentProcessed { _ in })
        connection.receive(minimumIncompleteLength: 16, maximumLength: 16) { head, _, _, _ in
            guard let length = head.flatMap(Self.length) else {
                connection.cancel()
                return once.call(nil, nil)
            }
            connection.receive(minimumIncompleteLength: length, maximumLength: length) { body, _, _, _ in
                once.call(connection, body)
            }
        }
    }

    /// Only on the queue.
    private final class Once: @unchecked Sendable {
        private var done: (@Sendable (NWConnection?, Data?) -> Void)?
        var isDone: Bool { done == nil }
        init(_ done: @escaping @Sendable (NWConnection?, Data?) -> Void) { self.done = done }

        func call(_ connection: NWConnection?, _ body: Data?) {
            guard let done else { return }
            self.done = nil
            done(connection, body)
        }
    }
}
