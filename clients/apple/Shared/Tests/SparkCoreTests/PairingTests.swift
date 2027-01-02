import Foundation
import Testing
@testable import SparkCore

/// Answers requests from a script and records what was asked.
private final class Script: @unchecked Sendable {
    struct Call: Equatable { let host, operation, bearer: String }
    enum Reply { case json(Int, [String: Any]), fail(ReadingProblem) }

    private let lock = NSLock()
    private var recorded = [Call]()
    private let answer: @Sendable (Call, [String: Any], Int) -> Reply

    init(_ answer: @escaping @Sendable (Call, [String: Any], Int) -> Reply) { self.answer = answer }

    var calls: [Call] { lock.withLock { recorded } }

    var send: SparkTransport.Send {
        { [self] request, _, _ in
            let call = Call(host: request.url?.host ?? "", operation: request.url?.lastPathComponent ?? "",
                            bearer: String(request.value(forHTTPHeaderField: "Authorization")?.dropFirst(7) ?? ""))
            let count = lock.withLock { recorded.append(call); return recorded.count }
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] ?? [:]
            switch answer(call, body, count) {
            case .fail(let problem): throw problem
            case .json(let status, let object):
                return (try JSONSerialization.data(withJSONObject: object),
                        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            }
        }
    }
}

struct PairingTests {
    private let code = String(repeating: "c", count: 43)
    private let cert = String(repeating: "ab", count: 32)

    private func encoded(_ object: [String: Any]) throws -> String {
        "spark2://pair?d=" + (try JSONSerialization.data(withJSONObject: object)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private var content: [String: Any] {
        ["spark": 1, "service": "team", "at": ["https://a.local:18763", "https://192.168.1.20:18763"], "cert": cert, "code": code]
    }

    private func link() throws -> PairingLink { try PairingLink(encoded(content)) }

    private func waiting(_ service: String = "team", state: String = "waiting") -> [String: Any] {
        ["id": "p", "state": state, "digits": "0421", "expires": 1_900_000_000, "service": service]
    }

    @Test func linkRoundTripsAndKeepsItsCodeOutOfDescriptions() throws {
        let link = try link()
        #expect(link.service == .team && link.code == code && link.route.certificate == cert)
        #expect(link.route.addresses.map(\.absoluteString) == ["https://a.local:18763", "https://192.168.1.20:18763"])
        #expect(try PairingLink("  " + link.text() + "\n") == link)
        var dumped = ""
        dump(link, to: &dumped)
        for text in ["\(link)", String(reflecting: link), dumped] { #expect(!text.contains(code)) }
        var open = content
        open["cert"] = nil
        #expect(try PairingLink(encoded(open)).route.certificate == nil)
    }

    @Test func linkRejectsAnythingElse() throws {
        for text in ["", "https://example.com", "spark://pair?d=e30", "spark2://open?d=e30", "spark2://pair", "spark2://pair/x?d=e30",
                     "spark2://pair?d=e30&x=1", "spark2://pair?d=" + String(repeating: "a", count: 5000)] {
            #expect(throws: PairingLink.Problem.notPairing) { try PairingLink(text) }
        }
        #expect(throws: PairingLink.Problem.damaged) { try PairingLink("spark2://pair?d=e30") }
        #expect(throws: PairingLink.Problem.newerVersion) { try PairingLink(encoded(["spark": 2, "anything": true])) }
        let changes: [(String, Any)] = [
            ("service", "local"), ("code", "short"), ("cert", cert.uppercased()), ("cert", "ab"), ("at", [String]()),
            ("at", Array(repeating: "https://a.local", count: 5)), ("at", ["http://192.168.1.20"]), ("at", ["http://127.0.0.1:1"]),
            ("at", ["https://user@a.local"]), ("at", ["https://a.local/path"]), ("at", ["https://a.local?q=1"])
        ]
        for (key, value) in changes {
            var changed = content
            changed[key] = value
            #expect(throws: PairingLink.Problem.damaged, "\(key)") { try PairingLink(encoded(changed)) }
        }
    }

    @Test func pairingTriesTheNextAddressOnlyWhenNothingWasSent() async throws {
        let credential = try DeviceCredential.make()
        #expect(credential.count == 43)
        let script = Script { call, body, _ in
            if call.host == "a.local" { return .fail(.unreachable) }
            #expect(call.operation != "redeem" || (body["next"] as? String == credential && body["label"] as? String == "iPhone"))
            return .json(200, call.operation == "redeem" ? ["token": credential] : self.waiting())
        }
        let paired = try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: script.send)
        #expect(paired.token == credential && paired.status.state == .waiting && paired.status.digits == "0421")
        // The code goes only to redeem, and the chosen credential to everything after it.
        #expect(script.calls == [.init(host: "a.local", operation: "redeem", bearer: code),
                                 .init(host: "192.168.1.20", operation: "redeem", bearer: code),
                                 .init(host: "192.168.1.20", operation: "pair_status", bearer: credential)])
    }

    @Test func aLostReplyIsCheckedWithTheChosenCredential() async throws {
        let credential = try DeviceCredential.make()
        let arrived = Script { call, _, _ in call.operation == "redeem" ? .fail(.lost) : .json(200, self.waiting()) }
        #expect(try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: arrived.send).status.state == .waiting)
        #expect(arrived.calls.map(\.operation) == ["redeem", "pair_status"])

        let again = Script { call, _, _ in
            call.operation == "redeem" ? .json(403, ["error": "pairing_used"]) : .json(200, self.waiting(state: "allowed"))
        }
        #expect(try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: again.send).status.state == .allowed)

        let taken = Script { call, _, _ in .json(403, ["error": call.operation == "redeem" ? "pairing_used" : "access_denied"]) }
        await #expect(throws: ReadingProblem.refused(status: 403, reason: "pairing_used")) {
            try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: taken.send)
        }
    }

    @Test func aDifferentServiceIsLeftAndACertificateIsNeverExcused() async throws {
        let credential = try DeviceCredential.make()
        let other = Script { call, _, _ in
            switch call.operation {
            case "redeem": .json(200, ["token": credential])
            case "pair_leave": .json(200, ["revoked": true])
            default: .json(200, self.waiting("cloud"))
            }
        }
        await #expect(throws: ReadingProblem.wrongService) {
            try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: other.send)
        }
        #expect(other.calls.last?.operation == "pair_leave")
        let fake = Script { _, _, _ in .fail(.certificate) }
        await #expect(throws: ReadingProblem.certificate) {
            try await ReadingClient.pair(link(), label: "iPhone", credential: credential, send: fake.send)
        }
    }

    @Test func thePhoneCanOnlyRead() async throws {
        #expect(Set(ReadingClient.Operation.allCases.map(\.rawValue)) ==
                ["capabilities", "shelf", "shelf_facets", "reader", "read", "brief", "related", "jobs", "continuity_list", "review_get",
                 "personal_get", "reading_earlier", "report_get", "pull", "versions", "handoff_resolve",
                 "investment_list", "investment_get", "investment_today", "investment_material_read",
                 "research_prepare", "research_list", "research_findings",
                 "pair_status", "pair_leave"])
        let script = Script { call, _, count in
            if call.host == "a.local" { return .fail(count == 1 ? .unreachable : .lost) }
            return .json(200, ["items": [[String: Any]](), "next": NSNull()])
        }
        let client = ReadingClient(route: try link().route, token: String(repeating: "t", count: 43), send: script.send)
        _ = try await client.shelf()
        _ = try await client.shelf(query: "投资")
        // The address that answered is asked first from then on.
        #expect(script.calls.map(\.host) == ["a.local", "192.168.1.20", "192.168.1.20"])
        #expect(ReadingClient.limits("read", tried: true).total == 180)
    }

    @Test func attachmentsMustMatchTheirDigest() async throws {
        let good = Data("abc".utf8)
        let script = Script { _, _, _ in
            .json(200, ["id": "d", "title": "t", "rev": 3, "body": "", "archived": false, "owner": "m", "attachments": [
                ["name": "好.png", "data": good.base64EncodedString(), "sha256": SparkTransport.fingerprint(good)],
                ["name": "坏.png", "data": good.base64EncodedString(), "sha256": String(repeating: "0", count: 64)]
            ]])
        }
        let client = ReadingClient(route: try link().route, token: "t", send: script.send)
        let result = try await client.attachments(of: "d", revision: 3)
        #expect(result.files == ["好.png": good] && result.damaged == 1)
        await #expect(throws: ReadingProblem.refused(status: 409, reason: "revision_conflict")) {
            try await client.attachments(of: "d", revision: 2)
        }
    }

    /// Runs against a throwaway Team started by tools/pairing-live.py, over its real certificate.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PAIRING_LIVE"] != nil))
    func pairsAndReadsOverTheLocalNetworkEntry() async throws {
        struct Live: Decodable { let link, wrong, owner, page: String }
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_PAIRING_LIVE"])
        let live = try JSONDecoder().decode(Live.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let owner = try SparkV1Client(address: live.page, token: live.owner)
        let credential = try DeviceCredential.make()

        await #expect(throws: ReadingProblem.certificate) {
            try await ReadingClient.pair(PairingLink(live.wrong), label: "指纹不符", credential: credential)
        }
        let link = try PairingLink(live.link)
        let unpinned = try PairingLink(service: link.service, route: ServiceRoute(addresses: link.route.addresses), code: link.code)
        await #expect(throws: ReadingProblem.certificate) {
            try await ReadingClient.pair(unpinned, label: "没有指纹", credential: credential)
        }
        let paired = try await ReadingClient.pair(link, label: "测试手机", credential: credential)
        await #expect(throws: ReadingProblem.refused(status: 403, reason: "pairing_pending")) { try await paired.client.shelf() }
        struct Waiting: Decodable { struct Item: Decodable { let id, digits: String }; let requests: [Item] }
        let page: Waiting = try await owner.call("devices")
        #expect(page.requests.map(\.digits) == [paired.status.digits])
        struct Answer: Decodable { let state: String }
        let _: Answer = try await owner.call("pair_allow", ["id": paired.status.id])
        #expect(try await paired.client.status().state == .allowed)
        #expect(try await paired.client.capabilities().paired)
        let found = try await paired.client.shelf(query: "合成")
        let item = try #require(found.items.first)
        #expect(try await paired.client.reader(kind: item.kind, id: item.id).body.isEmpty == false)
        try await paired.client.leave()
        await #expect(throws: ReadingProblem.refused(status: 403, reason: "access_denied")) { try await paired.client.shelf() }
    }
}
