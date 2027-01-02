import Testing
import Foundation
@testable import SparkMac

struct FeedBodyTests {
    @Test func scriptsAreNoTextAndParagraphsAreKept() throws {
        let xml = "<rss><channel><item><title>T</title><link>https://example.org/a</link><description><![CDATA[<p>Before.</p><style>p{}</style><script type=\"text/javascript\">if (a == b) { draw() }</script><noscript>Enable it</noscript><p>After.</p>]]></description></item></channel></rss>"
        let body = try #require(try FeedParser().parse(Data(xml.utf8)).first).body
        #expect(!body.contains("==") && !body.contains("draw") && !body.contains("p{}") && !body.contains("Enable"))
        let paragraphs = body.components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
        #expect(paragraphs == ["Before.","After."])
    }
}
