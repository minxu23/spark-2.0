import Foundation
import Testing
@testable import SparkMac

struct RemoteReviewTests {
    @Test func rejectsChangedIdentityAndUnsupportedCapabilities() throws {
        func info(_ member: String, version: Int = 1, review: Bool = true) throws -> ServiceConnection.Info {
            let json = """
            {"version":1,"workspace":"w","service":"team","member":"\(member)","role":"member",
             "paired":false,"episode":false,"remaining":0,
             "continuity":{"version":\(version),"review":\(review),"recent":true,"handoff":true}}
            """
            return try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(json.utf8))
        }
        let original = try info("a")
        #expect(ReviewCapabilities.authorized(original, for:original))
        let changed = try info("b")
        let unknown = try info("a", version:2)
        let revoked = try info("a", review:false)
        for current in [changed, unknown, revoked] {
            #expect(!ReviewCapabilities.authorized(current, for:original))
        }
    }

    @Test func validatesFullParagraphAndRevision() {
        let item = ReviewMaterial(kind:"job", id:"j", title:"合成", body:"甲\r\n\r\n乙\n丙", summary:"摘要", rev:3)
        func source(_ quote: String, rev: Int = 3, index: Int = 1) -> ReviewSource {
            .init(kind:"job", id:"j", rev:rev, section:"body", paragraph:index, quote:quote)
        }
        #expect(item.matches(source("乙\n丙")))
        #expect(!item.matches(source("乙")))
        #expect(!item.matches(source("乙\n丙", rev:2)))
        #expect(!item.matches(source("乙\n丙", index:0)))
        #expect(!item.matches(source("乙\n丙", index:-1)))
    }

    @Test func handoffRequiresExactVersionAndLiveExpiry() {
        let pointer = ReviewPointer(type:"review", target:.init(kind:"session", id:"s"),
                                    stateVersion:2, expires:100, confirmedAt:nil)
        #expect(pointer.accepts(version:2, now:99, imported:true))
        #expect(!pointer.accepts(version:2, now:100, imported:true))
        #expect(!pointer.accepts(version:3, now:99, imported:true))
    }

    @Test func validatesMessageLinksAndSourceLimits() throws {
        let source = ReviewSource(kind:"doc", id:"d", rev:1, section:"body", paragraph:0, quote:"原文")
        func session(_ count: Int, indices: [Int]) -> ReviewSession {
            .init(version:1, confirmedAt:1, sources:Array(repeating:source, count:count),
                  content:.init(title:"复盘", messages:[.init(id:"m", role:"user", text:"问题", sourceIndices:indices)], draft:nil))
        }
        #expect(session(1, indices:[]).valid)
        #expect(session(20, indices:[19]).valid)
        #expect(!session(0, indices:[]).valid)
        #expect(!session(21, indices:[]).valid)
        #expect(!session(1, indices:[1]).valid)
        let data = try JSONEncoder().encode(session(1, indices:[0]).content)
        let fields = try #require(JSONSerialization.jsonObject(with:data) as? [String:Any])
        #expect(fields["draft"] == nil)
    }
}

extension RemoteReviewTests {
    @MainActor @Test func lostReceiptRetriesOnceButConflictDoesNotRetry() async throws {
        var calls = 0
        let result = try await ReviewDelivery.send {
            calls += 1
            if calls == 1 { throw URLError(.networkConnectionLost) }
            return calls
        }
        #expect(result == 2)
        do {
            let _: Int = try await ReviewDelivery.send {
                calls += 1
                throw ServiceConnection.Failure(code:409)
            }
            Issue.record("Unexpected save")
        } catch let error as ServiceConnection.Failure {
            #expect(error.code == 409)
        }
        #expect(calls == 3)
    }
}
