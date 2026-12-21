import Foundation
import Testing
@testable import SparkMac

struct ServiceArchiveTests {
    @MainActor @Test func listsOwnedMetadataAndConfirmsArchiveThenPrivateRestore() async throws {
        let shared = (0..<100).map { index -> [String:Any] in
            ["id":"a" + String(format:"%03d", index), "owner":"other", "title":"同名文档", "rev":2, "archived":false]
        }
        let (archive, wire) = try fixture([
            .capabilities(),
            .init("pull", payload:["after":""], response:["items":shared, "next":"a099"]),
            page([entry("b", rev:4), entry("c", rev:7, archived:true), entry("d", rev:2, owner:"other")], after:"a099"),
            .capabilities(),
            mutation("archive", rev:4, response:["id":"b", "rev":5, "archived":true]),
            .capabilities(),
            mutation("restore", rev:5, response:["id":"b", "rev":6, "archived":false])
        ])

        await archive.reload()
        #expect(archive.loaded)
        #expect(archive.entries.map(\.id) == ["b", "c"])
        #expect(archive.entries.filter(\.archived).map(\.id) == ["c"])
        let selected = try #require(archive.entries.first)
        #expect(selected.confirmation.contains("共享授权将撤销"))
        #expect(await wire.operations == ["capabilities", "pull", "pull"])

        await archive.confirm(selected)
        let archived = try #require(archive.entries.first)
        #expect(archived.archived && archived.rev == 5)
        #expect(archived.confirmation.contains("仅自己可见"))
        #expect(archived.confirmation.contains("原共享授权不会恢复"))
        await archive.confirm(selected)
        #expect(await wire.operations.last == "archive")

        await archive.confirm(archived)
        #expect(archive.entries.first == entry("b", rev:6))
        #expect(archive.entries.last == entry("c", rev:7, archived:true))
        #expect(archive.message.contains("已恢复为私有文档"))
        #expect(await wire.finished)
    }

    @MainActor @Test(arguments:[false, true])
    func conflictKeepsOriginalSelectionUntilRefresh(archived: Bool) async throws {
        let initial = entry("b", rev:4, archived:archived)
        let changed = entry("b", title:"另一端版本", rev:5, archived:archived)
        let other = entry("c", rev:1)
        let operation = archived ? "restore" : "archive"
        let (archive, wire) = try fixture([
            .capabilities(), page([initial, other]),
            .capabilities(), mutation(operation, rev:4, status:409, response:["error":"revision_conflict"]),
            .capabilities(), page([changed, other]),
            .capabilities(), mutation(operation, rev:5, response:["id":"b", "rev":6, "archived":!archived])
        ])

        await archive.reload()
        await archive.confirm(initial)
        #expect(archive.entries == [initial, other])
        #expect(!archive.canConfirm(initial))
        #expect(archive.canConfirm(other))
        #expect(archive.message.contains("刷新后重新确认"))
        await archive.confirm(initial)
        #expect(await wire.operations.count == 4)

        await archive.reload()
        #expect(archive.entries == [changed, other])
        await archive.confirm(initial)
        #expect(await wire.operations.count == 6)
        await archive.confirm(changed)
        #expect(archive.entries == [entry("b", title:"另一端版本", rev:6, archived:!archived), other])
        #expect(await wire.finished)
    }

    @MainActor @Test func refusesForeignEntriesGuestsAndChangedAccounts() async throws {
        let owned = entry("b", rev:4)
        let (archive, wire) = try fixture([.capabilities(), page([owned]), .capabilities(member:"different")])
        let api = archive.link.api
        do {
            _ = try await api.changeArchiveState(entry("other", rev:2, owner:"other"), for:archive.link.info)
            Issue.record("Accepted an entry owned by another member")
        } catch let error as ServiceConnection.Failure { #expect(error.code == 404) }
        await #expect(throws:ServiceConnection.Failure.self) { _ = try await api.archiveEntries(for:account(role:"guest")) }
        #expect(await wire.operations.isEmpty)

        await archive.reload()
        await archive.confirm(owned)
        #expect(archive.entries.isEmpty)
        #expect(!archive.loaded)
        #expect(await wire.operations == ["capabilities", "pull", "capabilities"])
        #expect(await wire.finished)
    }

    @MainActor @Test func lostReceiptRequiresReadingCurrentStateBeforeAnotherMutation() async throws {
        let initial = entry("b", rev:4)
        let committed = entry("b", rev:5, archived:true)
        let (archive, wire) = try fixture([
            .capabilities(), page([initial]),
            .capabilities(), mutation("archive", rev:4, status:nil, response:[:]),
            .capabilities(), page([committed])
        ])
        await archive.reload()
        await archive.confirm(initial)
        #expect(archive.entries == [initial])
        #expect(!archive.canConfirm(initial))
        #expect(archive.message.contains("未能确认归档结果"))
        await archive.confirm(initial)
        #expect(await wire.operations.count == 4)

        await archive.reload()
        #expect(archive.entries == [committed])
        #expect(await wire.finished)
    }

    private func entry(_ id: String, title: String = "同名文档", rev: Int, archived: Bool = false,
                       owner: String = "me") -> ServiceConnection.ArchiveEntry {
        .init(id:id, owner:owner, title:title, rev:rev, archived:archived)
    }

    private func account(role: String) -> ServiceConnection.Info {
        .init(version:1, workspace:"space", service:"team", member:"me", role:role,
              paired:true, episode:false, remaining:0)
    }

    private func page(_ entries: [ServiceConnection.ArchiveEntry], after: String = "") throws -> Step {
        let items = entries.map { entry -> [String:Any] in
            ["id":entry.id, "owner":entry.owner, "title":entry.title, "rev":entry.rev, "archived":entry.archived]
        }
        return try .init("pull", payload:["after":after], response:["items":items, "next":NSNull()])
    }

    private func mutation(_ op: String, rev: Int, status: Int? = 200, response: [String:Any]) throws -> Step {
        try .init(op, payload:["id":"b", "rev":rev], response:response, status:status)
    }

    @MainActor private func fixture(_ steps: [Step]) throws -> (ServiceArchive, Wire) {
        let wire = Wire(steps)
        let api = try ServiceConnection(address:"http://127.0.0.1", token:String(repeating:"t", count:32)) {
            try await wire.respond($0)
        }
        return (ServiceArchive(link:.init(api:api, info:account(role:"member"))), wire)
    }

    private struct Step: Sendable {
        let op: String
        let request, response: Data
        let status: Int?

        init(_ op: String, payload: [String:Any] = [:], response: [String:Any], status: Int? = 200) throws {
            self.op = op
            self.request = try JSONSerialization.data(withJSONObject:payload, options:[.sortedKeys, .withoutEscapingSlashes])
            self.response = try JSONSerialization.data(withJSONObject:response)
            self.status = status
        }

        static func capabilities(member: String = "me") throws -> Self {
            try .init("capabilities", response:["version":1, "workspace":"space", "service":"team", "member":member,
                                                 "role":"member", "paired":true, "episode":false, "remaining":0])
        }
    }

    // Exercise the v1 wire format with synthetic data and no sockets or filesystem.
    private actor Wire {
        let steps: [Step]
        private(set) var operations = [String]()
        var finished: Bool { operations.count == steps.count }

        init(_ steps: [Step]) { self.steps = steps }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let index = operations.count
            let url = try #require(request.url)
            operations.append(url.lastPathComponent)
            try #require(index < steps.count)
            let step = steps[index]
            #expect(url.path == "/v1/" + step.op)
            #expect(request.httpMethod == "POST")
            let body = try #require(request.httpBody)
            let payload = try JSONSerialization.jsonObject(with:body)
            let sorted = try JSONSerialization.data(withJSONObject:payload, options:[.sortedKeys, .withoutEscapingSlashes])
            #expect(sorted == step.request)
            guard let status = step.status else { throw URLError(.networkConnectionLost) }
            let response = try #require(HTTPURLResponse(url:url, statusCode:status, httpVersion:"HTTP/1.1", headerFields:nil))
            return (step.response, response)
        }
    }
}
