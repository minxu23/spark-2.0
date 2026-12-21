import Foundation
import Testing
@testable import SparkCore

struct SparkCoreTests {
    private let sampleToken = String(repeating: "a", count: 43)

    private func mockResponse(status: Int = 200, json: Any, url: String = "https://spark.example.com/v1/test") throws -> (Data, URLResponse) {
        let data = try JSONSerialization.data(withJSONObject: json)
        let response = HTTPURLResponse(url: URL(string: url)!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (data, response)
    }

    @Test func endpointAndTokenValidation() throws {
        for bad in [
            "http://example.com",
            "https://user:pass@example.com",
            "https://example.com?q=1",
            "https://example.com/api",
            "file:///tmp"
        ] {
            #expect(throws: ServiceFailure.self) {
                _ = try SparkV1Client(address: bad, token: sampleToken)
            }
        }
        #expect(throws: ServiceFailure.self) {
            _ = try SparkV1Client(address: "https://example.com", token: "short")
        }
        let local = try SparkV1Client(address: "http://127.0.0.1:8765", token: sampleToken)
        #expect(local.endpoint.host == "127.0.0.1")
        let remote = try SparkV1Client(address: "https://team.example.com/", token: sampleToken)
        #expect(remote.endpoint.scheme == "https")
    }

    @Test func capabilitiesBackwardCompatibilityAndContinuity() throws {
        let legacyJSON = """
        {"version":1,"workspace":"w1","service":"team","member":"m1","role":"member","paired":true,"episode":false,"remaining":5}
        """.data(using: .utf8)!
        let legacy = try JSONDecoder().decode(Capabilities.self, from: legacyJSON)
        #expect(legacy.continuity == nil)
        #expect(legacy.reading == nil)
        #expect(legacy.isActive)

        let fullJSON = """
        {"version":1,"workspace":"w1","service":"cloud","member":"m1","role":"member","paired":true,"episode":true,"quota":10,"remaining":8,"reading":true,"continuity":{"version":1,"recent":true,"personal":true,"exactMarks":false,"review":false,"handoff":true},"episodeTerms":{"paidModel":false,"modelCost":0,"audioUploadBytes":0,"result":"private"}}
        """.data(using: .utf8)!
        let full = try JSONDecoder().decode(Capabilities.self, from: fullJSON)
        #expect(full.continuity?.supportsRecent == true)
        #expect(full.continuity?.supportsPersonal == true)
        #expect(full.continuity?.supportsHandoff == true)
        #expect(full.continuity?.supportsExactMarks == false)
        #expect(full.continuity?.supportsReview == false)
        #expect(full.episodeTerms?.isLocalFreePrivate == true)
    }

    @Test func identityVersionsAndSessionGeneration() {
        let space = SpaceIdentity(
            endpoint: URL(string: "https://team.example.com")!,
            service: .team,
            workspace: "w1",
            member: "m1"
        )
        let docKey = MaterialKey(space: space, kind: .doc, id: "abc")
        let jobKey = MaterialKey(space: space, kind: .job, id: "abc")
        #expect(docKey != jobKey)

        let gen1 = SessionGeneration()
        let gen2 = SessionGeneration()
        #expect(gen1.matches(gen1))
        #expect(!gen1.matches(gen2))

        #expect(SourceRevision(rawValue: 1) < SourceRevision(rawValue: 2))
        #expect(ReadingStateVersion(rawValue: 3).rawValue == 3)
        #expect(PersonalStateVersion(rawValue: 4).rawValue == 4)
        #expect(TaskRevision(rawValue: 5).rawValue == 5)
        #expect(DocumentWriteBase(rawValue: 6).rawValue == 6)
    }

    @Test func offlineCacheAndSharedEditPolicies() {
        #expect(OfflineCachePolicy.permitsPersistentCache(owner: "m1", member: "m1", role: .member))
        #expect(!OfflineCachePolicy.permitsPersistentCache(owner: "m2", member: "m1", role: .member))
        #expect(!OfflineCachePolicy.permitsPersistentCache(owner: nil, member: "m1", role: .member))
        #expect(!OfflineCachePolicy.permitsPersistentCache(owner: "m1", member: "m1", role: .guest))

        #expect(SharedEditPolicy.plan(owner: "m2", member: "m1", shared: true, paired: true, service: .team) == .readOnly)
        #expect(SharedEditPolicy.plan(owner: "m1", member: "m1", shared: false, paired: true, service: .team) == .directSave)
        #expect(SharedEditPolicy.plan(owner: "m1", member: "m1", shared: true, paired: false, service: .cloud) == .warnUnshare)
        #expect(SharedEditPolicy.plan(owner: "m1", member: "m1", shared: true, paired: true, service: .team) == .warnUnshareRequiresPrimaryReshare)
        #expect(SharedEditPolicy.plan(owner: "m1", member: "m1", shared: nil, paired: true, service: .team) == .warnUnshareRequiresPrimaryReshare)
        #expect(SharedEditPolicy.plan(owner: "m1", member: "m1", shared: nil, paired: false, service: .cloud) == .directSave)
    }

    @Test func paragraphSplittingMatchesReadingPy() {
        let raw = "甲\r\n乙\r\r\u{FEFF}\r\r丙\n \t \n丁"
        #expect(SparkText.paragraphs(raw) == ["甲\n乙", "丙", "丁"])
        #expect(SparkText.paragraphs("\u{FEFF}\u{3000}\r\n\t").isEmpty)
    }

    @Test func nfcScalarAnchorMatchingAndRelocation() {
        // Decomposed 'e' + combining acute vs precomposed 'é', plus emoji scalar counting.
        let decomposed = "😀 cafe\u{0301} spark"
        let precomposed = "😀 café spark"
        let needle = "café"
        let occurrences = UnicodeScalarRange.allOccurrences(of: needle, in: decomposed)
        #expect(occurrences.count == 1)
        let exact = occurrences[0]
        #expect(exact.start == 2)
        #expect(exact.end == 6)
        #expect(exact.slice(in: precomposed) == needle)

        let anchor = TextAnchor(quote: "cafe\u{0301}", prefix: "😀 ", suffix: " spark", scalarRange: exact)
        #expect(anchor.resolve(in: precomposed) == .exact(exact))

        let shifted = "前缀 " + precomposed
        if case .relocated(let relocated) = anchor.resolve(in: shifted) {
            #expect(relocated.slice(in: shifted) == needle)
        } else {
            Issue.record("Expected relocated match")
        }

        let duplicated = "甲目标乙 和 丙目标丁"
        let dupRange = UnicodeScalarRange.allOccurrences(of: "目标", in: duplicated)[0]
        let noContext = TextAnchor(quote: "目标", scalarRange: UnicodeScalarRange(start: 0, end: 2)!)
        if case .ambiguous(let list) = noContext.resolve(in: duplicated) {
            #expect(list.count == 2)
        } else {
            Issue.record("Expected ambiguous match")
        }

        let withContext = TextAnchor(quote: "目标", prefix: "甲", suffix: "乙", scalarRange: UnicodeScalarRange(start: 0, end: 2)!)
        #expect(withContext.resolve(in: duplicated) == .relocated(dupRange))
        #expect(withContext.resolve(in: "完全无关的正文") == .missing)
    }

    @Test func handoffPayloadForbidsSensitiveKeys() throws {
        let payload = try #require(SparkHandoffPayload(workspace: "w1", ref: "opaque-ref-123"))
        let userInfo = payload.toUserInfo()
        #expect(userInfo.count == 3)
        #expect(SparkHandoffPayload(userInfo: userInfo) == payload)

        var leaked = userInfo
        leaked["token"] = sampleToken
        #expect(SparkHandoffPayload(userInfo: leaked) == nil)
        #expect(SparkHandoffPayload(userInfo: ["version": 2, "workspace": "w1", "ref": "r"]) == nil)
        #expect(SparkHandoffPayload(workspace: " ", ref: "r") == nil)
    }

    @Test func mockTransportRoundTripsAllMinimumContinuityOperations() async throws {
        let token = sampleToken
        let pairingCode = String(repeating: "p", count: 43)

        let redeemed = try await SparkV1Client.redeem(address: "https://spark.example.com", pairingCode: pairingCode, label: "iPhone") { request in
            #expect(request.url?.path == "/v1/redeem")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + pairingCode)
            return try self.mockResponse(json: ["id": "dev1", "token": token, "expires": 1802592000])
        }
        #expect(redeemed.id == "dev1")

        let client = try SparkV1Client(address: "https://spark.example.com", token: token) { request in
            let op = request.url?.lastPathComponent ?? ""
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token)
            switch op {
            case "shelf":
                return try self.mockResponse(json: [
                    "items": [["kind": "doc", "id": "d1", "title": "标题", "rev": 2, "updated": 1700000000]],
                    "next": NSNull()
                ])
            case "reader":
                return try self.mockResponse(json: [
                    "kind": "doc", "id": "d1", "title": "标题", "rev": 2, "updated": 1700000000,
                    "body": "第一段\n\n第二段", "summary": "", "section": "body", "paragraph": 0,
                    "marks": [], "version": 1, "owner": "m1", "shared": true
                ])
            case "reading_save":
                return try self.mockResponse(json: ["version": 2])
            case "continuity_list":
                return try self.mockResponse(json: [
                    "items": [[
                        "activityID": "act1", "type": "reading",
                        "target": ["kind": "doc", "id": "d1"], "title": "标题",
                        "stateVersion": 2, "sourceRev": 2, "confirmedAt": 1700000100, "deviceLabel": "iPhone"
                    ]],
                    "next": NSNull()
                ])
            case "personal_get":
                return try self.mockResponse(json: [
                    "version": 1, "sourceRev": 2,
                    "fields": ["starred": true, "tags": ["AI"], "positions": ["body": ["rev": 2, "section": "body", "paragraph": 1]]]
                ])
            case "personal_patch":
                return try self.mockResponse(json: ["version": 2, "confirmedAt": 1700000200])
            case "handoff_issue":
                return try self.mockResponse(json: ["workspace": "w1", "ref": "ref-xyz", "expires": 1700000500])
            case "handoff_resolve":
                return try self.mockResponse(json: [
                    "type": "reading", "target": ["kind": "doc", "id": "d1"],
                    "stateVersion": 2, "sourceRev": 2, "expires": 1700000500
                ])
            default:
                return try self.mockResponse(status: 404, json: ["error": "not_found"])
            }
        }

        let shelf = try await client.shelf()
        #expect(shelf.items.count == 1)
        let doc = try await client.reader(kind: .doc, id: "d1")
        #expect(doc.owner == "m1")
        #expect(doc.shared == true)
        let saved = try await client.readingSave(
            kind: .doc,
            id: "d1",
            rev: doc.sourceRevision,
            version: doc.readingVersion,
            section: .body,
            paragraph: 1,
            marks: [ReadingMark(section: .body, paragraph: 0, note: "注")]
        )
        #expect(saved.readingVersion == ReadingStateVersion(rawValue: 2))
        let recent = try await client.continuityList(type: .reading, limit: 5)
        #expect(recent.items.first?.deviceLabel == "iPhone")
        let personal = try await client.personalGet(target: .resource(kind: .doc, id: "d1"))
        #expect(personal.fields.starred == true)
        let patched = try await client.personalPatch(
            target: .resource(kind: .doc, id: "d1"),
            sourceRev: doc.sourceRevision,
            baseVersion: personal.personalVersion,
            request: "p1",
            set: PersonalFields(later: true)
        )
        #expect(patched.personalVersion == PersonalStateVersion(rawValue: 2))
        let issued = try await client.handoffIssue(
            type: .reading,
            target: .resource(kind: .doc, id: "d1"),
            stateVersion: 2,
            sourceRev: doc.sourceRevision
        )
        let resolved = try await client.handoffResolve(ref: issued.ref)
        #expect(resolved.target == .resource(kind: .doc, id: "d1"))

        do {
            let _: ShelfPage = try await client.call("unknown")
            Issue.record("Expected 404 ServiceFailure")
        } catch let failure as ServiceFailure {
            #expect(failure.statusCode == 404)
            #expect(failure.serverError == "not_found")
        }
    }
}
