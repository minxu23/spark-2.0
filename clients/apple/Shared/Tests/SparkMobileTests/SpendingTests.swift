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

    @Test func allThatMayBeAnsweredIsHeld() throws {
        for tool in ["web_search_20250305", "openrouter:web_search"] {
            var search = URLRequest(url: URL(string: "https://example.com/v1")!)
            search.httpBody = try JSONSerialization.data(withJSONObject: ["model": "claude-sonnet-5-6", "max_tokens": 32_000, "tools": [["type": tool]]])
            let asked = Spending.asked(search)
            #expect(asked.searches == 0.02 && asked.held >= 0.32 + 0.06 + 0.02)
        }
    }

    @Test func requestsAtTheSameTimeDoNotPassTheLimitTogether() async throws {
        // Each of these may cost about $0.01.
        let spending = ready(limit: 0.1), sent = OSAllocatedUnfairLock(initialState: 0)
        let data = try JSONSerialization.data(withJSONObject: ["usage": ["input_tokens": 1]])
        let turnedAway = OSAllocatedUnfairLock(initialState: 0)
        let ask = spending.metered { _ in
            sent.withLock { $0 += 1 }
            // No answer comes back before the others were turned away, or ten seconds have passed.
            for _ in 0..<1_000 where turnedAway.withLock({ $0 }) < 11 { try await Task.sleep(for: .milliseconds(10)) }
            return (data, 200)
        }
        let request = request("claude-sonnet-5-6")
        let refused = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<20 { group.addTask { do { _ = try await ask(request); return false } catch { turnedAway.withLock { $0 += 1 }; return error is Spending.Stopped } } }
            var count = 0
            for await one in group where one { count += 1 }
            return count
        }
        #expect(sent.withLock { $0 } == 9 && refused == 11)
        // What was held came back, so the day is not over.
        #expect(spending.spent() < 0.001 && !spending.isStopped())
    }

    @Test func whatMayHaveLeftIsCountedInFull() async throws {
        let spending = ready(), request = request("claude-sonnet-5-6"), held = Spending.asked(request).held
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost] {
            _ = try? await spending.metered { _ in throw URLError(code) }(request)
        }
        #expect(spending.spent() == 0)
        for code in [URLError.Code.timedOut, .networkConnectionLost, .cancelled, .badServerResponse] {
            _ = try? await spending.metered { _ in throw URLError(code) }(request)
        }
        #expect(abs(spending.spent() - 4 * held) < 0.000_1 && spending.isEstimate())
    }

    @Test func whatWasHeldYesterdayIsNotTakenFromToday() async throws {
        let spending = ready(), request = request("claude-sonnet-5-6")
        let clock = OSAllocatedUnfairLock(initialState: Date.now)
        let tomorrow = Date.now.addingTimeInterval(86_400)
        let usage = try JSONSerialization.data(withJSONObject: ["usage": ["input_tokens": 1_000]])
        _ = try await spending.metered({ _ in
            clock.withLock { $0 = tomorrow }
            return (usage, 200)
        }, now: { clock.withLock { $0 } })(request)
        #expect(abs(spending.spent(now: tomorrow) - 0.002) < 0.000_001)
    }
}
