import Foundation
import Testing
@testable import SparkCore

private let endpoint = URL(string: "https://review.example.invalid")!
private let token = String(repeating: "a", count: 43)
private let space = SpaceIdentity(endpoint: endpoint, service: .team, workspace: "w1", member: "m1")
private let source = ReviewSource(kind: .job, id: "j1", rev: 4, section: .summary, paragraph: 1, quote: "整段 Café")
private let target = ["kind": "session", "id": "s1"]

private func response(_ json: [String: Any], status: Int = 200) throws -> (Data, URLResponse) {
    let data = try JSONSerialization.data(withJSONObject: json)
    return (data, HTTPURLResponse(url: endpoint, statusCode: status, httpVersion: nil, headerFields: nil)!)
}

private func reviewJSON(version: Int = 2) -> [String: Any] {
    [
        "version": version, "confirmedAt": 100,
        "sources": [["kind": "job", "id": "j1", "rev": 4, "section": "summary", "paragraph": 1, "quote": "整段 Café"]],
        "content": [
            "title": "复盘",
            "messages": [["id": "m1", "role": "assistant", "text": "答复", "sourceIndices": [0]]],
            "draft": "明确同步"
        ]
    ]
}

struct SparkReviewTests {
    @Test func reviewWritesAndReadUseSessionWire() async throws {
        let client = try SparkV1Client(address: endpoint.absoluteString, token: token) { request in
            let body = try #require(request.httpBody)
            let fields = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(fields["target"] as? [String: String] == target)
            switch request.url?.lastPathComponent {
            case "review_save":
                #expect(Set(fields.keys) == ["target", "request", "baseVersion", "sources", "content"])
                #expect(fields["request"] as? String == "save1")
                #expect(fields["baseVersion"] as? Int == 0)
                let decoded = try JSONDecoder().decode([ReviewSource].self, from: JSONSerialization.data(withJSONObject: try #require(fields["sources"])))
                #expect(decoded == [source])
                let content = try #require(fields["content"] as? [String: Any])
                #expect(content["draft"] == nil)
                let messages = try #require(content["messages"] as? [[String: Any]])
                #expect(messages.first?["sourceIndices"] as? [Int] == [])
                return try response(["version": 2, "confirmedAt": 100])
            case "review_get":
                #expect(Set(fields.keys) == ["target"])
                return try response(reviewJSON())
            case "review_delete":
                #expect(Set(fields.keys) == ["target", "request", "baseVersion"])
                #expect(fields["request"] as? String == "delete1")
                #expect(fields["baseVersion"] as? Int == 2)
                return try response(["version": 3, "deleted": true])
            default:
                Issue.record("Unexpected operation")
                return try response(["error": "not_found"], status: 404)
            }
        }
        let saved = try await client.reviewSave(
            id: "s1", baseVersion: .init(rawValue: 0), request: "save1", sources: [source],
            content: .init(title: "复盘", messages: [.init(id: "m1", role: .user, text: "问题", sourceIndices: [])])
        )
        let session = try await client.reviewGet(id: "s1")
        #expect(session.reviewVersion == saved.reviewVersion)
        #expect(session.content.draft == "明确同步")
        #expect(session.content.messages.first?.sourceIndices == [0])
        let deleted = try await client.reviewDelete(id: "s1", baseVersion: session.reviewVersion, request: "delete1")
        #expect(deleted.deleted)
        #expect(deleted.version == 3)
    }

    @Test(arguments: ["revision_conflict", "request_changed"])
    func preservesReviewWriteConflict(reason: String) async throws {
        let client = try SparkV1Client(address: endpoint.absoluteString, token: token) { request in
            #expect(request.url?.lastPathComponent == "review_save")
            return try response(["error": reason], status: 409)
        }
        do {
            _ = try await client.reviewSave(
                id: "s1", baseVersion: .init(rawValue: 1), request: "retry1", sources: [source],
                content: .init(title: "复盘", messages: [])
            )
            Issue.record("Expected a review write conflict")
        } catch let failure as ServiceFailure {
            #expect(failure == ServiceFailure(statusCode: 409, serverError: reason))
        }
    }

    @Test func validatesReviewBoundsAndRequiredMessageIndices() throws {
        let valid = ReviewContent(title: String(repeating: "字", count: 120), messages: [])
        #expect(valid.isValid(for: [source]))
        #expect(valid.isValid(for: Array(repeating: source, count: 20)))
        #expect(!valid.isValid(for: []))
        #expect(!valid.isValid(for: Array(repeating: source, count: 21)))
        #expect(!ReviewContent(title: valid.title + "字", messages: []).isValid(for: [source]))
        #expect(!ReviewContent(title: "", messages: []).isValid(for: [source]))
        #expect(!ReviewContent(title: " \t\r\n\u{3000}", messages: []).isValid(for: [source]))
        #expect(!ReviewContent(title: "\u{0085}", messages: []).isValid(for: [source]))
        let badIndex = ReviewMessage(id: "m1", role: .assistant, text: "答复", sourceIndices: [1])
        #expect(!ReviewContent(title: "复盘", messages: [badIndex]).isValid(for: [source]))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ReviewMessage.self, from: Data(#"{"id":"m1","role":"user","text":"问题"}"#.utf8))
        }
        let draft = ReviewContent(title: "复盘", messages: [], draft: "明确同步")
        let data = try JSONEncoder().encode(draft)
        let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(fields["draft"] as? String == draft.draft)
        #expect(fields["messages"] as? [[String: String]] == [])
    }

    @Test func rejectsBlankTitleOnSaveAndRead() async throws {
        let client = try SparkV1Client(address: endpoint.absoluteString, token: token) { request in
            #expect(request.url?.lastPathComponent == "review_get")
            var json = reviewJSON()
            json["content"] = ["title": " \n\u{3000}", "messages": []]
            return try response(json)
        }
        await #expect(throws: ServiceFailure(statusCode: 400, serverError: "invalid_review")) {
            try await client.reviewSave(
                id: "s1", baseVersion: .init(rawValue: 0), request: "save1", sources: [source],
                content: .init(title: " \n\u{3000}", messages: [])
            )
        }
        await #expect(throws: ServiceFailure(statusCode: 0, serverError: "invalid_review_response")) {
            try await client.reviewGet(id: "s1")
        }
    }

    @Test(arguments: [
        #"{"version":2,"review":true,"recent":true,"handoff":true}"#,
        #"{"version":"1","review":true,"recent":true,"handoff":true}"#,
        #"{"review":true,"recent":true,"handoff":true}"#,
        #"{"version":1,"review":"true","recent":1,"handoff":null}"#
    ])
    func continuityRequiresVersionOneAndBooleanFlags(json: String) throws {
        let capabilities = try JSONDecoder().decode(ContinuityCapabilities.self, from: Data(json.utf8))
        #expect(!capabilities.supportsReview)
        #expect(!capabilities.supportsRecent)
        #expect(!capabilities.supportsHandoff)
    }

    enum Scenario: CaseIterable, Sendable {
        case allowed, oldProtocol, otherMember, guest, savedAgain, revisedSource, partialQuote, revoked, expired
    }

    enum LateChange: Sendable {
        case none, version, deleted, sourceRevoked, member, generation, protocolVersion, expired, redirected
    }

    private actor RestoreTrace {
        private(set) var operations: [String] = []

        func record(_ operation: String) -> Bool {
            operations.append(operation)
            return operations.contains("reader:d2")
        }
    }

    @MainActor
    private final class RestoreGeneration {
        var current = SessionGeneration()

        func replace() {
            current = SessionGeneration()
        }
    }

    @MainActor
    @Test(arguments: [
        LateChange.none, .version, .deleted, .sourceRevoked, .member, .generation, .protocolVersion, .expired, .redirected
    ])
    func revalidatesAfterBothSources(change: LateChange) async throws {
        let trace = RestoreTrace()
        let generation = RestoreGeneration()
        let initialGeneration = generation.current
        let viaHandoff = change == .none || change == .expired || change == .redirected
        let client = try SparkV1Client(address: endpoint.absoluteString, token: token) { request in
            let op = try #require(request.url?.lastPathComponent)
            let body = try #require(request.httpBody)
            let fields = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            switch op {
            case "capabilities":
                let late = await trace.record(op)
                if late && change == .generation { await generation.replace() }
                return try response([
                    "version": 1, "workspace": "w1", "service": "team",
                    "member": late && change == .member ? "m2" : "m1",
                    "role": "member", "paired": true, "episode": false, "remaining": 0,
                    "continuity": [
                        "version": late && change == .protocolVersion ? 2 : 1,
                        "review": true, "recent": true, "handoff": true
                    ]
                ])
            case "handoff_resolve":
                #expect(fields["ref"] as? String == "r1")
                let late = await trace.record(op)
                if late && change == .expired {
                    return try response(["error": "not_found"], status: 404)
                }
                return try response([
                    "type": "review", "target": late && change == .redirected ? ["kind": "session", "id": "s2"] : target,
                    "stateVersion": 2, "expires": 4_000_000_000
                ])
            case "review_get":
                #expect(fields["target"] as? [String: String] == target)
                let late = await trace.record(op)
                if late && (change == .deleted || change == .sourceRevoked) {
                    return try response(["error": "not_found"], status: 404)
                }
                var json = reviewJSON(version: late && change == .version ? 3 : 2)
                let sources = try #require(json["sources"] as? [[String: Any]])
                json["sources"] = sources + [
                    ["kind": "doc", "id": "d2", "rev": 7, "section": "body", "paragraph": 0, "quote": "第二份来源"]
                ]
                return try response(json)
            case "reader":
                let id = try #require(fields["id"] as? String)
                _ = await trace.record("reader:" + id)
                let isDoc = id == "d2"
                return try response([
                    "kind": isDoc ? "doc" : "job", "id": id, "title": "来源", "rev": isDoc ? 7 : 4,
                    "updated": 100, "body": isDoc ? "第二份来源" : "", "summary": "首段\n\n整段 Café",
                    "section": "body", "paragraph": 0, "marks": [], "version": 1
                ])
            default:
                Issue.record("Unexpected operation")
                return try response(["error": "not_found"], status: 404)
            }
        }
        let activity = ContinuityActivity(
            activityID: "a1", type: .review, target: .session(id: "s1"), title: "复盘",
            stateVersion: 2, sourceRev: nil, confirmedAt: 100, deviceLabel: nil
        )
        let payload = try #require(SparkHandoffPayload(workspace: "w1", ref: "r1"))
        let expected: ServiceFailure? = switch change {
        case .none, .generation: nil
        case .version: .init(statusCode: 409, serverError: "revision_conflict")
        case .member: .init(statusCode: 403, serverError: "forbidden")
        case .protocolVersion: .init(statusCode: 403, serverError: "capability_disabled")
        case .deleted, .sourceRevoked, .expired, .redirected: .init(statusCode: 404, serverError: "not_found")
        }
        do {
            let restored: RestoredReview
            if viaHandoff {
                restored = try await client.restoreReview(handoff: payload, in: space) {
                    initialGeneration.matches(generation.current)
                }
            } else {
                restored = try await client.restoreReview(activity: activity, in: space) {
                    initialGeneration.matches(generation.current)
                }
            }
            #expect(change != .generation)
            #expect(expected == nil)
            #expect(restored.locations.compactMap { $0.material?.id } == ["j1", "d2"])
        } catch is CancellationError {
            #expect(change == .generation)
        } catch let failure as ServiceFailure {
            #expect(failure == expected)
        }
        var operations = ["capabilities"]
        if viaHandoff { operations.append("handoff_resolve") }
        operations += ["review_get", "reader:j1", "reader:d2", "review_get"]
        if viaHandoff { operations.append("handoff_resolve") }
        if change == .none || change == .member || change == .generation || change == .protocolVersion {
            operations.append("capabilities")
        }
        let recorded = await trace.operations
        #expect(recorded == operations)
    }

    private func client(_ scenario: Scenario) throws -> SparkV1Client {
        try SparkV1Client(address: endpoint.absoluteString, token: token) { request in
            let body = try #require(request.httpBody)
            let fields = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            switch request.url?.lastPathComponent {
            case "capabilities":
                return try response([
                    "version": 1, "workspace": "w1", "service": "team",
                    "member": scenario == .otherMember ? "m2" : "m1",
                    "role": scenario == .guest ? "guest" : "member",
                    "paired": true, "episode": false, "remaining": 0,
                    "continuity": ["version": scenario == .oldProtocol ? 2 : 1, "review": true, "recent": true, "handoff": true]
                ])
            case "continuity_list":
                #expect(Set(fields.keys) == ["type", "after", "limit"])
                #expect(fields["type"] as? String == "review")
                return try response(["items": [[
                    "activityID": "a1", "type": "review", "target": target, "title": "复盘",
                    "stateVersion": 2, "confirmedAt": 100
                ]]])
            case "handoff_issue":
                #expect(Set(fields.keys) == ["type", "target", "stateVersion"])
                #expect(fields["type"] as? String == "review")
                #expect(fields["target"] as? [String: String] == target)
                #expect(fields["stateVersion"] as? Int == 2)
                #expect(fields["sourceRev"] == nil)
                return try response(["workspace": "w1", "ref": "r1", "expires": 4_000_000_000])
            case "handoff_resolve":
                #expect(Set(fields.keys) == ["ref"])
                #expect(fields["ref"] as? String == "r1")
                if scenario == .expired {
                    return try response(["error": "not_found"], status: 404)
                }
                return try response(["type": "review", "target": target, "stateVersion": 2, "expires": 4_000_000_000])
            case "review_get":
                #expect(scenario != .oldProtocol && scenario != .otherMember && scenario != .guest)
                return try response(reviewJSON(version: scenario == .savedAgain ? 3 : 2))
            case "reader":
                #expect(fields["kind"] as? String == "job")
                #expect(fields["id"] as? String == "j1")
                if scenario == .revoked {
                    return try response(["error": "not_found"], status: 404)
                }
                let paragraph = scenario == .partialQuote ? "整段 Café 后缀" : "整段 Cafe\u{301}"
                return try response([
                    "kind": "job", "id": "j1", "title": "来源", "rev": scenario == .revisedSource ? 5 : 4,
                    "updated": 100, "body": "整段 Café", "summary": "首段\r\n\r\n" + paragraph,
                    "section": "body", "paragraph": 0, "marks": [], "version": 1
                ])
            default:
                Issue.record("Unexpected operation")
                return try response(["error": "not_found"], status: 404)
            }
        }
    }

    @MainActor
    @Test func recentAndHandoffRestoreTheSameOriginalParagraph() async throws {
        let client = try client(.allowed)
        let page = try await client.continuityList(type: .review)
        let activity = try #require(page.items.first)
        let recent = try await client.restoreReview(activity: activity, in: space) { true }
        let receipt = try await client.handoffIssue(type: .review, target: .session(id: recent.id), stateVersion: recent.session.version)
        let payload = try #require(SparkHandoffPayload(workspace: receipt.workspace, ref: receipt.ref))
        let resumed = try await client.restoreReview(handoff: payload, in: space) { true }
        #expect(recent.locations == resumed.locations)
        #expect(resumed.locations.first?.material == MaterialKey(space: space, kind: .job, id: "j1"))
        #expect(resumed.locations.first?.section == .summary)
        #expect(resumed.locations.first?.paragraph == 1)
    }

    @MainActor
    @Test(arguments: Scenario.allCases.filter { $0 != .allowed && $0 != .expired })
    func rejectsStaleOrUnauthorizedRecentReview(scenario: Scenario) async throws {
        let client = try client(scenario)
        let page = try await client.continuityList(type: .review)
        let activity = try #require(page.items.first)
        let expected: ServiceFailure = switch scenario {
        case .oldProtocol: .init(statusCode: 403, serverError: "capability_disabled")
        case .otherMember, .guest: .init(statusCode: 403, serverError: "forbidden")
        case .revoked: .init(statusCode: 404, serverError: "not_found")
        default: .init(statusCode: 409, serverError: "revision_conflict")
        }
        do {
            _ = try await client.restoreReview(activity: activity, in: space) { true }
            Issue.record("Expected a failed review restore")
        } catch let failure as ServiceFailure {
            #expect(failure == expected)
        }
    }

    @MainActor
    @Test func expiredHandoffAndChangedGenerationFailClosed() async throws {
        let payload = try #require(SparkHandoffPayload(workspace: "w1", ref: "r1"))
        let expired = try client(.expired)
        do {
            _ = try await expired.restoreReview(handoff: payload, in: space) { true }
            Issue.record("Expected an expired handoff to fail")
        } catch let failure as ServiceFailure {
            #expect(failure == ServiceFailure(statusCode: 404, serverError: "not_found"))
        }

        let allowed = try client(.allowed)
        let initial = SessionGeneration()
        var generation = initial
        var checks = 0
        do {
            _ = try await allowed.restoreReview(handoff: payload, in: space) {
                checks += 1
                if checks == 4 { generation = SessionGeneration() }
                return initial.matches(generation)
            }
            Issue.record("Expected the previous generation to be cancelled")
        } catch is CancellationError {
            #expect(checks == 4)
        }
    }
}
