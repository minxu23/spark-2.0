import Foundation
import Testing
import WebKit
import SparkCapture
@testable import SparkMobile

@MainActor struct WeChatDesktopTests {
    let url = URL(string: "https://mp.weixin.qq.com/s/abcd_1-A")!

    @Test func onlyPublicWeChatArticles() async throws {
        #expect(SitePages.articleURL(URL(string: url.absoluteString + "，")!) == url)
        #expect(SitePages.articleURL(URL(string: "https://mp.weixin.qq.com.evil.com/s/abc")!) == nil)
        #expect(SitePages.articleURL(URL(string: "https://other.mp.weixin.qq.com/s/abc")!) == nil)
        #expect(SitePages.articleURL(URL(string: "https://mp.weixin.qq.com/settings")!) == nil)
        let values = ["", "<p>测试正文</p>", "标题", "公众号", "1700000000", "", ""]
        let page = try await SitePages.weChatResult(url, values, at: url)
        #expect(page.markdown.contains("测试正文") && page.author == "公众号" && !page.published.isEmpty)
        for path in ["s/different","s?foo=1","s?mid=123","mp/wappoc_appmsgcaptcha","login"] {
            let other = URL(string: "https://mp.weixin.qq.com/" + path)!
            await #expect(throws: SitePages.Failure.self) { try await SitePages.weChatResult(url, values, at: other) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SPARK_WECHAT_FIXTURE"] != nil))
    func isolatedArticle() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SPARK_WECHAT_FIXTURE"])
        let source = try String(contentsOfFile: path, encoding: .utf8)
        let config = try await WebCapture.configuration()
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 680, height: 800), configuration: config)
        let locked = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; form-action 'none'">"#
        let inert = source.replacingOccurrences(of: "<script", with: "<script type=application/json", options: .caseInsensitive)
        view.loadHTMLString(locked + inert, baseURL: nil)
        let limit = ContinuousClock.now + .seconds(20)
        while view.isLoading && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
        let values = try await PageLook.run(WeChatPage.script, in: view)
        let result = try await SitePages.weChatResult(url, values, at: url)
        #expect(!result.title.isEmpty && !result.author.isEmpty && !result.published.isEmpty && result.markdown.count > 100)
        if result.title.hasPrefix("12条技巧让Claude干大活") {
            #expect(result.author == "智东西")
            #expect(result.markdown.components(separatedBy: "![").count == 28)
            #expect(result.markdown.contains("**01.**") && result.markdown.contains("**13.**"))
            #expect(!result.markdown.contains("****.**"))
        }
        print("WECHAT", result.title.prefix(68), result.author, result.published, result.markdown.count, "images", result.markdown.components(separatedBy: "![").count - 1)
    }
}
