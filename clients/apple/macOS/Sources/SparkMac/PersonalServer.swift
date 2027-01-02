import Foundation
import Network
import SparkCore
import SparkMobile

/// Answers the devices of the person in the local network. It knows just enough of HTTP for them: one request, one answer, and the connection ends.
/// Nothing is answered without the certificate of the QR code, and nothing is read before the credential was looked at.
final class PersonalServer: @unchecked Sendable {
    struct Request: Sendable {
        let operation, bearer: String
        let body: Data
    }

    struct Reply: Sendable {
        var status = 200
        var body = Data()
        var isFile = false

        static func value(_ value: some Encodable) throws -> Self { .init(body: try JSONEncoder().encode(value)) }
        static func refusal(_ status: Int, _ reason: String, expired: Bool = false) -> Self {
            struct Words: Encodable { let error: String; let expired: Bool? }
            return .init(status: status, body: (try? JSONEncoder().encode(Words(error: reason, expired: expired ? true : nil))) ?? Data())
        }
    }

    enum State: Equatable, Sendable { case ready(UInt16), failed(isTaken: Bool), stopped }
    typealias Answer = @Sendable (Request) async -> Reply

    static let longestHead = 16 * 1024, longestBody = 3 * 1024 * 1024, most = 24

    private let queue = DispatchQueue(label: "spark.personal")
    private let listener: NWListener
    private let answer: Answer
    /// Only on the queue.
    private var open = [ObjectIdentifier: NWConnection]()

    init(_ identity: PersonalIdentity, port: UInt16, tell: @escaping @Sendable (State) -> Void, answer: @escaping Answer) throws {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        (tcp.enableKeepalive, tcp.connectionTimeout) = (true, 10)
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        // Listening for both versions, connections to the address of Tailscale arrive but never complete (tried on macOS, 2027-01-02).
        // Every address that a device is given is IPv4, and a `.local` name has one too.
        (parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        listener = try NWListener(using: parameters, on: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
        self.answer = answer
        listener.stateUpdateHandler = { [listener] state in
            switch state {
            case .ready: tell(.ready(listener.port?.rawValue ?? port))
            case .failed(let error), .waiting(let error):
                listener.cancel()
                tell(.failed(isTaken: error == .posix(.EADDRINUSE)))
            case .cancelled: tell(.stopped)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] in self?.take($0) }
        listener.start(queue: queue)
    }

    func stop() {
        listener.stateUpdateHandler = nil
        listener.cancel()
        queue.async { [self] in
            for connection in open.values { connection.cancel() }
            open = [:]
        }
    }

    private func take(_ connection: NWConnection) {
        guard open.count < Self.most else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        open[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.open[id] = nil
            default: break
            }
        }
        connection.start(queue: queue)
        // Whoever connects and says nothing does not keep a place.
        let late = Task {
            guard (try? await Task.sleep(for: .seconds(20))) != nil else { return }
            connection.cancel()
        }
        read(connection, Data(), late)
    }

    private func read(_ connection: NWConnection, _ sofar: Data, _ late: Task<Void, Never>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return connection.cancel() }
            let all = sofar + (data ?? Data())
            switch Self.parse(all) {
            case .request(let request):
                late.cancel()
                Task {
                    // The system must not put Spark to sleep in the middle of an answer.
                    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Spark Personal")
                    let reply = await self.answer(request)
                    self.queue.async { self.send(reply, on: connection) }
                    ProcessInfo.processInfo.endActivity(activity)
                }
            case .refused(let status):
                late.cancel()
                send(.refusal(status, "invalid_request"), on: connection)
            case .incomplete:
                if isComplete { connection.cancel() } else { read(connection, all, late) }
            }
        }
    }

    enum Parsed { case request(Request), refused(Int), incomplete }

    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > longestHead ? .refused(431) : .incomplete }
        guard end.lowerBound - data.startIndex <= longestHead, let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .refused(431) }
        let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
        guard first.count == 3, first[0] == "POST", first[2].hasPrefix("HTTP/1."), let operation = first[1].wholeMatch(of: /\/v1\/([a-z_]{1,40})/)?.1 else { return .refused(404) }
        var fields = [String: String]()
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { return .refused(400) }
            let name = line[..<colon].lowercased()
            // Two lengths would leave open which one counts.
            guard fields[name] == nil || name != "content-length" else { return .refused(400) }
            fields[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["transfer-encoding"] == nil, let words = fields["content-length"], words.allSatisfy(\.isASCII), let length = Int(words), length >= 0 else { return .refused(411) }
        guard length <= longestBody else { return .refused(413) }
        // A web page that is open in some browser cannot send this field without being allowed to.
        guard let bearer = fields["authorization"]?.wholeMatch(of: /Bearer ([A-Za-z0-9_-]{16,128})/)?.1 else { return .refused(401) }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        return .request(Request(operation: String(operation), bearer: String(bearer), body: Data(body.prefix(length))))
    }

    private func send(_ reply: Reply, on connection: NWConnection) {
        let head = "HTTP/1.1 \(reply.status) \(reply.status == 200 ? "OK" : "Refused")\r\nContent-Type: \(reply.isFile ? "application/octet-stream" : "application/json")\r\n"
            + "Content-Length: \(reply.body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + reply.body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            // The other side closes first. Seeing that frees its place at once, for a device asks many times in a row.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in connection.cancel() }
            // This is only for one that does not.
            self.queue.asyncAfter(deadline: .now() + 5) { connection.cancel() }
        })
    }
}
