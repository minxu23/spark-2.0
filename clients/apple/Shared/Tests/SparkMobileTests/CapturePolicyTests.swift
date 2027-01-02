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

    @Test func onlyMediumsWayThereAndBackMayLeaveTheSite() throws {
        let origin = URL(string: "https://pub.example.net/story")!
        func passes(_ address: String, from source: URL? = nil) -> Bool { CapturePolicy.isMediumIdentity(URL(string: address)!, from: source ?? origin) }
        let back = "redirectUrl=https%3A%2F%2Fpub.example.net%2Fstory"
        #expect(passes("https://medium.com/m/global-identity-2?" + back))
        #expect(!passes("https://medium.com/m/global-identity-2?redirectUrl=https%3A%2F%2Fother.example.net%2F"))
        #expect(!passes("https://medium.com/m/global-identity-2"))
        #expect(!passes("https://medium.com/m/signin?" + back))
        #expect(!passes("https://medium.example.org/m/global-identity-2?" + back))
        #expect(!passes("http://medium.com/m/global-identity-2?" + back))
    }

    @Test func aMediumStoryForMembersIsNotTakenAsTheWholeArticle() async throws {
        let prose = String(repeating: "The part that everybody may read says little about the rest of the story. ", count: 20)
        let article = "<article><h1>Story</h1><p>\(prose)</p><p>\(prose)</p></article>"
        let medium = URL(string: "https://medium.com/@writer/story")!
        await #expect(throws: CaptureFailure.self) {
            try await WebCapture().capture(medium, requiresBody: true, fixture: "<title>Story</title><article><p>Member-only story</p></article>" + article)
        }
        let open = try await WebCapture().capture(medium, requiresBody: true, fixture: "<title>Story</title>" + article)
        #expect(open.markdown.contains("everybody may read"))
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
