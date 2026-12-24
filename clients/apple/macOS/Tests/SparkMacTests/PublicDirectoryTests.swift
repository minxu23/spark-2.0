import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SparkMac

/// Replies follow the shapes returned by the stage 18 Cloud service. All content is synthetic.
actor PublicStub {
    enum Reply: Sendable {
        case json(String)
        case status(Int, String)
        case fail(URLError.Code)
        /// Answers only after `release()`, and ignores cancellation.
        case held(String)
    }
    struct Call: Sendable { let operation: String; let body: Data }

    private var replies: [String: [Reply]]
    private(set) var calls: [Call] = []
    private var gates: [CheckedContinuation<Void, Never>] = []

    init(_ replies: [String: [Reply]]) { self.replies = replies }

    /// The last reply for an operation repeats.
    func set(_ operation: String, _ value: [Reply]) { replies[operation] = value }

    var waiting: Int { gates.count }
    func release() {
        gates.forEach { $0.resume() }
        gates = []
    }

    func names() -> [String] { calls.map(\.operation).filter { $0 != "capabilities" } }

    nonisolated func bodies(_ operation: String) async throws -> sending [NSDictionary] {
        try await calls.filter { $0.operation == operation }.map {
            try #require(JSONSerialization.jsonObject(with: $0.body) as? NSDictionary)
        }
    }

    func answer(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let operation = url.lastPathComponent
        calls.append(Call(operation: operation, body: request.httpBody ?? Data()))
        guard var queue = replies[operation], let reply = queue.first else { throw URLError(.unsupportedURL) }
        if queue.count > 1 {
            queue.removeFirst()
            replies[operation] = queue
        }
        var status = 200
        let text: String
        switch reply {
        case .json(let value): text = value
        case .status(let code, let reason):
            status = code
            text = #"{"error":"\#(reason)"}"#
        case .fail(let code): throw URLError(code)
        case .held(let value):
            await withCheckedContinuation { gates.append($0) }
            text = value
        }
        return (Data(text.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

private func capabilities(role: String = "member", member: String = "m", extra: String =
    #","publicSources":true,"publicManage":false"#) -> String {
    #"{"version":1,"workspace":"w","service":"cloud","member":"\#(member)","role":"\#(role)","paired":false,"#
        + #""episode":false,"publicationHistory":true,"deletionState":"active","subscriptionSources":true,"remaining":3\#(extra)}"#
}

private let ownerExtra = #","publicSources":true,"publicManage":true"#

private func sources(followed: Bool = false, review: String = "") -> String {
    #"{"sources":[{"id":"s","name":"合成周报","kind":"info","url":"https://example.com/feed","about":"合成简介","#
        + #""revision":2,"active":true,"followed":\#(followed),"checked":1767686400,"error":""},"#
        + #"{"id":"gone","name":"合成旧刊","kind":"podcast","url":"https://example.com/old","about":"","revision":3,"#
        + #""active":false,"followed":true,"checked":0,"error":""}],"suggestions":[]\#(review)}"#
}

private func item(_ id: String, waiting: Bool = false) -> String {
    #"{"id":"\#(id)","source":"s","sourceName":"合成周报","kind":"info","title":"合成条目 \#(id)","#
        + #""url":"https://example.com/\#(id)","video":"","at":1767600000,"document":"","job":"","waiting":\#(waiting)}"#
}

private func page(_ items: [String], next: String = "null") -> String {
    #"{"items":[\#(items.joined(separator: ","))],"next":\#(next)}"#
}

private let published = #"{"id":"p","kind":"clip","title":"合成剪藏","text":"正文","nickname":"读者","created":1767600000,"withdrawn":0,"seq":1}"#
private let prepared = #"{"title":"合成剪藏","text":"正文第一段。","url":"https://example.com/post","notes":2,"images":1,"localPaths":true,"rev":4}"#

@MainActor
struct PublicDirectoryTests {
    private func link(_ stub: PublicStub, _ info: String = capabilities()) throws -> ServiceLink {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) {
            try await stub.answer($0)
        }
        return ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(info.utf8)))
    }

    private func settle(_ model: PublicDirectoryModel) async { while model.busy { await Task.yield() } }

    // Capabilities and decoding

    @Test func missingFieldsKeepTheDirectoryOff() throws {
        func info(_ json: String) throws -> ServiceConnection.Info {
            try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(json.utf8))
        }
        let old = try info(capabilities(role: "owner", extra: ""))
        #expect(old.publicSources == nil && old.publicManage == nil)
        #expect(old.canPublish && !old.canUsePublicSources && !old.canManagePublicSources)
        let member = try info(capabilities())
        #expect(member.canUsePublicSources && !member.canManagePublicSources)
        #expect(try info(capabilities(role: "owner", extra: ownerExtra)).canManagePublicSources)
        #expect(try !info(capabilities(role: "member", extra: ownerExtra)).canManagePublicSources)
        #expect(try !info(capabilities(extra: #","publicManage":true"#)).canManagePublicSources)
        for (from, to) in [(#""service":"cloud""#, #""service":"team""#), (#""paired":false"#, #""paired":true"#),
                           (#""role":"member""#, #""role":"guest""#),
                           (#""deletionState":"active""#, #""deletionState":"pending""#)] {
            #expect(try !info(capabilities().replacingOccurrences(of: from, with: to)).canUsePublicSources)
        }
    }

    @Test func takenDownFlagDecodesAsNumberOrBoolean() throws {
        func record(_ extra: String) throws -> PublicationRecord {
            try JSONDecoder().decode(PublicationRecord.self, from: Data((published.dropLast() + extra + "}").utf8))
        }
        let plain = try record("")
        #expect(plain.url == nil && !plain.hidden && plain.link == nil)
        let hidden = try record(#","url":"https://example.com/post","hidden":1"#)
        #expect(hidden.hidden && hidden.link?.absoluteString == "https://example.com/post")
        #expect(try record(#","hidden":true"#).hidden)
        #expect(try !record(#","hidden":0"#).hidden)
        #expect(try record(#","url":"javascript:alert(1)""#).link == nil)
        #expect(PublicationPage(items: [hidden], next: nil).isValid(before: nil, allowsHistory: true))
        #expect(!PublicationPage(items: [hidden], next: nil).isValid(before: nil, allowsHistory: false))
        #expect(PublicationPage(items: [hidden], next: nil).isValid(before: nil, allowsHistory: false, hidden: true))
    }

    @Test func publicAddressesRejectCredentialsAndFragments() {
        #expect(PublicLink("https://example.com/feed?a=1") != nil)
        for bad in ["http://example.com", "https://", "https://a b.com", "https://u:p@example.com",
                    "https://example.com/#x", "file:///etc/hosts", ""] {
            #expect(PublicLink(bad) == nil, Comment(rawValue: bad))
        }
    }

    // Directory

    @Test func pagingKeepsTheCursorAndListsAnItemOnce() async throws {
        let cursor = #""[1767686400, \"url:a\"]""#
        let stub = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.json(sources(followed: true))],
                               "public_latest": [.json(page([item("a"), item("b")], next: cursor)),
                                                 .json(page([item("b"), item("c")]))]])
        let link = try link(stub)
        let model = PublicDirectoryModel()
        model.reload(link)
        await settle(model)
        #expect(model.items.map(\.id) == ["a", "b"])
        #expect(model.directory?.followed.map(\.id) == ["s", "gone"])
        #expect(model.directory?.others.isEmpty == true)
        model.more(link)
        await settle(model)
        #expect(model.items.map(\.id) == ["a", "b", "c"])
        #expect(model.next == nil)
        let bodies = try await stub.bodies("public_latest")
        #expect(bodies == [[:], ["after": "[1767686400, \"url:a\"]"]])
        model.more(link)
        #expect(!model.busy)
    }

    @Test func repeatedCursorIsRejected() async throws {
        let stub = PublicStub(["public_latest": [.json(page([item("a")], next: #""same""#))]])
        let api = try link(stub).api
        await #expect(throws: ServiceConnection.Failure.self) { try await api.publicLatest(after: "same") }
    }

    @Test func inspectingAnUnfollowedSourceThenFollowing() async throws {
        let stub = PublicStub(["capabilities": [.json(capabilities())],
                               "public_sources": [.json(sources()), .json(sources(followed: true))],
                               "public_latest": [.json(page([item("a")]))],
                               "public_follow": [.json(#"{"id":"s","followed":true}"#)]])
        let link = try link(stub)
        let model = PublicDirectoryModel()
        model.show("s", on: link)
        await settle(model)
        #expect(model.filter == "s")
        let source = try #require(model.directory?.others.first)
        model.follow(source, true, on: link)
        await settle(model)
        #expect(model.directory?.followed.contains { $0.id == "s" } == true)
        #expect(model.notice.contains("已关注"))
        #expect(try await stub.bodies("public_follow") == [["id": "s", "follow": true]])
        // A source removed from the directory falls back to the followed list.
        model.show("gone", on: link)
        await settle(model)
        #expect(model.filter.isEmpty)
    }

    @Test func collectingOnlyQueuesTheItem() async throws {
        let stub = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.json(sources())],
                               "public_latest": [.json(page([item("a"), item("b")]))],
                               "public_collect": [.json(#"{"item":"url:private"}"#)]])
        let link = try link(stub)
        let model = PublicDirectoryModel()
        model.reload(link)
        await settle(model)
        model.collect(model.items[0], on: link)
        await settle(model)
        #expect(model.items.map(\.waiting) == [true, false])
        #expect(try await stub.bodies("public_collect") == [["source": "s", "id": "a"]])
        // Nothing may plan, confirm or start collection from this page.
        #expect(await stub.names() == ["public_sources", "public_latest", "public_collect"])
    }

    @Test func suggestionNeedsConfirmationAndKeepsARejectedForm() async throws {
        let stub = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.json(sources())],
                               "public_latest": [.json(page([]))],
                               "public_suggest": [.status(429, "suggestion_limit"), .json(#"{"listed":"s"}"#)]])
        let link = try link(stub)
        let model = PublicDirectoryModel()
        model.form = PublicSourceForm(mode: .suggest, name: " 合成来源 ", url: "https://example.com/new")
        model.submit(link)
        #expect(!model.busy && model.formError.contains("确认"))
        #expect(await stub.calls.isEmpty)
        model.form?.confirmed = true
        model.submit(link)
        await settle(model)
        #expect(model.form?.name == " 合成来源 " && model.formError.contains("20 条"))
        model.submit(link)
        await settle(model)
        #expect(model.form == nil && model.notice.contains("已有这个来源"))
        let expected: NSDictionary = ["name": "合成来源", "kind": "info", "url": "https://example.com/new", "note": "", "confirm": true]
        #expect(try await stub.bodies("public_suggest") == [expected, expected])
    }

    @Test func ownerManagesAndMembersCannot() async throws {
        let review = #","review":[{"id":"g","name":"合成建议","kind":"info","url":"https://example.com/g","note":"说明","created":1767600000,"state":"pending"}]"#
        let owner = capabilities(role: "owner", extra: ownerExtra)
        let stub = PublicStub(["capabilities": [.json(owner)], "public_sources": [.json(sources(review: review))],
                               "public_latest": [.json(page([]))],
                               "public_source_save": [.status(409, "duplicate_source"), .json(#"{"id":"n","revision":1}"#)],
                               "public_review": [.json(#"{"id":"g","state":"accepted","source":"x"}"#)],
                               "public_source_check": [.json(#"{"id":"s","scheduled":true}"#)],
                               "public_source_remove": [.status(409, "revision_conflict")]])
        let link = try link(stub, owner)
        let model = PublicDirectoryModel()
        model.reload(link)
        await settle(model)
        let entry = try #require(model.directory?.review?.first)
        let source = try #require(model.directory?.others.first)
        model.form = PublicSourceForm(mode: .add, name: "合成来源", kind: "podcast", url: "https://example.com/new")
        model.submit(link)
        await settle(model)
        #expect(model.form != nil && model.formError.contains("已有这个来源"))
        model.submit(link)
        await settle(model)
        #expect(model.form == nil)
        var edit = PublicSourceForm.editing(source)
        edit.about = "新简介"
        model.form = edit
        model.submit(link)
        await settle(model)
        #expect(try await stub.bodies("public_source_save") == [
            ["name": "合成来源", "kind": "podcast", "url": "https://example.com/new", "about": ""],
            ["name": "合成来源", "kind": "podcast", "url": "https://example.com/new", "about": ""],
            ["id": "s", "revision": 2, "name": "合成周报", "about": "新简介"]])
        model.review(entry, accept: true, on: link)
        await settle(model)
        model.check(source, on: link)
        await settle(model)
        #expect(model.notice.contains("已安排检查"))
        model.remove(source, on: link)
        await settle(model)
        #expect(model.notice.contains("内容已变化"))
        #expect(try await stub.bodies("public_review") == [["id": "g", "accept": true]])
        #expect(try await stub.bodies("public_source_remove") == [["id": "s", "revision": 2]])

        let memberStub = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.json(sources())],
                                     "public_latest": [.json(page([]))]])
        let memberLink = try self.link(memberStub)
        let member = PublicDirectoryModel()
        member.reload(memberLink)
        await settle(member)
        member.remove(source, on: memberLink)
        member.check(source, on: memberLink)
        member.review(entry, accept: false, on: memberLink)
        member.form = PublicSourceForm(mode: .add, name: "x", url: "https://example.com/x")
        member.submit(memberLink)
        await settle(member)
        #expect(await memberStub.names() == ["public_sources", "public_latest"])
    }

    @Test func savedChangeIsNotReportedAsFailedWhenTheRefreshFails() async throws {
        let stub = PublicStub(["capabilities": [.json(capabilities())],
                               "public_sources": [.json(sources()), .fail(.networkConnectionLost)],
                               "public_latest": [.json(page([]))],
                               "public_follow": [.json(#"{"id":"s","followed":true}"#)]])
        let link = try link(stub)
        let model = PublicDirectoryModel()
        model.reload(link)
        await settle(model)
        model.follow(try #require(model.directory?.others.first), true, on: link)
        await settle(model)
        #expect(model.notice.hasPrefix("已关注") && model.notice.contains("请刷新"))
    }

    // Service and identity switches

    @Test func lateDirectoryReplyIsDiscardedAfterASwitch() async throws {
        let old = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.held(sources(followed: true))],
                              "public_latest": [.json(page([item("old")]))]])
        let new = PublicStub(["capabilities": [.json(capabilities(member: "n"))], "public_sources": [.json(sources())],
                              "public_latest": [.json(page([item("new")]))]])
        let model = PublicDirectoryModel()
        model.reload(try link(old))
        while await old.waiting == 0 { await Task.yield() }
        model.reset()
        #expect(!model.busy)
        model.reload(try link(new, capabilities(member: "n")))
        await old.release()
        await settle(model)
        for _ in 0..<200 { await Task.yield() }
        #expect(model.items.map(\.id) == ["new"])
        #expect(model.directory?.others.map(\.id) == ["s"])
        #expect(await !old.names().contains("public_latest"))
    }

    @Test func changedIdentityOrPermissionClearsTheDirectory() async throws {
        for changed in [PublicStub.Reply.json(capabilities(member: "other")), .json(capabilities(extra: "")),
                        .status(403, "access_denied")] {
            let stub = PublicStub(["capabilities": [.json(capabilities()), changed],
                                   "public_sources": [.json(sources())], "public_latest": [.json(page([item("a")]))]])
            let link = try link(stub)
            let model = PublicDirectoryModel()
            model.reload(link)
            await settle(model)
            #expect(model.items.count == 1)
            model.collect(model.items[0], on: link)
            await settle(model)
            #expect(model.directory == nil && model.items.isEmpty)
            #expect(model.notice.contains("身份或权限已变化"))
            #expect(await !stub.names().contains("public_collect"))
        }
    }

    @Test func oldServiceIsNeverAskedForTheDirectory() async throws {
        let old = capabilities(extra: "")
        let stub = PublicStub(["capabilities": [.json(old)]])
        let model = PublicDirectoryModel()
        model.reload(try link(stub, old))
        #expect(!model.busy)
        #expect(await stub.calls.isEmpty)
    }

    /// The reply of `read` carries every attachment, so a slow line needs time for the answer too.
    @Test func readingADocumentWaitsForItsAttachments() {
        func patience(_ name: String, sending bytes: Int = 0) -> TimeInterval {
            var request = URLRequest(url: URL(string: "https://fixture.invalid/v1/" + name)!)
            request.httpBody = Data(count: bytes)
            return ServiceConnection.patience(for: request)
        }
        let reply = Double(ServiceAttachments.maximumBytes) * 4 / 3
        #expect(patience("read") >= 30 + reply / 100_000)
        #expect(patience("capabilities") == 30)
        #expect(patience("put", sending: 1_000_000) == 40)
    }

    // Recommending and publishing

    private func composed(_ link: ServiceLink) async throws -> PublicationComposer {
        let composer = PublicationComposer()
        composer.choose()
        try await composer.prepare("mine", on: link)
        composer.draft.nickname = "读者"
        composer.showPreview()
        #expect(composer.preview == nil)
        composer.draft.confirmsRights = true
        composer.showPreview()
        return composer
    }

    @Test func recommendationListsOnlyOwnDocuments() async throws {
        let stub = PublicStub(["search": [.json(#"{"items":[{"id":"b","title":"乙","rev":1,"owner":"m","archived":false},{"id":"x","title":"他人","rev":1,"owner":"o","archived":false},{"id":"z","title":"归档","rev":1,"owner":"m","archived":true}],"next":null}"#)]])
        let composer = PublicationComposer()
        composer.choose()
        try await composer.search(" 词 ", on: try link(stub))
        #expect(composer.choices?.map(\.id) == ["b"])
        #expect(try await stub.bodies("search") == [["query": "词", "after": ""]])
    }

    @Test(arguments: [(Int?.none, false), (0, false), (2, true)])
    func heicAttachmentsAreExplained(count: Int?, shown: Bool) async throws {
        let extra = count.map { ",\"heic\":\($0)}" } ?? "}"
        let stub = PublicStub(["publication_prepare": [.json(String(prepared.dropLast()) + extra)]])
        let link = try link(stub)
        let composer = PublicationComposer()
        composer.choose()
        try await composer.prepare("mine", on: link)
        let scene = PublicSceneWindow(PublicationEditor(composer: composer, link: link, busy: false, publish: {}),
                                      size: CGSize(width: 500, height: 700))
        defer { scene.close() }
        try await scene.wait("编辑页") { scene.anchor("public.history.rights") != nil }
        #expect((scene.anchor("public.recommend.heic") != nil) == shown)
    }

    @Test func retryAfterALostReceiptSendsTheSameRequest() async throws {
        let stub = PublicStub(["publication_prepare": [.json(prepared)],
                               "publication_publish": [.fail(.timedOut), .status(500, "internal"), .json(published)]])
        let link = try link(stub)
        let composer = try await composed(link)
        #expect(composer.copy?.notes == 2 && composer.copy?.localPaths == true)
        for _ in 0..<2 {
            #expect(await composer.publish(on: link) == .unknown)
            #expect(composer.attempted)
            // A post that may already exist cannot be edited into a different one.
            composer.edit()
            composer.draft.text = "后来修改的正文"
            composer.showPreview()
            #expect(composer.step == .preview && composer.preview?.text == "正文第一段。")
        }
        #expect(await composer.publish(on: link) == .published)
        #expect(!composer.isOpen)
        let bodies = try await stub.bodies("publication_publish")
        #expect(bodies.count == 3 && bodies[0] == bodies[1] && bodies[1] == bodies[2])
        let request = try #require(bodies[0]["request"] as? String)
        #expect(bodies[0] == ["request": request, "kind": "clip", "title": "合成剪藏", "text": "正文第一段。",
                              "nickname": "读者", "url": "https://example.com/post", "confirm": true,
                              "source": ["id": "mine", "rev": 4]])
    }

    @Test func changedDocumentNeedsAFreshConfirmation() async throws {
        let stub = PublicStub(["publication_prepare": [.json(prepared)],
                               "publication_publish": [.fail(.timedOut), .status(409, "revision_conflict"), .json(published)]])
        let link = try link(stub)
        let composer = try await composed(link)
        #expect(await composer.publish(on: link) == .unknown)
        guard case .refused(let message) = await composer.publish(on: link) else {
            Issue.record("应说明没有发布")
            return
        }
        #expect(message.contains("没有发布"))
        #expect(composer.step == .editing && !composer.attempted && !composer.draft.confirmsRights)
        #expect(await composer.publish(on: link) == .discarded)
        composer.showPreview()
        #expect(composer.step == .editing)
        composer.draft.confirmsRights = true
        composer.showPreview()
        #expect(await composer.publish(on: link) == .published)
        let bodies = try await stub.bodies("publication_publish")
        #expect(bodies.count == 3 && bodies[2]["source"] == nil)
        #expect(bodies[2]["request"] as? String != bodies[0]["request"] as? String)
    }

    @Test func rejectedInputCanBeEdited() async throws {
        let stub = PublicStub(["publication_prepare": [.json(prepared)],
                               "publication_publish": [.status(400, "invalid_request")]])
        let link = try link(stub)
        let composer = try await composed(link)
        guard case .refused = await composer.publish(on: link) else {
            Issue.record("应说明没有发布")
            return
        }
        #expect(!composer.attempted)
        composer.edit()
        #expect(composer.step == .editing)
        composer.draft.url = "https://example.com/#x"
        #expect(composer.draft.preview() == nil)
        composer.draft.url = " "
        #expect(composer.draft.preview()?.url == "")
    }

    @Test(arguments: [(400, "nickname_taken", "已经有人用了"), (400, "nickname_reserved", "官方"), (400, "nickname_limit", "达到上限"),
                      (400, "nickname_invalid", "看见的文字"), (413, "storage_limit", "存储空间已满")])
    func refusedNicknameOrFullAccountSaysWhy(_ code: Int, _ reason: String, _ words: String) async throws {
        let stub = PublicStub(["publication_prepare": [.json(prepared)], "publication_publish": [.status(code, reason)]])
        let link = try link(stub)
        let composer = try await composed(link)
        guard case .refused(let text) = await composer.publish(on: link) else {
            Issue.record("应说明没有发布")
            return
        }
        #expect(text.contains(words) && !composer.attempted)
        composer.edit()
        #expect(composer.step == .editing)
        #expect(ServiceConnection.Failure(code: 413, reason: "storage_limit").errorDescription?.contains("存储空间已满") == true)
    }

    @Test func onlyTheOwnerIsToldWhoPosted() throws {
        let fields = #""id":"a","kind":"article","title":"t","text":"x","nickname":"n","created":1,"withdrawn":0,"seq":1"#
        #expect(try JSONDecoder().decode(PublicationRecord.self, from: Data("{\(fields)}".utf8)).author == nil)
        #expect(try JSONDecoder().decode(PublicationRecord.self, from: Data("{\(fields),\"author\":\"abc\"}".utf8)).author == "abc")
    }

    @Test func oldServiceReceivesTheOriginalFieldsOnly() async throws {
        let stub = PublicStub(["publication_publish": [.status(400, "invalid_request"), .json(published)]])
        let link = try link(stub, capabilities(extra: ""))
        let composer = PublicationComposer()
        composer.write()
        composer.draft = PublicationDraft(title: "标题", text: "正文", nickname: "读者", confirmsRights: true)
        composer.showPreview()
        // The earlier behaviour stays: any failure locks the content and offers the same request again.
        #expect(await composer.publish(on: link) == .unknown)
        #expect(composer.attempted)
        #expect(await composer.publish(on: link) == .published)
        let body = try #require(try await stub.bodies("publication_publish").first)
        #expect(Set(body.allKeys.compactMap { $0 as? String }) == ["request", "kind", "title", "text", "nickname", "confirm"])
    }

    @Test func lateCopyAndReceiptAreDiscardedAfterASwitch() async throws {
        let stub = PublicStub(["publication_prepare": [.held(prepared), .json(prepared)],
                               "publication_publish": [.held(published)]])
        let link = try link(stub)
        let composer = PublicationComposer()
        composer.choose()
        let preparing = Task { try await composer.prepare("mine", on: link) }
        while await stub.waiting == 0 { await Task.yield() }
        composer.close()
        composer.choose()
        await stub.release()
        try await preparing.value
        #expect(composer.step == .choosing && composer.copy == nil && composer.draft.text.isEmpty)

        let second = try await composed(link)
        let publishing = Task { await second.publish(on: link) }
        while await stub.waiting == 0 { await Task.yield() }
        second.close()
        second.write()
        await stub.release()
        #expect(await publishing.value == .discarded)
        #expect(second.step == .editing && !second.attempted)
    }

    @Test func takedownListsAndReceipts() async throws {
        let hidden = published.dropLast() + #","hidden":1}"#
        let stub = PublicStub(["publication_list": [.json(page([String(hidden)]))],
                               "publication_hide": [.json(#"{"id":"p","hidden":true}"#), .json(#"{"id":"p","hidden":false}"#)]])
        let api = try link(stub, capabilities(role: "owner", extra: ownerExtra)).api
        #expect(try await api.publicationList(hidden: true).items.map(\.hidden) == [true])
        await #expect(throws: ServiceConnection.Failure.self) { try await api.publicationList() }
        #expect(try await stub.bodies("publication_list") == [["hidden": true], [:]])
        try await api.hidePublication(id: "p", hidden: true)
        try await api.hidePublication(id: "p", hidden: false)
        #expect(try await stub.bodies("publication_hide") == [["id": "p", "hidden": true, "confirm": true],
                                                              ["id": "p", "hidden": false, "confirm": true]])
    }

    /// Runs against a synthetic Cloud on 127.0.0.1. The variable holds its port and temporary credentials.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PUBLIC_SERVICE"] != nil))
    func realServiceAcceptsEveryRequest() async throws {
        struct Fixture: Decodable { let port: Int; let member, owner: String }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(
            try #require(ProcessInfo.processInfo.environment["SPARK_PUBLIC_SERVICE"]).utf8))
        func connect(_ token: String) async throws -> ServiceLink {
            let api = try ServiceConnection(address: "http://127.0.0.1:\(fixture.port)", token: token)
            return ServiceLink(api: api, info: try await api.capabilities())
        }
        let member = try await connect(fixture.member), owner = try await connect(fixture.owner)
        let model = PublicDirectoryModel(), admin = PublicDirectoryModel()
        model.reload(member)
        await settle(model)
        model.follow(try #require(model.directory?.others.first), true, on: member)
        await settle(model)
        #expect(model.items.count == 30 && model.next != nil)
        model.more(member)
        await settle(model)
        #expect(model.items.count == 35 && model.next == nil)
        model.collect(model.items[0], on: member)
        await settle(model)
        model.reload(member)
        await settle(model)
        #expect(model.items.first?.waiting == true)
        model.form = PublicSourceForm(mode: .suggest, name: "合成建议", url: "https://example.org/feed", confirmed: true)
        model.submit(member)
        await settle(model)
        #expect(model.directory?.suggestions.map(\.state) == ["pending"], Comment(rawValue: model.formError))

        admin.reload(owner)
        await settle(admin)
        #expect(admin.canManage)
        admin.review(try #require(admin.directory?.review?.first), accept: true, on: owner)
        await settle(admin)
        let added = try #require(admin.directory?.others.first { $0.name == "合成建议" })
        var edit = PublicSourceForm.editing(added)
        edit.name = "合成来源二"
        admin.form = edit
        admin.submit(owner)
        await settle(admin)
        let renamed = try #require(admin.directory?.others.first { $0.id == added.id })
        #expect(renamed.name == "合成来源二" && renamed.revision == 2)
        admin.check(renamed, on: owner)
        await settle(admin)
        #expect(admin.notice.contains("已安排检查"))
        admin.remove(renamed, on: owner)
        await settle(admin)
        #expect(admin.directory?.sources.contains { $0.id == added.id } == false)

        let composer = PublicationComposer()
        composer.choose()
        try await composer.search("", on: member)
        #expect(composer.choices?.map(\.id) == ["mine"])
        try await composer.prepare("mine", on: member)
        #expect(!composer.draft.text.contains("私人批注"))
        while composer.isLoadingPictures { try await Task.sleep(for: .milliseconds(10)) }
        #expect(composer.offered.map(\.name) == ["a.png", "b.png", "broken.png"])
        #expect(composer.canPick(0) && composer.canPick(1) && !composer.canPick(2))
        composer.pick(1, true)
        composer.draft.nickname = "读者"
        composer.draft.confirmsRights = true
        composer.showPreview()
        #expect(await composer.publish(on: member) == .published)
        // Another test may publish to the same synthetic service at the same time.
        let post = try #require(try await owner.api.publicationList().items.first { $0.kind == "clip" })
        #expect(post.link != nil && post.pictures == 1)
        #expect(try await owner.api.publishedPicture(id: post.id, position: 0).image.height == 60)
        try await owner.api.hidePublication(id: post.id, hidden: true)
        #expect(try await member.api.publicationHistory().items.first { $0.id == post.id }?.hidden == true)
        #expect(try await !member.api.publicationList().items.contains { $0.id == post.id })
        #expect(try await owner.api.publicationList(hidden: true).items.map(\.id) == [post.id])
        try await owner.api.hidePublication(id: post.id, hidden: false)
        #expect(try await member.api.publicationList().items.contains { $0.id == post.id })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_PUBLIC_SERVICE"] != nil))
    func realServiceCountsAndPlacesNotes() async throws {
        struct Fixture: Decodable { let port: Int; let member, other: String }
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(
            try #require(ProcessInfo.processInfo.environment["SPARK_PUBLIC_SERVICE"]).utf8))
        func open(_ token: String, _ id: String) async throws -> (ServiceLink, PersonalReader, PublicMarksModel) {
            let api = try ServiceConnection(address: "http://127.0.0.1:\(fixture.port)", token: token)
            let link = ServiceLink(api: api, info: try await api.capabilities())
            let reader: PersonalReader = try await api.call("reader", ["kind": "doc", "id": id])
            let model = PublicMarksModel()
            model.load(reader, on: link)
            while model.busy { try await Task.sleep(for: .milliseconds(10)) }
            return (link, reader, model)
        }
        func count(_ on: Bool, _ side: (ServiceLink, PersonalReader, PublicMarksModel)) async throws {
            side.2.count(on, side.1, on: side.0)
            while side.2.busy { try await Task.sleep(for: .milliseconds(10)) }
        }
        let mine = try await open(fixture.member, "mine"), other = try await open(fixture.other, "bobs")
        #expect(mine.2.marks == PublicMarks(listed: true, counting: false, counts: [], notes: []))
        try await count(true, other)
        try await count(true, mine)
        // The two copies have the shared paragraph at different positions.
        #expect(mine.2.marks?.counts == [.init(paragraph: 1, count: 2)])
        try await count(false, mine)
        #expect(mine.2.marks?.counting == false && mine.2.marks?.count(at: 1) == 1)

        let mark = try #require(mine.1.marks.first)
        let draft = try #require(await mine.2.draft(mark, mine.1, on: mine.0))
        #expect(draft.text == "> 正文第一段。划线\n\n我的看法" && draft.url == "https://example.com/0")
        let composer = PublicationComposer()
        composer.annotate(draft)
        composer.draft.nickname = "读者"
        composer.draft.confirmsRights = true
        composer.showPreview()
        #expect(await composer.publish(on: mine.0) == .published)
        let seen = try await open(fixture.other, "bobs")
        #expect(seen.2.marks?.notes(at: 2).map(\.remark) == ["我的看法"])
        #expect(seen.2.marks?.notes.first?.mine == false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil),
          arguments: ["subscriptions", "square", "recommend", "plaza"], [1260.0, 760.0])
    func capturesConnectedPages(_ scene: String, width: Double) async throws {
        let target = try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"])
        let review = #","review":[{"id":"g","name":"合成建议","kind":"podcast","url":"https://example.com/suggested","note":"值得关注的合成来源","created":1767600000,"state":"pending"}]"#
        let owner = capabilities(role: "owner", extra: ownerExtra)
        let post = published.dropLast() + #","url":"https://example.com/post"}"#
        let stub = PublicStub(["capabilities": [.json(owner)], "public_sources": [.json(sources(review: review))],
                               "public_latest": [.json(page([item("a"), item("b", waiting: true)], next: #""c""#))],
                               "publication_list": [.json(page([String(post)]))],
                               "search": [.json(#"{"items":[{"id":"b","title":"合成剪藏","rev":1,"owner":"m","archived":false}],"next":null}"#)]])
        let link = try link(stub, owner)
        let workspace = Workspace(local: LocalLibrary(location: try LibraryLocation(WorkflowTests().root()), articles: [], skipped: 0),
                                  defaults: try #require(UserDefaults(suiteName: testSuite("SparkPublicDirectory-\(UUID())"))))
        workspace.services = [link]
        let view: AnyView = switch scene {
        case "recommend": AnyView(PublicationHistoryView(workspace: workspace, title: "推荐我的剪藏",
                                                         initialService: link.connectionSession, start: .recommend))
        case "plaza": AnyView(PublicationHistoryView(workspace: workspace, title: "公共广场",
                                                     initialService: link.connectionSession, start: .plaza))
        default: AnyView(ManagementSubscriptions(workspace: workspace, route: scene == "square" ? .square : .subscriptions,
                                                 backTitle: "我的", navigate: { _ in }, back: {}))
        }
        let size = scene == "recommend" || scene == "plaza" ? CGSize(width: width > 1000 ? 500 : 340, height: 510)
                                                            : CGSize(width: width, height: 1300)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: view.environment(ReaderPreferences(defaults: nil))
            .background(Theme.paper).frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        let expected = scene == "square" ? [] : (scene == "recommend" ? ["search"]
            : (scene == "plaza" ? ["publication_list"] : ["public_sources", "public_latest"]))
        // The full suite shares the main thread, so wait for the requests instead of a fixed time.
        for _ in 0..<200 where await stub.names() != expected { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let folder = URL(fileURLWithPath: target).appendingPathComponent("PublicDirectory", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(image.representation(using: .png, properties: [:]))
            .write(to: folder.appendingPathComponent("\(scene)-\(Int(width)).png"))
        #expect(await stub.names() == expected)
    }

    /// Works through the real controls, from choosing a document to the confirmed post.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil), arguments: [340.0, 500.0])
    func recommendsThroughTheVisibleControls(width: Double) async throws {
        let target = try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"])
        let folder = URL(fileURLWithPath: target).appendingPathComponent("PublicDirectory", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let long = String(repeating: "合成正文，用来检查较长的公开副本能否完整核对。", count: 200)
        let stub = PublicStub(["capabilities": [.json(capabilities())],
                               "search": [.json(#"{"items":[{"id":"b","title":"合成剪藏","rev":4,"owner":"m","archived":false}],"next":null}"#)],
                               "publication_prepare": [.json(prepared.replacingOccurrences(of: "正文第一段。", with: long))],
                               "publication_publish": [.json(published)], "publication_history": [.json(page([published]))]])
        let link = try link(stub)
        let workspace = Workspace(local: LocalLibrary(location: try LibraryLocation(WorkflowTests().root()), articles: [], skipped: 0),
                                  defaults: try #require(UserDefaults(suiteName: testSuite("SparkPublicDirectory-\(UUID())"))))
        workspace.services = [link]
        let scene = PublicSceneWindow(PublicationHistoryView(workspace: workspace, title: "推荐我的剪藏",
                                                             initialService: link.connectionSession, start: .recommend),
                                      size: CGSize(width: width, height: 510))
        defer { scene.close() }
        func file(_ name: String) -> URL { folder.appendingPathComponent("\(name)-\(Int(width)).png") }

        try await scene.press("public.recommend.choose.b")
        try await scene.wait("公开昵称") { scene.field("公开昵称") != nil }
        try await scene.capture(file("editor"))
        try await scene.type("合成读者", into: "公开昵称")
        try await scene.capture(file("editor-bottom"), bottom: true)
        try await scene.press("public.history.rights")
        try await scene.press("public.history.preview")
        try await scene.capture(file("preview"))
        try await scene.capture(file("preview-bottom"), bottom: true)
        #expect(await stub.names() == ["search", "publication_prepare"])
        try await scene.press("public.history.confirmPublish")
        for _ in 0..<100 where await !stub.names().contains("publication_history") { try await Task.sleep(for: .milliseconds(50)) }
        let body = try #require(try await stub.bodies("publication_publish").first)
        #expect(body["text"] as? String == long && body["nickname"] as? String == "合成读者")
        #expect(body["source"] as? NSDictionary == ["id": "b", "rev": 4])
    }

    private func workspace(local: Bool = true) throws -> Workspace {
        let defaults = try #require(UserDefaults(suiteName: testSuite("SparkPublicDirectory-\(UUID())")))
        guard local else { return Workspace(quietDay: false, defaults: defaults) }
        return Workspace(local: LocalLibrary(location: try LibraryLocation(WorkflowTests().root()), articles: [], skipped: 0), defaults: defaults)
    }

    // Real directory without a local library

    @Test(arguments: [true, false]) func connectedDirectoryNeedsNoLocalLibrary(_ supported: Bool) async throws {
        let stub = PublicStub(["capabilities": [.json(capabilities())], "public_sources": [.json(sources(followed: true))], "public_latest": [.json(page([item("a")]))]])
        let workspace = try workspace(local: false)
        workspace.services = [try link(stub, supported ? capabilities() : capabilities(extra: ""))]
        #expect(!workspace.isLocal)
        let scene = PublicSceneWindow(ManagementSubscriptions(workspace: workspace, route: .subscriptions, backTitle: "我的",
                                                              navigate: { _ in }, back: {}), size: CGSize(width: 1000, height: 900))
        defer { scene.close() }
        if supported {
            try await scene.wait("真实目录") { await stub.names() == ["public_sources", "public_latest"] }
        } else {
            try await Task.sleep(for: .milliseconds(300))
            #expect(await stub.names().isEmpty)
        }
        if let target = ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] {
            let folder = URL(fileURLWithPath: target).appendingPathComponent("PublicDirectory", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await scene.capture(folder.appendingPathComponent(supported ? "no-library.png" : "no-library-old.png"))
        }
    }

    // Unpublished drafts

    @Test func draftStaysUntilTheConnectionEnds() async throws {
        let workspace = try workspace()
        let first = try link(PublicStub([:])), second = try link(PublicStub([:]), capabilities(member: "other"))
        workspace.services = [first, second]
        let composer = workspace.publicDrafts.composer(for: first)
        composer.write()
        composer.leave()
        #expect(!composer.isOpen, "空表单不算草稿")
        composer.write()
        composer.draft.text = "没写完的正文"
        composer.leave()
        #expect(workspace.publicDrafts.composer(for: first).draft.text == "没写完的正文")
        #expect(!workspace.publicDrafts.composer(for: second).hasDraft)
        workspace.services.removeAll { $0.connectionSession == first.connectionSession }
        #expect(!composer.isOpen && composer.draft.text.isEmpty)
        #expect(workspace.publicDrafts.composer(for: first) !== composer)
    }

    @Test func unconfirmedPostKeepsItsRequestAfterClosing() async throws {
        let stub = PublicStub(["publication_publish": [.fail(.networkConnectionLost), .json(published)]])
        let workspace = try workspace(), link = try link(stub)
        workspace.services = [link]
        let composer = workspace.publicDrafts.composer(for: link)
        composer.write()
        composer.draft = PublicationDraft(title: "标题", text: "正文", nickname: "读者", confirmsRights: true)
        composer.showPreview()
        #expect(await composer.publish(on: link) == .unknown)
        composer.leave()
        let again = workspace.publicDrafts.composer(for: link)
        #expect(again.hasDraft && again.attempted && again.step == .preview && again.message?.contains("未能确认") == true)
        again.edit()
        #expect(again.step == .preview, "结果未知时不能改内容")
        #expect(await again.publish(on: link) == .published)
        let sent = try await stub.bodies("publication_publish")
        #expect(sent.count == 2 && sent[0] == sent[1] && !again.hasDraft)
    }

    @Test func disconnectingWhilePublishingDropsTheReply() async throws {
        let stub = PublicStub(["publication_publish": [.held(published)]])
        let workspace = try workspace(), link = try link(stub)
        workspace.services = [link]
        let composer = workspace.publicDrafts.composer(for: link)
        composer.write()
        composer.draft = PublicationDraft(title: "标题", text: "正文", nickname: "读者", confirmsRights: true)
        composer.showPreview()
        let sending = Task { await composer.publish(on: link) }
        while await stub.waiting < 1 { await Task.yield() }
        #expect(await composer.publish(on: link) == .discarded, "同时只发送一次")
        workspace.services = []
        await stub.release()
        #expect(await sending.value == .discarded)
        #expect(!composer.isOpen && !composer.publishing && composer.message == nil)
        #expect(await stub.names() == ["publication_publish"])
    }

    @Test func closedPageOffersTheDraftAgain() async throws {
        let stub = PublicStub(["publication_history": [.json(page([]))], "publication_list": [.json(page([]))]])
        let workspace = try workspace(), link = try link(stub)
        workspace.services = [link]
        func open(_ start: PublicationHistoryView.Start) -> PublicSceneWindow {
            PublicSceneWindow(PublicationHistoryView(workspace: workspace, title: "发布", initialService: link.connectionSession,
                                                     start: start), size: CGSize(width: 500, height: 510))
        }
        let composer = workspace.publicDrafts.composer(for: link)
        let first = open(.mine)
        try await first.press("public.history.compose")
        try await first.type("没写完的标题", into: "标题")
        first.window.contentView = nil
        first.close()
        #expect(composer.hasDraft && composer.draft.title == "没写完的标题")

        // The square offers it as well, and leaving the form keeps it.
        let second = open(.plaza)
        try await second.press("public.draft.resume")
        try await second.wait("草稿表单") { second.field("标题")?.stringValue == "没写完的标题" }
        try await second.press("public.draft.leave")
        try await second.wait("草稿提示") { second.anchor("public.draft.resume") != nil }
        #expect(composer.hasDraft)
        second.window.contentView = nil
        second.close()

        // Opening the recommendation page returns to the draft instead of replacing it.
        let third = open(.recommend)
        defer { third.close() }
        try await third.wait("草稿表单") { third.field("标题")?.stringValue == "没写完的标题" }
        #expect(await !stub.names().contains("search"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"] != nil))
    func capturesSuggestionForm() async throws {
        let target = try #require(ProcessInfo.processInfo.environment["SPARK_SNAPSHOT_DIR"])
        let folder = URL(fileURLWithPath: target).appendingPathComponent("PublicDirectory", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let model = PublicDirectoryModel()
        let link = try link(PublicStub([:]))
        model.form = PublicSourceForm(mode: .suggest, name: "合成来源", url: "http://example.com")
        model.submit(link)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: PublicSourceFormSheet(model: model, link: link))
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        try #require(image.representation(using: .png, properties: [:])).write(to: folder.appendingPathComponent("suggest.png"))
        #expect(model.formError.contains("https://"))
    }
}
