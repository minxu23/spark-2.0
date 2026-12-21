import AppKit
import Testing
import WebKit
@testable import SparkMac

@MainActor
struct ReaderWebFontRenderingTests {
    // KaTeX faces from ReaderAssets/math.css (license in ReaderAssets/LICENSES.txt).
    // Typewriter is repackaged as WOFF and SansSerif is the original WOFF2.
    @Test(arguments: ["KaTeX_Typewriter.woff", "KaTeX_SansSerif.woff2"])
    func importedFontRendersTitleAndBody(_ filename: String) async throws {
        try #require(ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] == "1")
        _ = NSApplication.shared
        let fixture = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("ReaderFontFixtures").appendingPathComponent(filename)
        let preferences = ReaderPreferences(defaults: nil)
        let name = try preferences.addFont(fixture)
        preferences.setHeading(name)
        preferences.setBody(name)
        #expect(preferences.layout.heading == name)
        #expect(preferences.layout.body == name)
        let face = try #require(preferences.trialFonts[name])
        #expect(face.format == fixture.pathExtension)

        let fonts = ReaderFonts()
        fonts.trials = preferences.trialFonts
        let bridge = ReaderFontTestBridge()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(fonts, forURLScheme: "spark-type")
        config.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "spark")
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        web.navigationDelegate = bridge
        web.loadHTMLString(try #require(RichArticle.page), baseURL: nil)
        for _ in 0..<200 {
            if bridge.navigation != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let navigation = try #require(bridge.navigation, "离线阅读页未在时限内加载")
        try navigation.get()

        let title = "WWWWiiii Title"
        let body = "WWWWiiii Body"
        let model: [String: Any] = [
            "kind": "信息", "title": title, "source": "", "info": "",
            "docs": [["markdown": body]], "personal": [[]] as [[String]],
            "style": [
                "heading": face.resource, "body": face.resource,
                "size": "19px", "line": "1.8", "scale": "1", "width": "666px", "gap": "1em"
            ]
        ]
        let result = try await web.callAsyncJavaScript(
            """
            installTrialFaces([family]);
            await showReaderDocument(model);
            const face = [...document.fonts].find(font => font.family === family);
            const results = { loaded: face?.status === 'loaded' };
            for (const [role, selector, text] of [
              ['title', 'header h1', model.title], ['body', 'article p', model.docs[0].markdown]
            ]) {
              const node = document.querySelector(selector);
              if (!node || node.textContent.trim() !== text) {
                results[role] = false;
                continue;
              }
              const firstFamily = getComputedStyle(node).fontFamily.split(',')[0].trim();
              const range = document.createRange();
              range.selectNodeContents(node);
              const imported = range.getBoundingClientRect().width;
              node.style.fontFamily = 'system-ui';
              const fallback = range.getBoundingClientRect().width;
              node.style.removeProperty('font-family');
              results[role] = firstFamily === family && imported > 0 && fallback > 0
                && Math.abs(imported - fallback) > 1;
            }
            return results;
            """,
            arguments: ["family": face.resource, "model": model], contentWorld: .page
        )
        let rendered = try #require(result as? [String: Bool])
        #expect(rendered["loaded"] == true, "WebKit 未加载导入字体")
        #expect(rendered["title"] == true, "标题未使用导入字体排版")
        #expect(rendered["body"] == true, "正文未使用导入字体排版")
    }
}

@MainActor
private final class ReaderFontTestBridge: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    private(set) var navigation: Result<Void, Error>?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.navigation = .success(())
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.navigation = .failure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        self.navigation = .failure(error)
    }

    func userContentController(
        _ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor (Any?, String?) -> Void
    ) {
        replyHandler(true, nil)
    }
}
