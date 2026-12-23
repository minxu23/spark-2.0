import Foundation
import Testing
@testable import SparkMac

@MainActor
struct ShelfServiceSearchTests {
    @Test func revocationClosesPreviewWhileAnotherSpaceIsPaging() async throws {
        let fixture = SearchReplay()
        let fast = try fixture.link("fast")
        let slow = try fixture.link("slow")
        let search = ShelfServiceSearch(query: "合成", sessions: [])
        let running = Task {
            await search.run(in: [fast, slow], waitForRecheck: { try await Task.sleep(for: .milliseconds(10)) })
        }
        defer {
            running.cancel()
            fixture.slowPage.continuation.finish()
            fixture.lateBody.continuation.finish()
        }

        try await waitUntil { await fixture.paging && search.results.ids(for: fast).count == 2 }
        let preview = try #require(search.results.hits.first { $0.doc.id == "preview" })
        search.open(preview)
        await search.read(try #require(search.opening))
        #expect(search.document?.body == "合成正文")
        #expect(search.loading)

        await fixture.revoke("preview")
        try await waitUntil { !search.results.contains(preview) }
        #expect(search.opening == nil)
        #expect(search.document == nil)
        #expect(search.results.ids(for: fast) == ["late"])
        #expect(search.loading)

        let late = try #require(search.results.hits.first { $0.doc.id == "late" })
        search.open(late)
        let attempt = try #require(search.opening)
        let reading = Task { await search.read(attempt) }
        try await waitUntil { await fixture.reading }
        await fixture.revoke("late")
        try await waitUntil { !search.results.contains(late) }
        #expect(search.opening == nil)
        #expect(search.document == nil)
        #expect(search.loading)

        fixture.lateBody.continuation.finish()
        await reading.value
        fixture.slowPage.continuation.finish()
        try await waitUntil { !search.loading }
        #expect(search.document == nil)
        #expect(search.opening == nil)
        #expect(search.results.ids(for: fast).isEmpty)
        #expect(search.results.ids(for: slow) == ["other"])
        running.cancel()
        await running.value
    }

    private func waitUntil(_ predicate: () async -> Bool) async throws {
        // Counts turns, not only time: in a full run, window tests can hold the main actor for seconds.
        let deadline = ContinuousClock.now + .seconds(3)
        var turns = 0
        while ContinuousClock.now < deadline || turns < 100 {
            if await predicate() { return }
            turns += 1
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await predicate(), "合成搜索未进入预期状态")
    }

    private actor SearchReplay {
        nonisolated let slowPage = AsyncStream<Void>.makeStream()
        nonisolated let lateBody = AsyncStream<Void>.makeStream()
        private(set) var paging = false
        private(set) var reading = false
        private var revoked = Set<String>()

        func revoke(_ id: String) { revoked.insert(id) }

        nonisolated func link(_ space: String) throws -> ServiceLink {
            let api = try ServiceConnection(address: "https://\(space).search-fixture.invalid",
                                            token: String(repeating: "x", count: 43)) {
                try await self.respond($0, space: space)
            }
            return ServiceLink(api: api, info: .init(version: 1, workspace: space, service: "team",
                member: "fixture-reader", role: "member", paired: false, episode: false, remaining: 0))
        }

        private func respond(_ request: URLRequest, space: String) async throws -> (Data, URLResponse) {
            let url = try #require(request.url)
            let payload = try #require(request.httpBody)
            let fields = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
            let response: [String: Any]
            switch url.lastPathComponent {
            case "search":
                if space == "fast" {
                    response = ["items": [doc("preview"), doc("late")]]
                } else if fields["after"] as? String == "" {
                    response = ["items": [doc("other")], "next": "other"]
                } else {
                    paging = true
                    for await _ in slowPage.stream {}
                    response = ["items": []]
                }
            case "versions":
                let ids = try #require(fields["ids"] as? [String])
                response = Dictionary(uniqueKeysWithValues: ids.filter { !revoked.contains($0) }.map { ($0, 1) })
            case "read":
                let id = try #require(fields["id"] as? String)
                if id == "late" {
                    reading = true
                    for await _ in lateBody.stream {}
                }
                response = doc(id)
            default:
                throw URLError(.unsupportedURL)
            }
            let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (try JSONSerialization.data(withJSONObject: response), http)
        }

        private func doc(_ id: String) -> [String: Any] {
            ["id": id, "owner": "fixture-author", "title": id, "rev": 1, "body": "合成正文", "archived": false]
        }
    }
}
