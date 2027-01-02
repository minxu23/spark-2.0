import Foundation
import Testing
@testable import SparkMobile

struct VideoNameTests {
    private func answer(_ text: String, status: Int = 200) -> @Sendable (URLRequest) async throws -> (Data, URLResponse) {
        { request in (Data(text.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!) }
    }

    @Test func oneCollectedVideoGetsItsTitleAndChannel() async {
        let name = await VideoName.read("abcdefghijk", load: answer(#"{"title":"合成单期","author_name":"合成频道"}"#))
        #expect(name == VideoName(title: "合成单期", channel: "合成频道"))
    }

    @Test func noAnswerLeavesThePlaceholder() async {
        let refused = await VideoName.read("abcdefghijk", load: answer("Not Found", status: 404))
        let offline = await VideoName.read("abcdefghijk") { _ in throw URLError(.notConnectedToInternet) }
        #expect(refused == nil && offline == nil)
    }
}
