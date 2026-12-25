import Foundation
import SparkCore
@testable import SparkMobile

/// A service that answers from memory. `pause` steps end when the test says so.
actor FakeService {
    struct Call: Sendable { let operation, bearer: String; let body: Data }

    static let code = String(repeating: "c", count: 43)
    static let certificate = String(repeating: "0f", count: 32)

    var state = "waiting"
    /// Seconds from now until a waiting request ends.
    var wait = 300
    var down = false, loseRedeem = false, slowRedeem = false, revoked = Set<String>(), known = Set<String>()
    var kind = "team"
    /// Documents that the service refuses without ending the device.
    var refused = Set<String>()
    /// This credential still waits, whatever the others may do.
    var waitingOnly = ""
    var closed: String?
    var statusError: (Int, String)?
    var shelfPages = [String: [String: Any]]()
    var documents = [String: [String: Any]]()
    var contents = [String: [String: Any]]()
    /// Fields that a newer service adds to its capabilities, and its answers to other operations.
    var abilities = [String: Any]()
    var answers = [String: [String: Any]]()
    /// Answers by operation and cursor.
    var pages = [String: [String: [String: Any]]]()
    /// Operations that arrive while their reply does not, and operations that the service refuses.
    var lost = Set<String>(), slow = Set<String>(), refusals = [String: (Int, String)]()
    /// Answers that a test makes up from what is asked. Nil leaves it to the rest.
    var answering: (@Sendable (_ operation: String, _ input: [String: Any]) -> Reply?)?
    enum Reply { case value([String: Any]), refusal(Int, String), lost }
    private(set) var calls = [Call]()
    var operations: [String] { calls.map(\.operation) }

    func set(_ change: @Sendable (isolated FakeService) -> Void) { change(self) }

    nonisolated var send: SparkTransport.Send {
        { request, _, _ in try await self.answer(request) }
    }

    private func answer(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard !down else { throw ReadingProblem.unreachable }
        let operation = request.url!.lastPathComponent
        let bearer = String(request.value(forHTTPHeaderField: "Authorization")!.dropFirst("Bearer ".count))
        let body = request.httpBody ?? Data()
        calls.append(Call(operation: operation, bearer: bearer, body: body))
        let input = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
        func reply(_ status: Int, _ value: [String: Any]) throws -> (Data, HTTPURLResponse) {
            (try JSONSerialization.data(withJSONObject: value),
             HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        if operation == "redeem" {
            let token = input["next"] as! String
            if let statusError { return try reply(statusError.0, ["error": statusError.1]) }
            known.insert(token)
            // The request has arrived, but its reply takes until the phone gives up.
            if slowRedeem { try await Task.sleep(for: .seconds(30)) }
            if loseRedeem { loseRedeem = false; down = true; throw ReadingProblem.lost }
            return try reply(200, ["id": "phone", "token": token, "expires": soon, "state": "waiting", "digits": "4821", "service": kind])
        }
        guard known.contains(bearer), !revoked.contains(bearer) else { return try reply(403, ["error": "access_denied"]) }
        if closed == "device_expired" { return try reply(403, ["error": "access_denied", "expired": true]) }
        if let closed { return try reply(403, ["error": operation == "pair_status" ? "access_denied" : closed]) }
        if slow.contains(operation) { try await Task.sleep(for: .milliseconds(50)) }
        if lost.contains(operation) { throw ReadingProblem.lost }
        if let refusal = refusals[operation] { return try reply(refusal.0, ["error": refusal.1]) }
        switch answering?(operation, input) {
        case .value(let value): return try reply(200, value)
        case .refusal(let status, let reason): return try reply(status, ["error": reason])
        case .lost: throw ReadingProblem.lost
        case nil: break
        }
        let state = bearer == waitingOnly ? "waiting" : state
        switch operation {
        case "pair_status":
            var value: [String: Any] = ["id": "phone", "state": state, "expires": state == "allowed" ? Self.later : soon, "service": kind]
            if state == "waiting" { value["digits"] = "4821" }
            return try reply(200, value)
        case "pair_leave":
            revoked.insert(bearer)
            return try reply(200, ["revoked": true])
        case "capabilities":
            let basic: [String: Any] = ["version": 1, "workspace": "synthetic", "service": kind, "member": "owner", "role": "owner",
                                        "paired": true, "episode": true, "remaining": 1, "reading": true]
            return try reply(200, basic.merging(abilities) { $1 })
        case "shelf":
            let key = (input["query"] as! String) + "|" + (input["after"] as! String)
            guard let page = shelfPages[key] else { return try reply(500, ["error": "internal"]) }
            return try reply(200, page)
        case "reader" where refused.contains(input["id"] as! String), "read" where refused.contains(input["id"] as! String): return try reply(403, ["error": "read_only"])
        case "reader":
            guard let document = documents[input["id"] as! String] else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, document)
        case "read":
            guard let content = contents[input["id"] as! String] else { return try reply(404, ["error": "not_found"]) }
            return try reply(200, content)
        case _ where pages[operation]?[input["after"] as? String ?? ""] != nil:
            return try reply(200, pages[operation]![input["after"] as? String ?? ""]!)
        case _ where answers[operation] != nil: return try reply(200, answers[operation]!)
        default: return try reply(500, ["error": "unexpected"])
        }
    }

    var soon: Int { Int(Date().timeIntervalSince1970) + wait }
    /// Set once at the pairing, as the service does it.
    static let later = Int(Date().timeIntervalSince1970) + 30 * 86_400

    static func link(service: ServiceMode = .team, host: String = "synthetic.local", certificate: String = certificate) -> String {
        let route = try! ServiceRoute(addresses: [URL(string: "https://\(host):18763")!], certificate: certificate)
        return try! PairingLink(service: service, route: route, code: code).text()
    }
}

final class MemoryStore: DeviceStore, @unchecked Sendable {
    private let lock = NSLock()
    private var device: SavedDevice?
    let works: Bool
    init(_ device: SavedDevice? = nil, works: Bool = true) { self.device = device; self.works = works }
    func load() -> SavedDevice? { lock.withLock { device } }
    func save(_ device: SavedDevice) -> Bool { lock.withLock { if works { self.device = device }; return works } }
    func clear() -> Bool { lock.withLock { device = nil; return true } }
}

@MainActor func until(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<400 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

@MainActor func makeSession(_ service: FakeService, store: any DeviceStore = MemoryStore()) -> MobileSession {
    MobileSession(store: store, send: service.send, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
}

@MainActor func connect(_ service: FakeService, store: any DeviceStore = MemoryStore(), remember: Bool = false) async -> MobileSession {
    let session = makeSession(service, store: store)
    await service.set { $0.state = "allowed" }
    session.open(FakeService.link())
    session.confirmPairing(label: "合成手机", remember: remember)
    _ = await until { session.connection != nil }
    return session
}
