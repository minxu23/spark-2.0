import AppKit
import CoreImage
import Foundation
import SparkCore
import SwiftUI
import Testing
import Vision
@testable import SparkMac

struct PhonePairingTests {
    @MainActor @Test func teamCodeCarriesTheLocalAddressAndFingerprint() async throws {
        let service = Service(phone:true)
        let model = try model(service)
        await model.refresh()
        await model.perform(.pair)
        #expect(await service.bodies["pair"] == ["confirm":true])
        let link = try #require(model.issued?.link)
        #expect(link.service == .team && link.route.addresses.count == 2)
        #expect(link.route.certificate == Service.fingerprint)
        #expect(model.expectsPhone)

        #expect(Set(try (0..<20).map { _ in try link.text() }).count == 1)

        // What the camera sees is the same link.
        let picture = try #require(PairingPicture.make(try link.text()))
        let image = try #require(picture.cgImage(forProposedRect:nil, context:nil, hints:nil))
        let large = CIImage(cgImage:image).samplingNearest().transformed(by:.init(scaleX:6, y:6))
        let search = VNDetectBarcodesRequest()
        search.symbologies = [.qr]
        try VNImageRequestHandler(ciImage:large).perform([search])
        #expect(search.results?.compactMap(\.payloadStringValue) == [try link.text()])
    }

    @MainActor @Test func phoneIsAllowedOnlyAfterTheDigitsAreShown() async throws {
        let service = Service(phone:true)
        let model = try model(service)
        await model.refresh()
        await model.perform(.pair)
        await service.scan()
        await model.refresh(silent:true)
        #expect(model.issued == nil && model.pendingPair == nil)
        let request = try #require(model.currentRequests.first)
        #expect(request.digits == "4821" && request.label == "合成手机")
        await model.perform(.allow(request))
        #expect(await service.answers == ["pair_allow"])
        #expect(model.currentRequests.isEmpty && model.currentDevices.map(\.id) == ["phone"])
        #expect(!model.canPerform(.allow(request)))
        await model.perform(.deny(request))
        #expect(await service.answers == ["pair_allow"])
    }

    @MainActor @Test func refusedAndExpiredRequestsLeaveTheList() async throws {
        let service = Service(phone:true)
        let model = try model(service)
        await service.scan()
        await model.refresh()
        let request = try #require(model.currentRequests.first)
        await model.perform(.deny(request))
        #expect(await service.answers == ["pair_deny"])
        #expect(model.currentRequests.isEmpty && model.currentDevices.isEmpty)
        #expect(model.message.contains("已拒绝"))
        await service.scan()
        await model.refresh(silent:true)
        #expect(model.currentRequests.count == 1)
        model.updateTime(Date(timeIntervalSince1970:Double(request.expires)))
        #expect(model.currentRequests.isEmpty && !model.expectsPhone)
        #expect(!model.canPerform(.allow(request)))
    }

    @MainActor @Test func unreachableTeamTakesTheCodeBack() async throws {
        let service = Service(phone:false)
        let model = try model(service)
        await model.refresh()
        await model.perform(.pair)
        #expect(model.issued == nil && model.pendingPair == nil && !model.expectsPhone)
        #expect(await service.answers == ["unpair"])
        #expect(model.message.contains("重新打开「Spark Team」"))
    }

    @MainActor @Test func olderServiceStillGivesAPlainCode() async throws {
        let service = Service(phone:false, older:true)
        let model = try model(service)
        await model.refresh()
        await model.perform(.pair)
        let issued = try #require(model.issued)
        #expect(issued.link == nil && issued.code == Service.code && model.requests.isEmpty)
    }

    @MainActor @Test func cloudCodeUsesThePublicAddress() async throws {
        let service = Service(phone:false, kind:"cloud")
        let model = try model(service, address:"https://cloud.example.com", kind:"cloud")
        await model.refresh()
        await model.perform(.pair)
        let link = try #require(model.issued?.link)
        #expect(link.service == .cloud && link.route.certificate == nil)
        #expect(link.route.addresses.map(\.host) == ["cloud.example.com"])
    }

    @MainActor @Test(.enabled(if:ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil), arguments:[false, true])
    func pairingCards(dark: Bool) async throws {
        _ = NSApplication.shared
        let folder = URL(fileURLWithPath:try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"]))
        let addresses = try ["https://synthetic.local:18763", "https://192.0.2.4:18763"].map { try #require(URL(string:$0)) }
        let team = try PairingLink(service:.team, route:.init(addresses:addresses, certificate:Service.fingerprint), code:Service.code)
        let cloud = try PairingLink(service:.cloud, route:.init(addresses:[#require(URL(string:"https://cloud.example.com"))]), code:Service.code)
        let request = ServiceMembership.PairRequest(id:"phone", label:"合成手机", digits:"4821", expires:1_800_000_000)
        let cards = VStack(alignment:.leading, spacing:12) {
            PairRequestCard(request:request, busy:false) { _ in }
            PairingCard(link:team, expires:request.expires) {}
            PairingCard(link:cloud, expires:request.expires) {}
        }.padding(16)
        try await ShelfTests().capture(cards, CGSize(width:640, height:680), folder, "配对卡片" + (dark ? "深色" : ""), dark:dark)
    }

    @Test func lostJoinReplyDoesNotWasteTheInvitation() async throws {
        let next = try ServiceConnection.makeRecoveryCredential()
        // The service accepted the invitation, and the reply never arrived.
        let accepted = Joining(replies:[nil], member:true)
        #expect(try await accepted.connection().acceptInvitation(next:next, again:false) == next)
        // Nothing is known, so the first attempt fails and the second is refused although it had worked.
        let offline = Joining(replies:[nil], member:false)
        await #expect(throws:URLError.self) {
            try await offline.connection().acceptInvitation(next:next, again:false)
        }
        let retried = Joining(replies:[403], member:true)
        #expect(try await retried.connection().acceptInvitation(next:next, again:true) == next)
        // Refused, and then unreachable: the credential may be the only one that works, so it must be kept.
        let unknown = Joining(replies:[403], member:nil)
        await #expect(throws:URLError.self) {
            try await unknown.connection().acceptInvitation(next:next, again:true)
        }
        // A plain refusal stays a refusal and asks nothing more.
        let refused = Joining(replies:[403], member:false)
        await #expect(throws:ServiceConnection.Failure.self) {
            try await refused.connection().acceptInvitation(next:next, again:false)
        }
        #expect(await refused.operations == ["join"])
        // An older service names its own credential.
        let older = Joining(replies:[200], member:true)
        #expect(try await older.connection().acceptInvitation(next:next, again:false) == Service.code)
    }

    @MainActor private func model(_ service: Service, address: String = "http://127.0.0.1",
                                  kind: String = "team") throws -> ServiceMembership {
        let api = try ServiceConnection(address:address, token:String(repeating:"a",count:43)) {
            try await service.respond($0)
        }
        return ServiceMembership(link:.init(api:api, info:.init(version:1, workspace:"synthetic", service:kind,
                      member:"member", role:"member", paired:false, episode:false, remaining:0)))
    }

    private static func reply(_ request: URLRequest, _ status: Int, _ body: [String:Any]) throws -> (Data, URLResponse) {
        let http = try #require(HTTPURLResponse(url:request.url!, statusCode:status, httpVersion:nil, headerFields:nil))
        return (try JSONSerialization.data(withJSONObject:body), http)
    }

    private actor Joining {
        var replies: [Int?]
        /// Nil when the service cannot be reached.
        let member: Bool?
        private(set) var operations = [String]()
        init(replies: [Int?], member: Bool?) { self.replies = replies; self.member = member }

        nonisolated func connection() throws -> ServiceConnection {
            try ServiceConnection(address:"http://127.0.0.1", token:String(repeating:"i",count:43)) {
                try await self.respond($0)
            }
        }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let op = request.url!.lastPathComponent
            operations.append(op)
            if op == "join" {
                guard let status = replies.removeFirst() else { throw URLError(.networkConnectionLost) }
                return try reply(request, status, status == 200 ? ["token":Service.code] : ["error":"access_denied"])
            }
            guard let member else { throw URLError(.networkConnectionLost) }
            guard member else { return try reply(request, 403, ["error":"access_denied"]) }
            return try reply(request, 200, ["version":1, "workspace":"synthetic", "service":"team", "member":"new",
                                            "role":"member", "paired":false, "episode":false, "remaining":0])
        }
    }

    private actor Service {
        static let code = String(repeating:"c", count:43)
        static let fingerprint = String(repeating:"0f", count:32)
        let phone, older: Bool
        let expires = Int(Date().timeIntervalSince1970) + 300
        var waiting = false, allowed = false
        private(set) var answers = [String]()
        private(set) var bodies = [String:[String:Bool]]()
        let kind: String
        init(phone: Bool, older: Bool = false, kind: String = "team") {
            self.phone = phone; self.older = older; self.kind = kind
        }

        func scan() { waiting = true }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let op = request.url!.lastPathComponent
            let input = try JSONSerialization.jsonObject(with:request.httpBody ?? Data("{}".utf8)) as? [String:Any]
            bodies[op] = input?.compactMapValues { $0 as? Bool }
            switch op {
            case "capabilities":
                return try reply(request, 200, ["version":1, "workspace":"synthetic", "service":kind, "member":"member",
                                                "role":"member", "paired":false, "episode":false, "remaining":0])
            case "devices":
                var body: [String:Any] = ["items":allowed ? [["id":"phone", "label":"合成手机", "expires":expires]] : []]
                if !older {
                    body["requests"] = waiting
                        ? [["id":"phone", "label":"合成手机", "digits":"4821", "expires":expires]] : []
                }
                return try reply(request, 200, body)
            case "pair":
                var body: [String:Any] = ["id":"phone", "pairing":Self.code, "expires":expires]
                if !older { body["confirm"] = true }
                if phone {
                    body["at"] = ["https://synthetic.local:18763", "https://192.0.2.4:18763"]
                    body["cert"] = Self.fingerprint
                }
                return try reply(request, 200, body)
            case "pair_allow", "pair_deny":
                #expect(input?["id"] as? String == "phone")
                answers.append(op)
                waiting = false; allowed = op == "pair_allow"
                return try reply(request, 200, ["state":allowed ? "allowed" : "denied"])
            case "unpair":
                answers.append(op)
                return try reply(request, 200, ["revoked":true])
            default:
                Issue.record("Unexpected operation \(op)")
                return try reply(request, 500, [:])
            }
        }
    }
}
