import Foundation

/// Asks the person's own Mac for its library. Which operations there are is said by `MacShare`.
public actor MacClient {
    public nonisolated let route: ServiceRoute
    private let token: String
    private let send: SparkTransport.Send
    private let own: ReadingClient
    /// The address that answered last. Only `status` looks for another one, because it alone is quick to give up.
    private var preferred = 0
    /// Where the Mac is reached over a cable. It comes before the addresses of the network.
    private var cable: URL?
    /// Where the Mac is reached from another network. It comes after the others, for at home they are nearer.
    private var far: URL?
    private var addresses: [URL] { (cable.map { [$0] } ?? []) + route.addresses + (far.map { [$0] } ?? []) }

    public init(route: ServiceRoute, token: String, far: URL? = nil, farFirst: Bool = false, send: @escaping SparkTransport.Send = SparkTransport.send) {
        (self.route, self.token, self.far, self.send) = (route, token, far, send)
        if farFirst, far != nil { preferred = route.addresses.count }
        own = ReadingClient(route: route, token: token, send: send)
    }

    public var isByCable: Bool { cable != nil && preferred == 0 }
    public var isByFar: Bool { far != nil && preferred == addresses.count - 1 }

    /// What the Mac said in its last answer. The address in use stays in use, unless it is the one that is gone.
    public func take(far new: URL?) {
        if new == nil, isByFar { preferred = 0 }
        far = new
    }

    /// Before `status`. A cable is tried first whenever there is one.
    public func take(cable new: URL?) {
        if cable != nil || new != nil { preferred = 0 }
        cable = new
    }

    /// Whether this device may read, and at which address the Mac is now.
    public func status() async throws -> PairingStatus {
        var problem = ReadingProblem.unreachable
        let count = addresses.count
        for index in (0..<count).map({ (preferred + $0) % count }) {
            do {
                let (data, response) = try await ask("pair_status", [:], at: index, idle: 8, total: 20)
                let status: PairingStatus = try ReadingClient.decode(data, response)
                guard status.service == ServiceMode.personal.rawValue else { throw ReadingProblem.wrongService }
                preferred = index
                return status
            } catch let failure as ReadingProblem {
                switch failure {
                case .unreachable: continue
                // Another computer may have that address in this network.
                // Nor is what was plugged into over a cable: that may be another Mac.
                case .lost, .certificate: if cable == nil || index != 0 { problem = failure }
                default: throw failure
                }
            }
        }
        throw problem
    }

    /// Over the cable when there is one, otherwise over the network.
    public func leave() async throws {
        if cable != nil {
            do {
                struct Left: Decodable {}
                let (data, response) = try await ask("pair_leave", [:], at: 0, idle: 8, total: 20)
                let _: Left = try ReadingClient.decode(data, response)
                return
            } catch ReadingProblem.unreachable {} catch ReadingProblem.lost {} catch ReadingProblem.certificate {}
        }
        try await own.leave()
    }

    public func call<T: Decodable & Sendable>(_ operation: String, _ payload: [String: any Sendable] = [:]) async throws -> T {
        // The Mac may load pictures from the web before it answers.
        let (data, response) = try await ask(operation, payload, at: preferred, idle: 180, total: 600)
        return try ReadingClient.decode(data, response)
    }

    /// The bytes of a part of a file.
    public func data(_ operation: String, _ payload: [String: any Sendable]) async throws -> Data {
        let (data, response) = try await ask(operation, payload, at: preferred, idle: 60, total: 600)
        guard response.statusCode == 200 else {
            struct Nothing: Decodable {}
            let _: Nothing = try ReadingClient.decode(data, response)
            throw ReadingProblem.unreadable
        }
        return data
    }

    private func ask(_ operation: String, _ payload: [String: any Sendable], at index: Int, idle: TimeInterval, total: TimeInterval) async throws -> (Data, HTTPURLResponse) {
        let request = try ReadingClient.request(operation, at: addresses[index], bearer: token, payload: payload)
        let answer = try await send(request, route.certificate, .init(idle: idle, total: total))
        try Task.checkCancellation()
        return answer
    }
}
