import Foundation
import Testing
@testable import SparkCapture

@MainActor struct CapturePolicyTests {
    @Test func A12BoundedRetries() async throws {
        for (status, expected) in [(403,2), (429,2), (503,2), (404,1), (-1,1), (200,1)] {
            var attempts = 0, waits = 0
            do {
                try await CapturePolicy.retry(wait: { waits += 1 }) {
                    attempts += 1
                    if status == -1 { throw URLError(.notConnectedToInternet) }
                    try CapturePolicy.check(status == 403 && attempts == 2 ? 200 : status)
                }
                #expect(status == 200 || status == 403)
            } catch { #expect(status != 200 && status != 403) }
            #expect(attempts == expected && waits == expected - 1)
        }
    }

    @Test func A12ChallengeVersusArticle() async throws {
        let url = URL(string:"https://news.example.org/story")!
        await #expect(throws: CapturePolicy.Blocked.self) {
            try await WebCapture().capture(url, requiresBody: true, fixture: "<title>Just a moment</title><p>Captcha</p>")
        }
        let prose = String(repeating: "A useful article about captcha design and user experience. ", count: 26)
        let page = try await WebCapture().capture(url, requiresBody: true,
            fixture:"<article><h1>Accessibility</h1><p>\(prose)</p><p>\(prose)</p></article>")
        #expect(page.markdown.contains("captcha design"))
    }

    @Test func navigationRejectsCyclesDowngradesAndExcessHops() throws {
        let root = URL(string: "https://news.example.org/a")!
        func address(_ path: String) -> URL { URL(string: path, relativeTo: root)!.absoluteURL }
        var path = CapturePolicy()
        func visit(_ url: URL, from source: URL) -> Bool { path.visit(url, from: source) }
        #expect(visit(root, from: root))
        #expect(!visit(address("#fragment"), from: root))
        #expect(visit(address("/b"), from: root))
        #expect(!visit(root, from: root))
        #expect(!visit(address("https://other.example.org/b"), from: root))
        #expect(!visit(address("http://news.example.org/a"), from: root))
        #expect(visit(address("/c"), from: root))
        #expect(!visit(address("/d"), from: root))
    }

    @Test func A13LoopsDowngradesAndRelativeLinks() async throws {
        let source = try #require(URL(string: "http://news.example.org/path/article"))
        let page = try await WebCapture().capture(source, fixture:
            "<article><h1>Read</h1><p>Body text. \(String(repeating: "Text here. ",count:40))<a href='sibling'>More</a></p></article>")
        #expect(page.url.scheme == "https")
        #expect(page.markdown.contains("https://news.example.org/path/sibling"))
    }
}
