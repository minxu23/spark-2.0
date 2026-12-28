import Foundation
import Testing
@testable import SparkMobile

struct RegionalRefusalTests {
    @Test(arguments: ["google/gemini-3.1-flash-lite", "z-ai/glm-5.3-flash"])
    func namesRestrictedModelAndSuggestsTestingBeforeSaving(model: String) async throws {
        let reason = String(repeating: "x", count: 220) + " Model is NOT AVAILABLE IN YOUR REGION."
        let client = ModelClient(choice: .init(provider: .openRouter, model: model), key: "synthetic") { _ in
            (Data("{\"error\":{\"message\":\"\(reason)\"}}".utf8), 403)
        }
        do {
            _ = try await client.complete("测试")
            Issue.record("403 不应视为成功")
        } catch let error as ModelClient.Failure {
            #expect(error.isRefusal)
            #expect(error.localizedDescription.contains(model))
            #expect(error.localizedDescription.contains("当前地区"))
            #expect(error.localizedDescription.contains("点「测试一下」，成功后再保存"))
        }
    }

    @Test(arguments: [401, 403])
    func keepsOrdinaryRefusalsSeparateAndRedactsTheKey(status: Int) async throws {
        let token = "synthetic-token"
        let reason = status == 403 ? "Permission denied" : "Model is not available in your region"
        let client = ModelClient(choice: .init(provider: .openRouter, model: "example/model"), key: token) { _ in
            (Data("{\"error\":{\"message\":\"\(reason): \(token)\"}}".utf8), status)
        }
        do {
            _ = try await client.complete("测试")
            Issue.record("拒绝响应不应视为成功")
        } catch let error as ModelClient.Failure {
            #expect(error.isRefusal)
            #expect(!error.localizedDescription.contains("当前地区"))
            #expect(error.localizedDescription.contains(reason))
            #expect(!error.localizedDescription.contains(token))
        }
    }
}
