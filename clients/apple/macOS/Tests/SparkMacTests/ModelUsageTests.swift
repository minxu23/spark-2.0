import Foundation
import Testing
@testable import SparkMac

struct ModelUsageTests {
    private let target = ModelConnection(provider: .router, model: "fixture")

    private func fixture(_ test: (ModelUsage.Store, URLRequest) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var request = URLRequest(url: URL(fileURLWithPath: "/unused"))
        request.httpBody = Data(#"{"max_tokens":100,"prompt":"private-input"}"#.utf8)
        request.setValue("private-header", forHTTPHeaderField: "Authorization")
        try await test(.init(directory: root), request)
    }

    @Test func costsAndPrivacy() async throws {
        try await fixture { store, request in
            try store.update {
                $0.rates[ModelUsage.key(target)] = .init(input: 2, output: 4)
            }
            for response in [
                #"{"text":"private-output","usage":{"cost":0.25,"prompt_tokens":10,"completion_tokens":20}}"#,
                #"{"usage":{"input_tokens":10,"output_tokens":20}}"#,
                #"{"usage":{"cost":false}}"#
            ] {
                _ = try await store.perform(target, request: request) { _ in (Data(response.utf8), 200) }
            }
            let rows = try store.read().entries
            #expect(rows[0].amount == Decimal(25)/100)
            #expect(rows[1].amount == Decimal(1)/10000)
            #expect((rows[2].amount ?? 0) > 0)
            let json = try String(contentsOf: store.file, encoding: .utf8)
            #expect(!json.contains("private-"))
        }
    }

    @Test func reservationAndRollover() async throws {
        try await fixture { store, request in
            let first = Date(timeIntervalSince1970: 1705305600)
            let next = first.addingTimeInterval(32 * 86400)
            try store.update { $0.limit = 1 }
            func blocked() async throws {
                do {
                    _ = try await store.perform(target, request: request, date: first) { _ in
                        Issue.record("预算检查未拦截")
                        return (Data(), 200)
                    }
                    Issue.record("应拒绝发送")
                } catch is ModelUsage.Failure {}
            }
            try await blocked()
            try store.update {
                $0.rates[ModelUsage.key(target)] = .init(input: 1, output: 6000)
            }
            do {
                _ = try await store.perform(target, request: request, date: first) { _ in
                    try await blocked()
                    throw URLError(.timedOut)
                }
                Issue.record("应透传网络错误")
            } catch let error as URLError { #expect(error.code == .timedOut) }
            try await blocked()
            _ = try await store.perform(target, request: request, date: next) { _ in
                (Data(#"{"usage":{"cost":0}}"#.utf8), 503)
            }
            let rows = try store.read().entries
            #expect(rows.count == 2)
            #expect(rows[0].month != rows[1].month)
            #expect(rows.allSatisfy { ($0.amount ?? 0) > Decimal(6)/10 })
        }
    }

    @Test func concurrentLocalWriters() async throws {
        try await fixture { store, _ in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<24 {
                    group.addTask { try ModelUsage.Store(directory: store.directory).local("fixture") }
                }
                try await group.waitForAll()
            }
            let rows = try store.read().entries
            #expect(rows.count == 24)
            #expect(rows.allSatisfy { $0.amount == 0 })
        }
    }
}
