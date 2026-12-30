import AppKit
import WebKit

private let forms = ["fold", "phone", "duo", "pad"]
private let modes = ["light", "dark"]
private let sceneCount = 138
private let batchSize = 12

private struct ExportError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

private func readAsset(_ name: String, source: URL) throws -> String {
    let asset = source.appendingPathComponent(name)
    guard asset.resolvingSymlinksInPath().deletingLastPathComponent().path == source.path else {
        throw ExportError("资源位于原型目录以外：\(name)")
    }
    return try String(contentsOf: asset, encoding: .utf8)
}

private func inlineAssets(
    _ html: String, pattern: String, tag: String, source: URL
) throws -> String {
    let regex = try NSRegularExpression(pattern: pattern)
    var result = html
    for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).reversed() {
        let name = String(html[Range(match.range(at: 1), in: html)!])
        let contents = try readAsset(name, source: source)
        let closingTag = "</\(tag)"
        guard !contents.localizedCaseInsensitiveContains(closingTag) else {
            throw ExportError("无法内联含 \(closingTag) 的资源：\(name)")
        }
        result.replaceSubrange(Range(match.range, in: result)!, with: "<\(tag)>\n\(contents)\n</\(tag)>")
    }
    return result
}

private func componentHTML(source: URL) throws -> String {
    var html = try readAsset("index.html", source: source)
    html = try inlineAssets(html, pattern: #"<script src="([A-Za-z]+\.js)"></script>"#,
                            tag: "script", source: source)
    html = try inlineAssets(html, pattern: #"<link rel="stylesheet" href="([A-Za-z]+\.css)">"#,
                            tag: "style", source: source)
    guard let head = html.range(of: "<head>") else {
        throw ExportError("index.html 缺少 <head>")
    }
    html.insert(contentsOf: """
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; base-uri 'none'; form-action 'none'">
    <script>
    window.exportErrors = [];
    addEventListener('error', e => exportErrors.push(e.message || e.type), true);
    addEventListener('unhandledrejection', e => exportErrors.push(String(e.reason)));
    addEventListener('securitypolicyviolation', e => exportErrors.push('CSP: ' + e.violatedDirective));
    </script>
    """, at: head.upperBound)
    return html
}

@MainActor
private final class Renderer: NSObject, WKNavigationDelegate {
    private let window: NSWindow
    private let view: WKWebView
    private var navigation: WKNavigation?
    private var loadResult: Result<Void, Error>?
    private var allowedInitialLoad = false
    private var blockedNavigation = false

    init(rule: WKContentRuleList) {
        let frame = NSRect(x: 0, y: 0, width: 1100, height: 844)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(rule)
        view = WKWebView(frame: frame, configuration: config)
        super.init()
        // Attach the view for layout without showing or activating the window.
        window.contentView = view
        window.appearance = NSAppearance(named: .aqua)
        view.navigationDelegate = self
    }

    func render(_ html: String, extractor: String) async throws -> Data {
        // A nil base URL makes this an about:blank document with no file origin.
        navigation = view.loadHTMLString(html, baseURL: nil)
        guard navigation != nil else { throw ExportError("WebKit 未开始载入组件") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while loadResult == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard let loadResult else { throw ExportError("组件载入超时（15 秒）") }
        try loadResult.get()
        _ = try await view.callAsyncJavaScript("await document.fonts.ready; return true;",
                                               arguments: [:], in: nil, contentWorld: .page)
        _ = try await view.evaluateJavaScript(extractor)
        _ = try await view.evaluateJavaScript("""
        (() => {
            if (document.URL !== 'about:blank' || exportErrors.length ||
                typeof handoff !== 'function' || scenes.length !== \(sceneCount) ||
                new Set(scenes.map(s => s[0])).size !== \(sceneCount)) {
                throw new Error('原型载入、提取器或场景表异常：' + exportErrors.join(', '));
            }
            return true;
        })()
        """)

        var output = Data()
        for form in forms {
            for mode in modes {
                for start in stride(from: 0, to: sceneCount, by: batchSize) {
                    let end = min(start + batchSize, sceneCount)
                    let context = "\(form)-\(mode) 场景 \(start + 1)–\(end)"
                    do {
                        let script = """
                        (() => {
                            const line = handoff('\(form)', '\(mode)', \(start), \(end));
                            const batch = JSON.parse(line);
                            if (batch.form !== '\(form)' || batch.mode !== '\(mode)' ||
                                batch.frames.length !== \(end - start) || !batch.styles.length ||
                                !Object.keys(batch.tokens || {}).length) throw new Error('批次结构异常');
                            batch.frames.forEach((frame, index) => {
                                if (frame.key !== scenes[\(start) + index][0] || !frame.rows.length ||
                                    frame.issues.length) {
                                    throw new Error(frame.key + ': ' + (frame.issues.join(', ') || '场景缺失'));
                                }
                            });
                            if (exportErrors.length) throw new Error(exportErrors.join(', '));
                            return line;
                        })()
                        """
                        guard let line = try await view.evaluateJavaScript(script) as? String,
                              !blockedNavigation else {
                            throw ExportError("批次无结果或组件尝试导航")
                        }
                        output.append(contentsOf: line.utf8)
                        output.append(0x0a)
                    } catch {
                        throw ExportError("\(context) 导出失败：\(error.localizedDescription)")
                    }
                }
                log("已导出 \(form)-\(mode) \(sceneCount) 场景")
            }
        }
        return output
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
        -> WKNavigationActionPolicy {
        if !allowedInitialLoad && action.targetFrame?.isMainFrame == true
            && action.request.url?.absoluteString == "about:blank" {
            allowedInitialLoad = true
            return .allow
        }
        blockedNavigation = true
        return .cancel
    }

    func webView(_ webView: WKWebView, didFinish finished: WKNavigation!) {
        if finished === navigation { loadResult = .success(()) }
    }

    func webView(_ webView: WKWebView, didFail failed: WKNavigation!, withError error: Error) {
        if failed === navigation { loadResult = .failure(error) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation failed: WKNavigation!,
                 withError error: Error) {
        if failed === navigation { loadResult = .failure(error) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        log("export: WebKit 内容进程终止")
        exit(EXIT_FAILURE)
    }
}

@main
private struct Export {
    @MainActor
    static func main() async {
        let args = CommandLine.arguments
        let usage = "用法：export <Brain 原型源码目录> <extract.js> > export.jsonl"
        if args.dropFirst() == ["--help"] {
            print(usage)
            return
        }
        guard args.count == 3 else {
            log(usage)
            exit(EXIT_FAILURE)
        }

        let watchdog = Task {
            try await Task.sleep(for: .seconds(180))
            log("export: WebKit 导出超时（180 秒）")
            exit(EXIT_FAILURE)
        }
        defer { watchdog.cancel() }

        do {
            let source = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
            let extractor = try String(contentsOfFile: args[2], encoding: .utf8)
            let html = try componentHTML(source: source)
            let app = NSApplication.shared
            app.setActivationPolicy(.prohibited)

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("brain-export-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            guard let store = WKContentRuleListStore(url: directory) else {
                throw ExportError("无法建立临时 WebKit 规则库")
            }
            // Enforce the resource ban before creating the view, independently of the page CSP.
            guard let rule = try await store.compileContentRuleList(
                forIdentifier: "offline",
                encodedContentRuleList: """
                [
                    {"trigger":{"url-filter":"^[a-z][a-z0-9+.-]*:"},"action":{"type":"block"}},
                    {"trigger":{"url-filter":"^about:blank$"},"action":{"type":"ignore-previous-rules"}},
                    {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}
                ]
                """
            ) else { throw ExportError("无法建立离线资源规则") }
            let output = try await Renderer(rule: rule).render(html, extractor: extractor)
            try FileHandle.standardOutput.write(contentsOf: output)
        } catch {
            log("export: \(error.localizedDescription)")
            exit(EXIT_FAILURE)
        }
    }
}
