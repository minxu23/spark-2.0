import Foundation
import os
import Testing
@testable import SparkMobile

/// 「联网与花费」. No real service is asked.
@MainActor @Suite final class SpendingTests {
    private nonisolated let root = FileManager.default.temporaryDirectory.appending(path: "spark-spending-" + UUID().uuidString)

    deinit { try? FileManager.default.removeItem(at: root) }

    private func request(_ model: String, host: String = "api.anthropic.com") -> URLRequest {
        var request = URLRequest(url: URL(string: "https://\(host)/v1")!)
        request.httpBody = Data(#"{"model":"\#(model)","max_tokens":1000,"messages":[]}"#.utf8)
        return request
    }

    private func load(_ usage: [String: Any], sent: OSAllocatedUnfairLock<Int>) -> Assistant.Load {
        let data = try! JSONSerialization.data(withJSONObject: ["usage": usage])
        return { _ in
            sent.withLock { $0 += 1 }
            return (data, 200)
        }
    }

    private func ready(limit: Double = 1) -> Spending {
        let spending = Spending()
        spending.open(root)
        spending.turn(on: true)
        spending.set(limit: limit)
        return spending
    }

    @Test func offAtFirstWithOneDollarAndNothingIsSent() async {
        let spending = Spending(), sent = OSAllocatedUnfairLock(initialState: 0)
        spending.open(root)
        #expect(!spending.isOn && spending.limit == 1)
        await #expect(throws: Spending.Stopped.self) { _ = try await spending.metered(self.load([:], sent: sent))(self.request("claude-sonnet-5-6")) }
        #expect(sent.withLock { $0 } == 0)
    }

    @Test func usageAndSearchesAreAddedUpAndKept() async throws {
        let spending = ready(), sent = OSAllocatedUnfairLock(initialState: 0)
        let ask = spending.metered(load(["input_tokens": 100_000, "output_tokens": 10_000, "server_tool_use": ["web_search_requests": 2]], sent: sent))
        _ = try await ask(request("claude-sonnet-5-6"))
        #expect(abs(spending.spent() - 0.32) < 0.000_1 && spending.isEstimate() && !spending.isAssumed())
        let again = Spending()
        again.open(root)
        #expect(again.spent() == spending.spent() && again.isOn)
        // Another day begins with nothing.
        #expect(again.spent(now: .now.addingTimeInterval(86_400)) == 0)
    }

    @Test func theLimitStopsUntilTheNextDay() async throws {
        let spending = ready(limit: 0.5), sent = OSAllocatedUnfairLock(initialState: 0)
        let ask = spending.metered(load(["input_tokens": 240_000, "output_tokens": 0], sent: sent))
        _ = try await ask(request("claude-sonnet-5-6"))
        _ = await #expect(throws: Spending.Stopped.self) { _ = try await ask(self.request("claude-opus-5-6-20261101")) }
        #expect(sent.withLock { $0 } == 1 && spending.isStopped() && spending.words().contains("明天恢复"))
        let tomorrow = spending.metered(load(["input_tokens": 10], sent: sent), now: { .now.addingTimeInterval(86_400) })
        _ = try await tomorrow(request("claude-sonnet-5-6"))
        #expect(sent.withLock { $0 } == 2)
    }

    @Test func anUnknownModelIsNeverFree() async throws {
        let spending = ready(), sent = OSAllocatedUnfairLock(initialState: 0)
        _ = try await spending.metered(load(["prompt_tokens": 10_000, "completion_tokens": 1_000], sent: sent))(request("some/model", host: "example.com"))
        #expect(abs(spending.spent() - 0.15) < 0.000_1 && spending.isAssumed())
        // What OpenRouter says it took counts as it is.
        _ = try await spending.metered(load(["cost": 0.2, "prompt_tokens": 1], sent: sent))(request("some/model", host: "openrouter.ai"))
        #expect(abs(spending.spent() - 0.35) < 0.000_1)
        // GitHub costs nothing.
        _ = try await spending.metered(load([:], sent: sent))(request("x", host: "api.github.com"))
        #expect(abs(spending.spent() - 0.35) < 0.000_1)
        #expect(Spending.price("anthropic/claude-sonnet-5.6").input == 2)
    }
}
