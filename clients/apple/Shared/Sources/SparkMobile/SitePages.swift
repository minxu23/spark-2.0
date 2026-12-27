import Foundation
import SparkCapture
import WebKit

/// The sites whose pages the ordinary reader cannot open: X, Xiaohongshu and the articles of WeChat.
@MainActor public enum SitePages {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }

    enum Site: Equatable {
        case x(String), redNote, weChat

        /// How the page is opened in a browser and what it says. Nil for X, which has another way.
        @MainActor var browser: (hosts: [String], script: String, page: @Sendable ([String], URL) throws -> Clipper.Page)? {
            switch self {
            case .x: nil
            case .redNote: (RedNote.hosts, RedNote.script, RedNote.page)
            case .weChat: (WeChatPage.hosts, WeChatPage.script, WeChatPage.page)
            }
        }
    }

    nonisolated static func site(of url: URL) -> Site? {
        if let id = XPost.id(in: url) { return .x(id) }
        let host = url.host()?.lowercased() ?? ""
        if RedNote.hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return .redNote }
        return host == "mp.weixin.qq.com" && url.path().hasPrefix("/s") ? .weChat : nil
    }

    /// Such a page is only read for the person who opens it: a subscription must not lead Spark through a whole list of them.
    /// The same holds for papers, whose files are large.
    nonisolated static func isAskedFor(_ url: URL) -> Bool { site(of: url) != nil || Paper.arxiv(url) != nil || Paper.isPDF(url) }

    /// What the person should know before Spark reads this page.
    public nonisolated static func notice(for address: String?) -> String? {
        address.flatMap { URL(string: $0) }.flatMap(XPost.id) == nil ? nil : "X 的帖子不登录看不到，所以正文经 FxTwitter 读取，对方能看到这条帖子的编号。"
    }

    /// Whether the person can answer a proof that the site asks for.
    nonisolated static func takesProof(_ url: URL) -> Bool { [.weChat, .redNote].contains(site(of: url)) }

    /// The page as it stands in this view. Nil when it is one of another site.
    static func read(_ view: WKWebView, for url: URL) async throws -> Clipper.Page? {
        guard let site = site(of: url)?.browser else { return nil }
        guard let address = view.url, PageLook.allows(address, site.hosts) else { throw Failure("现在打开的不是这篇文章的网页，没有读取。") }
        guard !isAnother(address, than: url) else { throw Failure("现在打开的是另一篇，没有读取。请回到原来那一篇，或者把这一篇另外收录。") }
        return try await page(site.page, await PageLook.run(site.script, in: view), address)
    }

    /// Both addresses name an article in the same way, and not the same one. One that was short may become a long one.
    nonisolated static func isAnother(_ one: URL, than other: URL) -> Bool {
        func name(_ url: URL) -> (form: String, name: String)? {
            let parts = url.path().split(separator: "/").map(String.init), query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
            switch site(of: url) {
            case .weChat:
                if parts.count == 2 { return ("short", parts[1]) }
                return value("mid").map { ("long", [value("__biz") ?? "", $0, value("idx") ?? "1"].joined(separator: "\n")) }
            case .redNote: return parts.last.flatMap { $0.wholeMatch(of: /[0-9a-f]{24}/) == nil ? nil : ("note", $0) }
            default: return nil
            }
        }
        guard let one = name(one), let other = name(other) else { return false }
        return one.form == other.form && one.name != other.name
    }

    /// A post on X as the Mac keeps a page. Nil for every other address.
    public nonisolated static func post(_ url: URL, load: @escaping Subscriptions.Load = Subscriptions.network) async throws -> WebCapture.Page? {
        guard let id = XPost.id(in: url) else { return nil }
        let post = try await XPost.read(id, load: load)
        let published = post.facts.published.map { Date(timeIntervalSince1970: TimeInterval($0)).formatted(.iso8601) } ?? ""
        return .init(title: post.title, markdown: post.text, url: url, author: post.facts.author ?? "", published: published)
    }

    /// Nil for every other page.
    static func read(_ url: URL, load: Subscriptions.Load, look: @MainActor (URL, [String], String) async throws -> (values: [String], address: URL) = PageLook.look) async throws -> Clipper.Page? {
        let site = site(of: url)
        if case .x(let id) = site { return try await XPost.read(id, load: load) }
        guard let site = site?.browser else { return nil }
        let found = try await look(url, site.hosts, site.script)
        return try await page(site.page, found.values, found.address)
    }

    /// Away from the screen, because the site decides how long its text is.
    private static func page(_ read: @escaping @Sendable ([String], URL) throws -> Clipper.Page, _ found: [String], _ address: URL) async throws -> Clipper.Page {
        try await Task.detached { try read(found, address) }.value
    }

    /// Words that are no Markdown. In them no picture may be named, because Spark would fetch it, and no comment may hide the rest.
    nonisolated static func words(_ text: String) -> String { text.replacing("![", with: "! [").replacing("<!--", with: "< !--") }

    /// In seconds or in thousandths of one, as a number or as words. Nil for what cannot be the day of a post.
    nonisolated static func moment(_ value: Any?) -> Int? {
        guard var seconds = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init), seconds.isFinite else { return nil }
        if seconds > 100_000_000_000 { seconds /= 1000 }
        return (946_684_800...4_102_444_800).contains(seconds) ? Int(seconds) : nil
    }

    nonisolated static func picture(_ address: Any?) -> String? {
        guard let text = address as? String, let url = URL(string: text.hasPrefix("//") ? "https:" + text : text).flatMap(FeedSource.encrypted)?.absoluteString,
              url.utf8.count <= FeedSource.longest, !url.contains(where: { "<>".contains($0) || $0.isWhitespace }) else { return nil }
        return "![](<\(url)>)"
    }

    /// The first sentence, for a post without a title.
    nonisolated static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let sentence = line.firstIndex { "。！？!?；".contains($0) }.map { String(line[...$0]) } ?? line
        let title = sentence.count >= 6 ? sentence : line
        return title.count > 40 ? title.prefix(40) + "…" : title
    }
}

/// An article of an official account. A page that asks for a proof is reported and not answered.
enum WeChatPage {
    static let hosts = ["mp.weixin.qq.com"]
    static let script = #"""
        const text = e => (e?.textContent || '').trim()
        const meta = name => document.querySelector(`meta[property="${name}"],meta[name="${name}"]`)?.content || ''
        const scripts = [...document.scripts].map(s => s.textContent)
        const first = pattern => { for (const s of scripts) { const m = s.match(pattern); if (m) return m[1] } return '' }
        const root = document.querySelector('#js_content')?.cloneNode(true)
        let html = ''
        if (root) {
          root.querySelectorAll('script,style,svg,iframe,mp-common-profile,[style*="display: none"],[style*="display:none"]').forEach(e => e.remove())
          for (const e of root.querySelectorAll('*')) {
            const source = e.tagName === 'IMG' ? e.dataset.src || e.getAttribute('src') || '' : ''
            const link = e.tagName === 'A' ? e.getAttribute('href') || '' : ''
            for (const name of e.getAttributeNames()) if (name !== 'alt') e.removeAttribute(name)
            if (/^(https?:)?\/\//.test(source)) e.setAttribute('src', source)
            if (/^https?:/.test(link)) e.setAttribute('href', link)
          }
          html = root.innerHTML
        }
        const pictures = [...new Set(scripts.flatMap(s => [...s.matchAll(/cdn_url["']?\s*[:=]\s*["'](https?:[^"']+)["']/g)].map(m => m[1])))].slice(0,30)
        return [html.length > 990000 ? 'long' : '', html.length > 990000 ? '' : html, meta('og:title') || document.title, text(document.querySelector('#js_name')) || first(/var nickname\s*=\s*htmlDecode\("([^"]+)"\)/),
          first(/var ct\s*=\s*"(\d{10,13})"/) || first(/"?create_time"?\s*[:=]\s*["']?(\d{10,13})/), meta('og:description'), text(document.body).slice(0,2000), ...pictures]
        """#

    static func page(_ found: [String], at address: URL) throws -> Clipper.Page {
        guard found.count >= 7 else { throw SitePages.Failure("微信没有给出这篇文章的正文。") }
        guard !address.path().contains("captcha"), !(found[1].isEmpty && found[6].contains("环境异常")) else {
            throw SitePages.Failure("微信要求先验证，没有给出正文。可以打开网页自己验证，再读取。")
        }
        guard found[0].isEmpty else { throw SitePages.Failure("这篇文章太长，没有收下。") }
        let facts = ArticleFacts(author: ArticleFacts.name(found[3]), published: SitePages.moment(found[4]))
        var text = FeedText.markdown(found[1], base: address)
        // A post of pictures holds its words and its pictures elsewhere on the page.
        if text.replacing(/!\[[^\[\]]*\]\(<[^<>]*>\)/, with: "").count(where: { !$0.isWhitespace }) < 50 {
            let words = SitePages.words(found[5].prefix(20_000).replacing("\\x0a", with: "\n").replacing(/\\x26lt;[\s\S]{0,500}?\\x26gt;/, with: "").split(whereSeparator: \.isNewline).joined(separator: "\n\n"))
            let more = found[7...].compactMap { SitePages.picture($0.replacing("\\x26amp;", with: "&").replacing("&amp;", with: "&")) }
            if !more.isEmpty { text = ([words, text].filter { !$0.isEmpty } + more.filter { !text.contains($0) }).joined(separator: "\n\n") }
        }
        guard !text.isEmpty else {
            throw SitePages.Failure(found[6].contains("删除") || found[6].contains("违规") ? "这篇文章已经被删除，或者不能查看。" : "微信没有给出这篇文章的正文。")
        }
        return .init(title: found[2], text: text, facts: facts)
    }
}

/// Opens one page as the browser of this device, which says so itself. It keeps no cookies, loads no pictures and nothing of other sites.
@MainActor final class PageLook: NSObject, WKNavigationDelegate {
    /// Only the first answer counts.
    @MainActor private final class Answer {
        private var waiting: CheckedContinuation<[String], any Error>?
        init(_ waiting: CheckedContinuation<[String], any Error>) { self.waiting = waiting }
        func give(_ result: Result<[String], any Error>) { waiting?.resume(with: result); waiting = nil }
    }

    private let hosts: [String]
    private var failure: (any Error)?, isDone = false

    private init(_ hosts: [String]) { self.hosts = hosts }

    static func look(_ url: URL, _ hosts: [String], _ script: String) async throws -> (values: [String], address: URL) {
        guard ProcessInfo.processInfo.environment["SPARK_NO_BROWSER"] != "1" else { throw SitePages.Failure("当前运行环境暂停了网页读取。") }
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 900), configuration: try await WebCapture.configuration()), guide = PageLook(hosts)
        view.navigationDelegate = guide
        defer { view.stopLoading(); view.navigationDelegate = nil }
        view.load(URLRequest(url: url, timeoutInterval: 25))
        let end = ContinuousClock.now + .seconds(40)
        while !guide.isDone, guide.failure == nil {
            guard ContinuousClock.now < end else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(200))
        }
        if let failure = guide.failure { throw failure }
        let result = try await run(script, in: view)
        guard let address = view.url, allows(address, hosts) else { throw URLError(.badServerResponse) }
        return (result, address)
    }

    static func run(_ script: String, in view: WKWebView) async throws -> [String] {
        try await withCheckedThrowingContinuation { completion in
            let answer = Answer(completion)
            // A page that keeps its scripts busy never answers.
            Task { try? await Task.sleep(for: .seconds(20)); answer.give(.failure(URLError(.timedOut))) }
            view.callAsyncJavaScript(script, arguments: [:], in: nil, in: .defaultClient) { result in answer.give(result.map { $0 as? [String] ?? [] }) }
        }
    }

    static func allows(_ url: URL, _ hosts: [String]) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased(), url.user() == nil, (url.port ?? 443) == 443 else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame == true, action.request.httpMethod == "GET", let url = action.request.url else { return .cancel }
        if Self.allows(url, hosts) { return .allow }
        // They like to open their own apps. The page itself is still there.
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return .cancel }
        // The short addresses still lead to one without encryption, and nearly every address also has the other.
        if url.scheme?.lowercased() == "http", !isDone, let safe = FeedSource.encrypted(url), Self.allows(safe, hosts) { view.load(URLRequest(url: safe, timeoutInterval: 25)) }
        else if !isDone { failure = SitePages.Failure("网页跳转到了别的网站，没有读取。") }
        return .cancel
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { isDone = true }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { stopped(error) }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { stopped(error) }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { failure = failure ?? SitePages.Failure("网页太大，没有读出来。") }

    private func stopped(_ error: any Error) {
        // One that was turned to its encrypted address.
        guard (error as? URLError)?.code != .cancelled, (error as NSError).domain != "WebKitErrorDomain" else { return }
        failure = failure ?? error
    }
}
