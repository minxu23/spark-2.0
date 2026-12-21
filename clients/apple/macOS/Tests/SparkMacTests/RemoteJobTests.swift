import Foundation
import Testing
@testable import SparkMac

struct RemoteJobTests {
    typealias Job = ServiceConnection.Job

    private let legacy = #"{"version":1,"workspace":"w","service":"cloud","member":"m","role":"member","paired":false,"episode":true,"jobPause":true,"jobBatch":true,"remaining":3,"episodeTerms":{"paidModel":false,"modelCost":0,"audioUploadBytes":0,"result":"private"}}"#

    private var capable: String {
        legacy.replacingOccurrences(of: #""episode":true"#, with: #""episode":true,"taskExecution":true"#)
    }

    private func info(_ json: String) throws -> ServiceConnection.Info {
        try JSONDecoder().decode(ServiceConnection.Info.self, from: Data(json.utf8))
    }

    private func job(state: String, stage: String = "collect", location: String = "cloud",
                     actions: String, id: String = "job") throws -> Job {
        let json = #"{"id":"\#(id)","state":"\#(state)","stage":"\#(stage)","execution":{"location":"\#(location)","waitReason":"","actions":\#(actions)}}"#
        return try JSONDecoder().decode(Job.self, from: Data(json.utf8))
    }

    @Test func actionsMatchStateStageAndCapability() throws {
        let decoder = JSONDecoder()
        let old = try decoder.decode(ServiceConnection.Info.self, from: Data(legacy.utf8))
        let new = try decoder.decode(ServiceConnection.Info.self, from: Data(capable.utf8))
        let guest = try decoder.decode(ServiceConnection.Info.self, from: Data(
            capable.replacingOccurrences(of: #""role":"member""#, with: #""role":"guest""#).utf8))
        #expect(!old.canSubmitJob)
        #expect(new.jobPause == true)
        let scenarios: [(String, String, [Job.Action], String)] = [
            ("queued", "collect", [.status, .cancel, .pause], "等待中"),
            ("queued", "summarize", [.status, .cancel, .pause], "等待中"),
            ("running", "collect", [.status, .cancel, .pause], "处理中"),
            ("running", "summarize", [.status, .cancel], "处理中"),
            ("pausing", "collect", [.status, .cancel], "本阶段结束后暂停"),
            ("paused", "summarize", [.status, .cancel, .resume], "已暂停"),
            ("cancelling", "collect", [.status], "正在取消"),
            ("cancelled", "collect", [.status, .retry], "已取消"),
            ("failed", "summarize", [.status, .retry], "失败"),
            ("done", "summarize", [.status], "已完成"),
            ("future", "future", [.status], "未知状态"),
        ]
        for (state, stage, actions, label) in scenarios {
            let job = try self.job(state: state, stage: stage,
                              actions: #"["status","pause","resume","cancel","retry","reader"]"#)
            #expect(job.progressLabel.hasSuffix(label))
            #expect(Job.Action.allCases.filter { job.allows($0, info: new) } == actions)
            #expect(Job.Action.allCases.filter { job.allows($0, info: old) } == [.status])
            #expect(!job.canOpenResult(info: old))
            #expect(!Job.Action.allCases.contains { job.allows($0, info: guest) })
        }
    }

    @Test func readsRecentJobsAndDecodesActionResponses() async throws {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { request in
            let url = try #require(request.url)
            let body = try #require(request.httpBody)
            let payload = try JSONDecoder().decode([String: String].self, from: body)
            let operation = url.lastPathComponent
            #expect(request.httpMethod == "POST")
            #expect(payload == (operation == "jobs" ? [:] : ["id": "job"]))
            let state = try #require(["jobs": "queued", "status": "failed", "pause": "paused",
                                      "resume": "queued", "cancel": "cancelled", "retry": "queued"][operation])
            let job = #"{"id":"job","state":"\#(state)","stage":"collect","error":"no_captions"}"#
            let json = operation == "jobs" ? #"{"items":[\#(job)]}"# : job
            return (Data(json.utf8), try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let page: ServiceConnection.ListPage<Job> = try await api.call("jobs")
        #expect(page.items.map(\.id) == ["job"])
        let failed = try await api.job("job")
        #expect(failed.error == "no_captions")
        let supported = try info(capable)
        let queued = try job(state: "queued", actions: #"["pause","cancel"]"#)
        let paused = try job(state: "paused", actions: #"["resume"]"#)
        let retryable = try job(state: "failed", actions: #"["retry"]"#)
        #expect(try await api.applyJobAction(.pause, to: queued, info: supported, confirmed: false).state == "paused")
        #expect(try await api.applyJobAction(.resume, to: paused, info: supported, confirmed: false).state == "queued")
        #expect(try await api.applyJobAction(.cancel, to: queued, info: supported, confirmed: true).state == "cancelled")
        #expect(try await api.applyJobAction(.retry, to: retryable, info: supported, confirmed: true).state == "queued")
    }
    @Test func failsClosedBeforeSendingUnauthorizedCommands() async throws {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { _ in
            Issue.record("Unauthorized task operation reached the transport")
            throw ServiceConnection.Failure(code: 500)
        }
        let supported = try info(capable)
        let old = try info(legacy)
        let future = try info(capable.replacingOccurrences(of: #""version":1"#, with: #""version":2"#))
        let disabled = try info(capable.replacingOccurrences(of: #""taskExecution":true"#, with: #""taskExecution":false"#))
        let receipt = try job(state: "queued", actions: #"["status","cancel"]"#)
        let foreignLocation = try job(state: "queued", location: "team", actions: #"["status","cancel"]"#)
        let doneWithoutReader = try job(state: "done", actions: #"["status"]"#)
        let noStatus = try job(state: "queued", actions: #"["cancel"]"#)
        #expect(!noStatus.allows(.status, info: supported))
        #expect(old.canReadJobs && !old.canUseTaskExecution)
        #expect(!future.canReadJobs)
        for (job, info) in [(receipt, old), (receipt, future), (receipt, disabled), (foreignLocation, supported)] {
            await #expect(throws: ServiceConnection.Failure.self) {
                try await api.applyJobAction(.cancel, to: job, info: info, confirmed: true)
            }
        }
        await #expect(throws: ServiceConnection.Failure.self) {
            try await api.applyJobAction(.pause, to: receipt, info: supported, confirmed: true)
        }
        await #expect(throws: ServiceConnection.Failure.self) {
            try await api.applyJobAction(.cancel, to: receipt, info: supported, confirmed: false)
        }
        await #expect(throws: ServiceConnection.Failure.self) {
            try await api.jobResult(doneWithoutReader, info: supported)
        }
    }

    @Test(arguments: [1, 2])
    func acceptsOnlyContinuityVersionOne(version: Int) async throws {
        let capability = capable.replacingOccurrences(of: #""remaining":3"#,
            with: #""remaining":3,"continuity":{"version":\#(version),"review":true,"recent":true,"handoff":true}"#)
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { request in
            let url = try #require(request.url)
            #expect(url.lastPathComponent == "capabilities")
            return (Data(capability.utf8), try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let capabilities = try await api.capabilities()
        #expect(capabilities.continuity?.version == (version == 1 ? 1 : nil))
    }

    @Test(arguments: ["m", "another-member"])
    func readsSameResultByIDOutsideRecentJobs(owner: String) async throws {
        let api = try ServiceConnection(address: "https://fixture.invalid", token: String(repeating: "x", count: 32)) { request in
            let url = try #require(request.url)
            let data = try #require(request.httpBody)
            let payload = try JSONDecoder().decode([String: String].self, from: data)
            let response: String
            switch url.lastPathComponent {
            case "status":
                #expect(payload == ["id": "older-job"])
                response = #"{"id":"older-job","state":"done","stage":"summarize","execution":{"location":"cloud","waitReason":"","actions":["status","reader"]}}"#
            case "reader":
                #expect(payload == ["kind": "job", "id": "older-job"])
                response = #"{"kind":"job","id":"older-job","owner":"\#(owner)","title":"样例","body":"","summary":"合成小结","rev":4}"#
            default:
                Issue.record("Lookup and reader must target the specific job directly")
                throw ServiceConnection.Failure(code: 500)
            }
            return (Data(response.utf8), try #require(HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let job = try await api.job("older-job")
        let supported = try info(capable)
        if owner == "m" {
            let result = try await api.jobResult(job, info: supported)
            #expect(result.id == job.id && result.summary == "合成小结")
        } else {
            await #expect(throws: ServiceConnection.Failure.self) {
                try await api.jobResult(job, info: supported)
            }
        }
    }

}
