import Foundation

/// Asks the person's own Mac for its library. Which operations there are is said by `MacShare`.
public actor MacClient {
    public nonisolated let route: ServiceRoute
    private let token: String
    private let send: SparkTransport.Send
    private let own: ReadingClient
    /// The address that answered last. Only `status` looks for another one, because it alone is quick to give up.
    private var preferred = 0

    public init(route: ServiceRoute, token: String, send: @escaping SparkTransport.Send = SparkTransport.send) {
        (self.route, self.token, self.send) = (route, token, send)
        own = ReadingClient(route: route, token: token, send: send)
    }

    /// Whether this device may read, and at which address the Mac is now.
    public func status() async throws -> PairingStatus {
        var problem = ReadingProblem.unreachable
        for index in (0..<route.addresses.count).map({ (preferred + $0) % route.addresses.count }) {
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
                case .lost, .certificate: problem = failure
                default: throw failure
                }
            }
        }
        throw problem
    }

    public func leave() async throws { try await own.leave() }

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
        let request = try ReadingClient.request(operation, at: route.addresses[index], bearer: token, payload: payload)
        let answer = try await send(request, route.certificate, .init(idle: idle, total: total))
        try Task.checkCancellation()
        return answer
    }
}
