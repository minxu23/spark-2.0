import Foundation
import SparkCore
import Testing
@testable import SparkMac

@MainActor struct CloudResearchTests {
    @Test func failuresAreToldAsOnPhones() throws {
        #expect(ConnectedResearch.problem(ServiceConnection.Failure(code: 503, reason: "research_disabled")) as? ReadingProblem == .refused(status: 503, reason: "research_disabled"))
        #expect(ConnectedResearch.problem(URLError(.cannotConnectToHost)) as? ReadingProblem == .unreachable)
        // It may have arrived, so nobody may say that nothing was started.
        #expect(ConnectedResearch.problem(URLError(.timedOut)) as? ReadingProblem == .lost)
        #expect(ConnectedResearch.problem(URLError(.networkConnectionLost)) as? ReadingProblem == .lost)
        #expect(ConnectedResearch.problem(URLError(.cancelled)) is CancellationError)
    }

    /// Runs against a real service without a real model: start `tools/pairing-live.py`, send it `research`,
    /// and pass on `page` and `owner` of what it writes.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_RESEARCH_SERVICE"] != nil)) func fromTheQuestionToTheReport() async throws {
        let environment = ProcessInfo.processInfo.environment
        let api = try ServiceConnection(address: #require(environment["SPARK_RESEARCH_SERVICE"]), token: #require(environment["SPARK_RESEARCH_TOKEN"]))
        let service = ConnectedResearch(api: api), model = CloudResearch(service, isPhone: false)
        await model.load()
        #expect(model.entry == .ready && model.canTrack && !model.hasSmallModel)
        let shelf = try await service.researchShelf(query: "", after: "")
        model.question = "合成问题"
        for item in shelf.items.prefix(3) { #expect(model.toggle(item)) }
        await model.prepare()
        #expect(model.note == nil && (model.offer?.most ?? 0) > 0)
        #expect(await model.start())
        let task = try #require(model.tasks?.first)
        for _ in 0..<60 where model.tasks?.first?.isOpen == true {
            try await Task.sleep(for: .milliseconds(500))
            await model.load()
        }
        let done = try #require(model.tasks?.first { $0.id == task.id })
        #expect(done.words == "报告已写好" && done.progress.spent > 0 && done.progress.spent <= done.limit)
        #expect(try await api.read(#require(done.progress.result)).body?.isEmpty == false)

        (model.question, model.kind) = ("合成", .tracking)
        #expect(await model.start())
        let tracking = try #require(model.tasks?.first { $0.kind == .tracking })
        #expect(try await model.findings(tracking.id).items.isEmpty)
        await model.stop(tracking)
        #expect(model.tasks?.first { $0.id == tracking.id }?.words == "已停止" && model.problem == nil)
    }
}
