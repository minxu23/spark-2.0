import Foundation
import SparkCore
import Testing
@testable import SparkMac

extension ServiceConnectionTests {
    @MainActor
    func verifyPairedReview(owner: ServiceConnection, address: String, device: String) async throws {
        let api = try SparkV1Client(address:address, token:device)
        let caps = try await api.capabilities()
        let mode = try #require(caps.parsedService)
        let space = SpaceIdentity(endpoint:api.endpoint, service:mode, workspace:caps.workspace, member:caps.member)
        let doc = try await api.reader(kind:.doc, id:"doc")
        let source = SparkCore.ReviewSource(kind:.doc, id:doc.id, rev:doc.rev, section:.body,
                                            paragraph:0, quote:SparkText.paragraphs(doc.body)[0])
        let message = SparkCore.ReviewMessage(id:"m", role:.user, text:"复核依据", sourceIndices:[0])
        let saved = try await api.reviewSave(id:"r", baseVersion:.init(rawValue:0), request:"review-1",
            sources:[source], content:.init(title:"跨端复盘", messages:[message]))
        let target = ["kind":"session", "id":"r"]
        let session: SparkMac.ReviewSession = try await owner.call("review_get", ["target":target])
        #expect(session.valid && session.version == saved.version)
        let original: ReviewMaterial = try await owner.call("reader", ["kind":"doc", "id":doc.id])
        let anchor = try #require(session.sources.first)
        #expect(original.matches(anchor))
        let receipt: HandoffReceipt = try await owner.call("handoff_issue",
            ["type":"review", "target":target, "stateVersion":saved.version])
        let payload = try #require(SparkHandoffPayload(workspace:receipt.workspace, ref:receipt.ref))
        let result = try await api.restoreReview(handoff:payload, in:space, isCurrent:{ true })
        #expect(result.locations.first?.paragraph == 0)
        let activities = try await api.continuityList(type:.review)
        let activity = try #require(activities.items.first)
        let recent = try await api.restoreReview(activity:activity, in:space, isCurrent:{ true })
        #expect(recent.session == result.session)
        _ = try await api.reviewDelete(id:"r", baseVersion:.init(rawValue:saved.version), request:"remove-1")
        do {
            _ = try await api.restoreReview(handoff:payload, in:space, isCurrent:{ true })
            Issue.record("Deleted session restored")
        } catch let error as ServiceFailure {
            #expect(error.statusCode == 404)
        }
    }
}
