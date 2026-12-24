import Foundation
import SwiftUI
import Testing

@testable import SparkMac

struct RemoteWorkbenchTests {
    private let capabilityJSON = #"{"version":1,"workspace":"w","service":"team","member":"m","role":"member","paired":false,"episode":true,"episodeTerms":{"paidModel":false,"modelCost":0,"audioUploadBytes":0,"result":"private"},"remaining":100}"#

    private func info(batch: Bool?, role: String = "member", execution: Bool? = true) throws -> ServiceConnection.Info {
        var fields = try #require(JSONSerialization.jsonObject(with: Data(capabilityJSON.utf8)) as? [String: Any])
        fields["jobBatch"] = batch
        fields["jobPause"] = true
        fields["taskExecution"] = execution
        fields["role"] = role
        return try JSONDecoder().decode(ServiceConnection.Info.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private func job(_ id: String, state: String = "queued", revision: Int? = 1) throws -> ServiceConnection.Job {
        var fields: [String: Any] = ["id": id, "state": state, "stage": "collect"]
        fields["revision"] = revision
        fields["execution"] = ["location": "team", "waitReason": "", "actions": ["status", "cancel", "pause", "retry"]] as [String: Any]
        return try JSONDecoder().decode(ServiceConnection.Job.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    @Test func supportsOnlyOneAuthorizedVersionedBatch() throws {
        let enabled = try info(batch: true)
        let jobs = try (1...101).map { (index: Int) in try job("j\(index)", revision: index) }
        #expect(RemoteJobBatch(action: .pause, jobs: Array(jobs.prefix(100)), info: enabled)?.items.count == 100)
        #expect(RemoteJobBatch(action: .pause, jobs: jobs, info: enabled) == nil)
        #expect(RemoteJobBatch(action: .pause, jobs: [jobs[0], jobs[0]], info: enabled) == nil)
        #expect(RemoteJobBatch(action: .status, jobs: [jobs[0]], info: enabled) == nil)
        #expect(RemoteJobBatch(action: .pause, jobs: [try job("legacy", revision: nil)], info: enabled) == nil)
        let done = try job("done", state: "done")
        #expect(!RemoteJobBatch.isSelectable(done, info: enabled))
        #expect(RemoteJobBatch(action: .pause, jobs: [jobs[0], done], info: enabled) == nil)
        for disabled in [try info(batch: nil), try info(batch: false), try info(batch: true, role: "guest"),
                         try info(batch: true, execution: nil), try info(batch: true, execution: false)] {
            #expect(RemoteJobBatch(action: .cancel, jobs: [jobs[0]], info: disabled) == nil)
        }
    }

    @Test(arguments: [200, 409])
    func atomicRequestAndConflictReload(status: Int) async throws {
        let calls = Calls()
        let api = try fixtureAPI { request in
            let url = try #require(request.url)
            let operation = url.lastPathComponent
            await calls.append(operation)
            let data = try #require(request.httpBody)
            let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            if operation == "job_batch" {
                #expect(body["action"] as? String == "retry")
                let items = try #require(body["items"] as? [[String: Any]])
                #expect(items.map { $0["id"] as? String } == ["a", "b"])
                #expect(items.map { $0["revision"] as? Int } == [4, 9])
                #expect(body.count == 2)
            } else {
                #expect(operation == "jobs" && body.isEmpty)
            }
            return try reply(url, status: operation == "job_batch" ? status : 200,
                             body: #"{"items":[{"id":"a","stage":"collect","state":"queued","revision":10}]}"#)
        }
        let batch = try #require(RemoteJobBatch(action: .retry,
            jobs: [job("a", state: "failed", revision: 4), job("b", state: "cancelled", revision: 9)],
            info: info(batch: true)))
        await #expect(throws: ServiceConnection.Failure.self) {
            try await api.applyBatch(batch, confirmed: false)
        }
        #expect(await calls.operations.isEmpty)
        let result = try await api.applyBatch(batch, confirmed: true)
        #expect(result.page.items.first?.revision == 10)
        #expect(result.conflict == (status == 409))
        #expect(await calls.operations == (status == 409 ? ["job_batch", "jobs"] : ["job_batch"]))
    }

    /// Another model is not a conflict with the list. The member has to hear the reason.
    @Test func changedModelStopsTheBatch() async throws {
        let api = try fixtureAPI { request in
            let url = try #require(request.url)
            #expect(url.lastPathComponent == "job_batch")
            return try reply(url, status: 409, body: #"{"error":"terms_changed"}"#)
        }
        let batch = try #require(RemoteJobBatch(action: .retry, jobs: [job("a", state: "failed", revision: 4)], info: info(batch: true)))
        do {
            _ = try await api.applyBatch(batch, model: "M-1", confirmed: true)
            Issue.record("应当拒绝")
        } catch let error as ServiceConnection.Failure { #expect(error.modelChanged) }
    }

    @MainActor @Test func scheduleConfirmationWireAndRefresh() async throws {
        let calls = Calls()
        let enabledJSON = capabilityJSON.replacingOccurrences(of: #""remaining":100"#,
            with: #""remaining":100,"subscriptionSources":true,"subscriptionAutomation":true"#)
        let old = inbox(interval: 0, automationRevision: 3, autoCollect: false)
        let updated = inbox(interval: 360, automationRevision: 4, autoCollect: true)
        let api = try fixtureAPI { request in
            let url = try #require(request.url)
            let operation = url.lastPathComponent
            await calls.append(operation)
            switch operation {
            case "capabilities": return try reply(url, body: enabledJSON)
            case "subscription_inbox": return try reply(url, body: old)
            default:
                #expect(operation == "subscription_schedule")
                let body = try #require(JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any])
                #expect(body["ids"] as? [String] == ["s"])
                #expect(body["revisions"] as? [Int] == [3])
                #expect(body["interval"] as? Int == 360)
                #expect(body["autoCollect"] as? Bool == true)
                #expect(body.count == 4)
                return try reply(url, body: updated)
            }
        }
        let link = ServiceLink(api: api, info: try JSONDecoder().decode(ServiceConnection.Info.self,
            from: Data(enabledJSON.utf8)))
        let model = RemoteSubscriptionModel()
        try await model.verify(link)
        try await model.load(link)
        let source = try #require(model.inbox?.sources.first)
        var draft = try #require(RemoteScheduleDraft(source))
        draft.interval = 360
        draft.autoCollect = true
        let request = draft
        await #expect(throws: ServiceConnection.Failure.self) {
            try await model.schedule(request, on: link, confirmed: false)
        }
        try await model.schedule(request, on: link, confirmed: true)
        #expect(model.inbox?.sources.first?.automationRevision == 4)
        #expect(model.inbox?.sources.first?.nextCheck == 1_800_000_000)
        #expect(model.inbox?.sources.first?.lastRun == "queued")
        #expect(model.inbox?.sources.first?.lastQueued == 2)
        await #expect(throws: ServiceConnection.Failure.self) {
            try await model.schedule(request, on: link, confirmed: true)
        }
        #expect(await calls.operations == ["capabilities", "subscription_inbox", "subscription_schedule"])
    }

    @Test func oldAndUnauthorizedSourcesDoNotOfferAutomation() async throws {
        #expect(try !info(batch: nil).canAutomateSubscriptions)
        let json = inbox(interval: 60, automationRevision: 3, autoCollect: false)
        let legacy = json.replacingOccurrences(of: #","interval":60"#, with: "")
        let single = json.replacingOccurrences(of: #""id":"s""#, with: #""id":"single-s""#)
        let information = json.replacingOccurrences(of: #""kind":"podcast""#, with: #""kind":"info""#)
        let decoder = JSONDecoder()
        #expect(RemoteScheduleDraft(try decoder.decode(RemoteSubscription.self, from: Data(legacy.utf8)).sources[0]) == nil)
        #expect(RemoteScheduleDraft(try decoder.decode(RemoteSubscription.self, from: Data(single.utf8)).sources[0]) == nil)
        let source = try decoder.decode(RemoteSubscription.self, from: Data(information.utf8)).sources[0]
        var draft = try #require(RemoteScheduleDraft(source))
        draft.autoCollect = true
        let request = draft
        let api = try fixtureAPI { _ in
            Issue.record("An information source cannot request automated processing")
            throw ServiceConnection.Failure(code: 500)
        }
        await #expect(throws: ServiceConnection.Failure.self) {
            try await api.scheduleSubscription(request, source: source, confirmed: true)
        }
    }

    @MainActor @Test func compactWorkbenchFitsAllPalettes() throws {
        let previous = PaletteSelection.app.value
        defer { PaletteSelection.app.value = previous }
        let box = try JSONDecoder().decode(RemoteSubscription.self,
            from: Data(inbox(interval: 360, automationRevision: 3, autoCollect: true).utf8))
        let jobs = try [job("a"), job("b", state: "failed"), job("c", state: "done")]
        #expect(jobs.filter(RemoteWorkSection.failed.includes).map(\.id) == ["b"])
        #expect(jobs.filter(RemoteWorkSection.results.includes).map(\.id) == ["c"])
        for palette in AppPalette.allCases {
            PaletteSelection.app.value = palette
            let view = VStack(alignment: .leading) {
                RemoteWorkNavigation(selection: .overview) { _ in }
                RemoteWorkOverview(jobs: jobs, inbox: box, open: { _ in },
                                   openPending: {}, openCollected: {})
                RemoteScheduleStatus(source: box.sources[0])
            }
            .padding(12)
            .foregroundStyle(Theme.ink)
            .background(Theme.paper)
            let renderer = ImageRenderer(content: view)
            renderer.proposedSize = ProposedViewSize(width: 340, height: nil)
            let image = try #require(renderer.cgImage)
            #expect(image.width <= 340 && image.height > 100)
        }
    }

    private func inbox(interval: Int, automationRevision: Int, autoCollect: Bool) -> String {
        #"{"version":"v","service":"team","episode":true,"items":[],"sources":[{"id":"s","name":"样例播客","kind":"podcast","url":"https://fixture.invalid","group":"","error":"","revision":1,"checked":1700000000,"interval":\#(interval),"autoCollect":\#(autoCollect),"automationRevision":\#(automationRevision),"nextCheck":1800000000,"lastRun":"queued","lastQueued":2}]}"#
    }
}

private actor Calls {
    private(set) var operations: [String] = []
    func append(_ operation: String) { operations.append(operation) }
}

private func fixtureAPI(_ transport: @escaping ServiceConnection.Transport) throws -> ServiceConnection {
    try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32),
                          transport: transport)
}

private func reply(_ url: URL, status: Int = 200, body: String) throws -> (Data, URLResponse) {
    (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
}
