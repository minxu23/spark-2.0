import Foundation
import Testing
@testable import SparkMac

struct ServiceSearchTests {
    private func link(_ workspace: String, member: String = "reader", transport: @escaping ServiceConnection.Transport = { _ in
        throw URLError(.resourceUnavailable)
    }) throws -> ServiceLink {
        let api = try ServiceConnection(address:"https://search-fixture.invalid",token:String(repeating:"x",count:43),transport:transport)
        let info = ServiceConnection.Info(version:1,workspace:workspace,service:"team",member:member,
                                            role:"member",paired:false,episode:false,remaining:0)
        return ServiceLink(api:api,info:info)
    }

    private func document(_ id: String, owner: String = "owner", title: String = "同名资料", rev: Int = 1,
                          body: String? = "样例正文", archived: Bool = false) -> ServiceConnection.Document {
        .init(id:id,owner:owner,title:title,rev:rev,body:body,archived:archived)
    }

    private func bytes(_ id: String) -> Data { Data(id.utf8) }

    private func reply(_ request: URLRequest, code: Int = 200, json: String = "{}") throws -> (Data,URLResponse) {
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url:url,statusCode:code,httpVersion:nil,headerFields:nil))
        return (Data(json.utf8),response)
    }

    @Test func deduplicatesByWorkspaceAndDocumentID() throws {
        let team = try link("team")
        let cloud = try link("cloud")
        var results = ServiceSearchResults()
        let original = document("same-id")
        results.add([original, original, document("same-id",rev:2), document("same-id",rev:1),
                     document("different-id",body:"同名异文"), document("archived",archived:true)],from:team)
        results.add([original],from:cloud)

        #expect(results.hits.count == 3)
        #expect(results.ids(for:team) == ["same-id", "different-id"])
        #expect(results.ids(for:cloud) == ["same-id"])
        #expect(Set(results.hits.map(\.id)).count == 3)
        #expect(results.hits.first?.doc.rev == 2)
        #expect(results.hits.allSatisfy { $0.doc.body == nil })
    }

    @Test func removesRevokedAndExpiredResultsWhileKeepingOtherMatches() throws {
        let team = try link("team")
        let cloud = try link("cloud")
        var results = ServiceSearchResults()
        results.add([document("revoked"), document("edited"), document("unchanged")],from:team)
        results.add([document("revoked")],from:cloud)
        let opened = try #require(results.hits.first)

        results.reconcile(team,versions:[bytes("edited"):2,bytes("unchanged"):1])
        #expect(!results.contains(opened))
        #expect(results.hits.count == 2)
        #expect(results.ids(for:team) == ["unchanged"])
        #expect(results.ids(for:cloud) == ["revoked"])

        results.reconcile(team,versions:nil)
        #expect(results.hits.map(\.link.id) == ["cloud"])
        #expect(results.unavailable.count == 1)

        results.retainSources([.init(workspace:cloud.id,endpoint:cloud.api.endpoint,member:"other-account",
                                     role:cloud.info.role,paired:cloud.info.paired,service:cloud.info.service)])
        #expect(results.hits.isEmpty)
        #expect(results.unavailable.isEmpty)
    }

    @Test func refusesMissingOrChangedRevisionBeforeOpeningAndAfterRead() async throws {
        let hit = ServiceSearchResults.Hit(link:try link("team"),doc:document("doc"))
        #expect(throws:ServiceConnection.Failure.self) { try hit.checkVersion([:]) }
        #expect(throws:ServiceConnection.Failure.self) { try hit.checkVersion([bytes("doc"):2]) }
        try hit.checkVersion([bytes("doc"):1])

        for changed in [document("doc",rev:2), document("other"), document("doc",archived:true)] {
            await #expect(throws:ServiceConnection.Failure.self) {
                _ = try await hit.readCurrent { _, _ in changed }
            }
        }
        let opened = try await hit.readCurrent { _, id in document(id,body:"复核后的正文") }
        #expect(opened.body == "复核后的正文")
    }

    @Test func unicodeEquivalentDocumentIDsSurviveSearchAndVersionsIndependently() async throws {
        let decomposed = "e\u{301}"
        let composed = "\u{e9}"
        #expect(decomposed == composed)
        #expect(bytes(decomposed) != bytes(composed))
        let team = try link("team") { request in
            let payload = try #require(request.httpBody)
            switch request.url?.lastPathComponent {
            case "search":
                struct SearchRequest: Decodable { let after: String }
                let after = try JSONDecoder().decode(SearchRequest.self,from:payload).after
                if after.isEmpty {
                    return try reply(request,json:"""
                    {"items":[{"id":"\(decomposed)","owner":"owner","title":"分解","rev":1,"archived":false}],"next":"\(decomposed)"}
                    """)
                }
                if bytes(after) == bytes(decomposed) {
                    return try reply(request,json:"""
                    {"items":[{"id":"\(composed)","owner":"owner","title":"组合","rev":2,"archived":false}],"next":"\(composed)"}
                    """)
                }
                #expect(bytes(after) == bytes(composed))
                return try reply(request,json:#"{"items":[]}"#)
            case "versions":
                struct VersionsRequest: Decodable { let ids: [String] }
                let ids = try JSONDecoder().decode(VersionsRequest.self,from:payload).ids
                #expect(ids.count == 1)
                let id = try #require(ids.first)
                let revision = bytes(id) == bytes(decomposed) ? 1 : 2
                return try reply(request,json:"{\"\(id)\":\(revision)}")
            default:
                Issue.record("收到意外操作")
                return try reply(request,code:404)
            }
        }

        var results = ServiceSearchResults()
        let matches = try await ServiceSearchResults.loadMatches(team,query:"")
        results.add(matches,from:team)
        #expect(results.hits.map(\.id.document) == [bytes(decomposed),bytes(composed)])
        let first = try #require(results.hits.first)
        let wrongDocument = document(composed)
        await #expect(throws:ServiceConnection.Failure.self) {
            _ = try await first.readCurrent { _, _ in wrongDocument }
        }
        results.reconcile(team,versions:[bytes(composed):2])
        #expect(results.hits.map(\.id.document) == [bytes(composed)])
    }

    @Test func interruptionKeepsOnlyEditableDraftsAndRequiresAReopenedOriginal() throws {
        let owner = try link("team",member:"owner")
        let other = try link("team",member:"other")
        let otherSpace = try link("cloud",member:"owner")
        let older = ServiceSearchResults.Hit(link:owner,doc:document("doc"))
        let changed = ServiceSearchResults.Hit(link:owner,doc:document("doc",rev:2,body:"当前正文"))
        let readOnly = ServiceSearchResults.Hit(link:other,doc:older.doc)
        let otherOwner = ServiceSearchResults.Hit(link:other,doc:document("doc",owner:"other"))
        let copy = ServiceSearchResults.Hit(link:otherSpace,doc:older.doc)
        let edited = "我补写的一段"
        let cases: [[Data:Int]?] = [[bytes("doc"):2],nil]

        for versions in cases {
            var results = ServiceSearchResults()
            var drafts = ServiceSearchDrafts()
            results.add([older.doc],from:owner)
            results.reconcile(owner,versions:versions)
            #expect(!results.contains(older))
            let keptUnedited = drafts.keep(older.doc.body ?? "",for:older)
            let keptOwnerDraft = drafts.keep(edited,for:older)
            let keptReadOnlyDraft = drafts.keep(edited,for:readOnly)
            #expect(!keptUnedited)
            #expect(keptOwnerDraft)
            #expect(!keptReadOnlyDraft)

            results.add([changed.doc],from:owner)
            let row = try #require(results.hits.first)
            #expect(drafts.recovery(for:row) == nil)
            #expect(drafts.recovery(for:readOnly) == nil)
            #expect(drafts.recovery(for:otherOwner) == nil)
            #expect(drafts.recovery(for:copy) == nil)
            let restored = try #require(drafts.recovery(for:changed))
            #expect(restored.revision == 1)
            #expect(restored.text == edited)
            drafts.forget(changed)
            #expect(drafts.recovery(for:changed) == nil)
        }
    }

    @Test func submission409RemovesExpiredResultAndKeepsOwnerDraftRecoverable() async throws {
        let owner = try link("team",member:"owner") { request in
            #expect(request.url?.lastPathComponent == "put")
            return try reply(request,code:409)
        }
        let opened = ServiceSearchResults.Hit(link:owner,doc:document("edited"))
        let edited = "未提交的修改"
        var results = ServiceSearchResults()
        var drafts = ServiceSearchDrafts()
        results.add([opened.doc,document("unaffected")],from:owner)

        do {
            _ = try await owner.api.save(id:opened.doc.id,base:1,title:opened.doc.title,body:edited,request:"fixture")
            Issue.record("预期提交遇到 409")
        } catch {
            #expect((error as? ServiceConnection.Failure)?.code == 409)
            let invalidated = results.invalidate(opened,after:error)
            let kept = drafts.keep(edited,for:opened)
            #expect(invalidated)
            #expect(kept)
        }
        #expect(!results.contains(opened))
        #expect(results.ids(for:owner) == ["unaffected"])
        let reopened = ServiceSearchResults.Hit(link:owner,doc:document("edited",rev:2))
        #expect(drafts.recovery(for:reopened)?.text == edited)
    }

    @MainActor @Test func workspaceKeepsDraftAfterPanelClosesAndPurgesOnDisconnect() throws {
        let owner = try link("team",member:"owner")
        let peer = try link("cloud",member:"owner")
        let window = Workspace()
        window.services = [owner, peer]
        let first = try #require(window.serviceDraftSession(for:owner))
        let peerSession = try #require(window.serviceDraftSession(for:peer))
        let opened = ServiceSearchResults.Hit(link:owner,doc:document("doc"))
        let peerDoc = ServiceSearchResults.Hit(link:peer,doc:document("doc"))
        #expect(window.keepServiceDraft("关闭前编辑",for:opened,session:first))
        #expect(window.keepServiceDraft("另一空间编辑",for:peerDoc,session:peerSession))

        let reopened = ServiceSearchResults.Hit(link:owner,doc:document("doc",rev:2))
        #expect(window.serviceDraftRevision(for:reopened,session:first) == 1)
        let metadata = ServiceSearchResults.Hit(link:owner,doc:document("doc",body:nil))
        #expect(window.serviceDraftRevision(for:metadata,session:first) == nil)

        for otherWorkspace in [Workspace(), Workspace()] {
            // Another window and a newly selected library both create a fresh Workspace.
            otherWorkspace.services = [owner, peer]
            let session = try #require(otherWorkspace.serviceDraftSession(for:owner))
            #expect(otherWorkspace.serviceDraftRevision(for:reopened,session:session) == nil)
            #expect(!otherWorkspace.keepServiceDraft("过期回调",for:opened,session:first))
        }

        window.services.removeAll { $0.id == owner.id }
        #expect(window.serviceDraftRevision(for:reopened,session:first) == nil)
        #expect(!window.keepServiceDraft("断开后回调",for:opened,session:first))
        #expect(window.serviceDraftRevision(for:peerDoc,session:peerSession) == 1)

        let switched = try link("team",member:"other")
        window.services.append(switched)
        let switchedSession = try #require(window.serviceDraftSession(for:switched))
        let switchedDoc = ServiceSearchResults.Hit(link:switched,doc:document("doc",owner:"other"))
        #expect(window.serviceDraftRevision(for:switchedDoc,session:switchedSession) == nil)
        window.services.removeAll { $0.id == switched.id }
        window.services.append(owner)
        let reconnected = try #require(window.serviceDraftSession(for:owner))
        #expect(reconnected != first)
        #expect(window.serviceDraftRevision(for:reopened,session:reconnected) == nil)
        #expect(!window.keepServiceDraft("原连接回调",for:opened,session:first))
    }

    @MainActor @Test(arguments:["owner", "other", "denied"])
    func draftRecoveryRechecksAccountAndReadsCurrentOriginal(account: String) async throws {
        let owner = try link("team",member:"owner") { request in
            switch request.url?.lastPathComponent {
            case "capabilities":
                if account == "denied" { return try reply(request,code:403) }
                return try reply(request,json:"""
                {"version":1,"workspace":"team","service":"team","member":"\(account)","role":"member",\
                "paired":false,"episode":false,"remaining":0}
                """)
            case "read":
                #expect(account == "owner")
                return try reply(request,json:#"{"id":"doc","owner":"owner","title":"现有标题","rev":2,"body":"最新正文","archived":false}"#)
            default:
                Issue.record("收到意外操作")
                return try reply(request,code:404)
            }
        }
        let window = Workspace()
        window.services = [owner]
        let session = try #require(window.serviceDraftSession(for:owner))
        let original = ServiceSearchResults.Hit(link:owner,doc:document("doc"))
        #expect(window.keepServiceDraft("待核实的编辑",for:original,session:session))
        let reopened = ServiceSearchResults.Hit(link:owner,doc:document("doc",rev:2))
        if account == "owner" {
            let loaded = try await window.recoverServiceDraft(for:reopened,session:session)
            #expect(loaded?.revision == 1 && loaded?.text == "待核实的编辑")
        } else {
            do {
                _ = try await window.recoverServiceDraft(for:reopened,session:session)
                Issue.record("预期拒绝恢复草稿")
            } catch let failure as ServiceConnection.Failure {
                #expect(failure.code == 403)
            }
        }
    }

    @MainActor @Test func disconnectDuringRecoveryDiscardsTheInFlightRead() async throws {
        let window = Workspace()
        let owner = try link("team",member:"owner") { request in
            switch request.url?.lastPathComponent {
            case "capabilities":
                return try reply(request,json:#"{"version":1,"workspace":"team","service":"team","member":"owner","role":"member","paired":false,"episode":false,"remaining":0}"#)
            case "read":
                await MainActor.run { window.services.removeAll() }
                return try reply(request,json:#"{"id":"doc","owner":"owner","title":"样例","rev":1,"body":"样例正文","archived":false}"#)
            default:
                Issue.record("收到意外操作")
                return try reply(request,code:404)
            }
        }
        window.services = [owner]
        let session = try #require(window.serviceDraftSession(for:owner))
        let hit = ServiceSearchResults.Hit(link:owner,doc:document("doc"))
        #expect(window.keepServiceDraft("断开前编辑",for:hit,session:session))
        let recovered = try await window.recoverServiceDraft(for:hit,session:session)
        #expect(recovered == nil)
        #expect(window.services.isEmpty)
        window.services = [owner]
        let newSession = try #require(window.serviceDraftSession(for:owner))
        #expect(window.serviceDraftRevision(for:hit,session:newSession) == nil)
    }

    @Test func preview403ImmediatelyRemovesSourceAndItsCopyEvidence() async throws {
        let owner = try link("team",member:"owner") { request in
            #expect(request.url?.lastPathComponent == "read")
            return try reply(request,code:403)
        }
        let peer = try link("cloud")
        let document = self.document("preview")
        let opened = ServiceSearchResults.Hit(link:owner,doc:document)
        let copy = ServiceSearchResults.Hit(link:peer,doc:document)
        var results = ServiceSearchResults()
        results.add([document,self.document("another")],from:owner)
        results.add([document],from:peer)
        results.recordBody(document,for:opened)
        results.recordBody(document,for:copy)
        #expect(ServiceSearchResults.copies(in:results.hits) == [opened.id,copy.id])

        do {
            _ = try await opened.readCurrent()
            Issue.record("预期下载预览遇到 403")
        } catch {
            #expect((error as? ServiceConnection.Failure)?.code == 403)
            let invalidated = results.invalidate(opened,after:error)
            #expect(invalidated)
        }
        #expect(!results.contains(opened))
        #expect(results.hits.map(\.id) == [copy.id])
        #expect(ServiceSearchResults.copies(in:results.hits).isEmpty)
    }

    @Test func crossWorkspaceCopiesRequireCurrentBodyEvidenceRatherThanTitle() throws {
        let team = try link("team")
        let cloud = try link("cloud")
        let original = document("first")
        let copy = document("copy",title:"不同标题")
        let sameTitle = document("same-title",body:"不同正文")
        let originalHit = ServiceSearchResults.Hit(link:team,doc:original)
        let copyHit = ServiceSearchResults.Hit(link:cloud,doc:copy)
        let sameTitleHit = ServiceSearchResults.Hit(link:cloud,doc:sameTitle)
        var results = ServiceSearchResults()
        results.add([original],from:team)
        results.add([copy,sameTitle],from:cloud)

        results.recordBody(original,for:originalHit)
        results.recordBody(sameTitle,for:sameTitleHit)
        results.recordBody(document("copy",rev:2),for:copyHit)
        #expect(ServiceSearchResults.copies(in:results.hits).isEmpty)
        results.recordBody(copy,for:copyHit)
        #expect(ServiceSearchResults.copies(in:results.hits) == [originalHit.id,copyHit.id])
        #expect(results.hits.count == 3)
        #expect(results.hits.allSatisfy { $0.doc.body == nil })
    }

    @MainActor @Test func localDefaultNeverInvokesRemoteLoader() async throws {
        let team = try link("team")
        await ServiceSearchResults.search("私人查询",services:[team],load:{ _, _ in
            Issue.record("本机搜索调用了远端加载器")
            return []
        },receive:{ _, _ in
            Issue.record("本机搜索收到远端结果")
        })
    }

    @MainActor @Test func explicitSearchRetainsHealthySourceWhenPeerFails() async throws {
        let team = try link("offline")
        let cloud = try link("online")
        let match = document("remote")
        var results = ServiceSearchResults()
        await ServiceSearchResults.search("查询",services:[team,cloud],includingServices:true,load:{ link, query in
            #expect(query == "查询")
            if link.id == "offline" { throw URLError(.notConnectedToInternet) }
            return [match,match]
        }) { link, documents in
            if let documents { results.add(documents,from:link) }
            else { results.reconcile(link,versions:nil) }
        }
        #expect(results.hits.map(\.link.id) == ["online"])
        #expect(results.unavailable.map(\.workspace) == [bytes("offline")])
    }
}
